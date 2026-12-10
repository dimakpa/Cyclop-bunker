import AppKit
import ApplicationServices

@MainActor
protocol WorkspaceExecuting: AnyObject {
    func open(_ target: WorkspaceTarget) async throws -> String?
    func close(_ targets: [WorkspaceTarget], keeping: [WorkspaceTarget]) async throws
}

@MainActor
final class WorkspaceRuntime: ObservableObject {
    @Published private(set) var activeModeID: UUID?
    @Published private(set) var isSwitching = false
    @Published private(set) var status = ""
    @Published private(set) var failed = false
    private var activeMode: WorkspaceMode?
    private let executor: any WorkspaceExecuting

    init(executor: (any WorkspaceExecuting)? = nil) {
        self.executor = executor ?? WorkspaceWindowExecutor()
    }

    /// No launch at login and no inferred ownership from a saved mode name.
    /// Only an explicit press starts a transition; the executor remembers the
    /// windows it actually opened/adopted during this Cyclop session.
    func select(_ mode: WorkspaceMode, store: WorkspaceStore) async {
        guard !isSwitching, !store.fileBroken else { return }
        isSwitching = true
        failed = false
        status = localized("Switching workspace…")
        defer { isSwitching = false }
        let plan = WorkspacePlan(from: activeMode, to: mode)
        do {
            let closing = plan.close.compactMap(store.target)
            if !closing.isEmpty {
                status = localized("Closing workspace apps…")
                try await executor.close(closing, keeping: mode.targetIDs.compactMap(store.target))
            }
            status = localized("Switching workspace…")
            // A later launch can fail after earlier apps have already opened.
            // Keep those successful launches in the next transition's cleanup,
            // without claiming that the requested mode completed.
            var openedMode = mode
            openedMode.entries = mode.entries.filter { entry in
                entry.targetID.map(plan.shared.contains) ?? true
            }
            activeMode = openedMode
            activeModeID = nil
            var warnings: [String] = []
            for id in plan.open {
                guard let target = store.target(id) else { continue }
                if let warning = try await executor.open(target) { warnings.append(warning) }
                if !openedMode.targetIDs.contains(id), let entry = mode.entries.first(where: { $0.targetID == id }) {
                    openedMode.entries.append(entry)
                    activeMode = openedMode
                }
            }
            activeMode = mode
            activeModeID = mode.id
            status = warnings.isEmpty ? localized("Workspace ready") : warnings.joined(separator: "\n")
        } catch {
            failed = true
            status = error.localizedDescription
        }
    }
}

struct WorkspaceFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
final class WorkspaceWindowExecutor: WorkspaceExecuting {
    private struct Record {
        let application: NSRunningApplication
        let window: AXUIElement?
        var profileDirectory: String? = nil
    }
    private var records: [UUID: Record] = [:]
    private var commands: [Process] = []

    var hasAccess: Bool { AXIsProcessTrusted() }

    static func requestAccess() {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    static func openAccessSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    func open(_ target: WorkspaceTarget) async throws -> String? {
        guard hasAccess else { throw WorkspaceFailure(message: localized("Workspace Accessibility required")) }
        if let record = records[target.id], isAlive(record) {
            guard let window = record.window else { return nil }
            return try await prepare(window, in: record.application, target: target)
        }
        guard let bundle = Bundle(url: target.applicationURL), let identifier = bundle.bundleIdentifier,
              bundle.executableURL != nil else {
            throw WorkspaceFailure(message: localized("Workspace application missing: %@", target.applicationPath))
        }
        guard identifier != Bundle.main.bundleIdentifier else {
            throw WorkspaceFailure(message: localized("Cyclop cannot manage itself"))
        }
        let existing = runningApplication(identifier: identifier, url: target.applicationURL)
        let before: [AXUIElement]
        if let existing {
            guard let list = windowList(of: existing) else {
                throw WorkspaceFailure(message: localized("Workspace windows unavailable: %@", target.name))
            }
            before = list
        } else { before = [] }
        if target.kind == .browserProfile {
            guard identifier == "ru.yandex.desktop.yandex-browser", !target.profile.isEmpty,
                  !target.profile.contains("/"), target.profile != ".", target.profile != ".." else {
                throw WorkspaceFailure(message: localized("Choose a Yandex profile directory"))
            }
            let state: YandexProfileState
            do { state = try YandexProfileState.read() }
            catch { throw WorkspaceFailure(message: localized("Could not check active Yandex profiles")) }
            guard state.contains(target.profile) else {
                throw WorkspaceFailure(message: localized("Choose a Yandex profile directory"))
            }
            switch state.presence(of: target.profile, hasLiveWindows: existing != nil && !usableWindows(before).isEmpty) {
            case .open:
                // The browser confirms the profile is open, but its account
                // display name need not equal the profile's directory/name.
                // Reuse it without claiming a guessed window for later close.
                if let existing {
                    records[target.id] = Record(application: existing, window: nil, profileDirectory: target.profile)
                }
                return nil
            case .closed: break
            case .unavailable:
                throw WorkspaceFailure(message: localized("Could not check active Yandex profiles"))
            }
        }
        // Ordinary app targets mean "use this app", including a window opened
        // before Cyclop or already used by a project target. Do not send a
        // reopen event to an app that already has the requested window.
        if target.kind == .application, let existing, let window = usableWindows(before).first {
            records[target.id] = Record(application: existing, window: window)
            return try await prepare(window, in: existing, target: target)
        }
        let process: Process?
        var launchedApplication: NSRunningApplication?
        switch target.kind {
        case .application:
            process = nil
            launchedApplication = try await launchApplication(target.applicationURL)
            guard launchedApplication?.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == target.applicationURL.resolvingSymlinksInPath() else {
                throw WorkspaceFailure(message: localized("Workspace window not identified: %@", target.name))
            }
        case .folder:
            guard FileManager.default.fileExists(atPath: target.resourceURL.path) else {
                throw WorkspaceFailure(message: localized("Workspace resource missing: %@", target.resource))
            }
            let codeCLI = target.applicationURL.appendingPathComponent("Contents/Resources/app/bin/code")
            if FileManager.default.isExecutableFile(atPath: codeCLI.path) {
                process = try start(codeCLI, arguments: ["--new-window", target.resourceURL.path])
            } else {
                process = nil
                try await openResource(target.resourceURL, application: target.applicationURL)
            }
        case .browserProfile:
            process = try start(bundle.executableURL!, arguments: ["--profile-directory=\(target.profile)", "--new-window"])
        case .command:
            var isDirectory: ObjCBool = false
            guard !target.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !target.resource.isEmpty,
                  FileManager.default.fileExists(atPath: target.resourceURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw WorkspaceFailure(message: localized("Choose a command and working folder"))
            }
            // Interactive/login zsh deliberately: aliases such as the user's
            // cw live in .zshrc. The folder is a Process property, never shell
            // interpolation, and only the user-authored command is evaluated.
            process = try start(URL(fileURLWithPath: "/bin/zsh"), arguments: ["-lic", target.command], directory: target.resourceURL)
        }

        let deadline = Date().addingTimeInterval(target.kind == .application && existing != nil ? 5 : 30)
        while Date() < deadline {
            try Task.checkCancellation()
            if let app = launchedApplication.flatMap({ $0.isTerminated ? nil : $0 }) ?? runningApplication(identifier: identifier, url: target.applicationURL) {
                let candidates = windows(of: app)
                let window: AXUIElement?
                if target.kind == .application {
                    window = candidates.first
                } else {
                    window = candidates.first { candidate in !before.contains { CFEqual($0, candidate) } }
                }
                if let window {
                    records[target.id] = Record(application: app, window: window)
                    return try await prepare(window, in: app, target: target)
                }
                if bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true {
                    records[target.id] = Record(application: app, window: nil)
                    return localized("Opened without fullscreen: %@", target.name)
                }
            }
            if let process, !process.isRunning, process.terminationStatus != 0 {
                throw WorkspaceFailure(message: localized("Workspace launch failed: %@", target.name))
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw WorkspaceFailure(message: localized("Workspace window not identified: %@", target.name))
    }

    func close(_ targets: [WorkspaceTarget], keeping: [WorkspaceTarget]) async throws {
        guard hasAccess else { throw WorkspaceFailure(message: localized("Workspace Accessibility required")) }
        let closingIDs = Set(targets.map(\.id))
        var handled = Set<pid_t>()
        for target in targets {
            guard let record = records[target.id] else { continue }
            // A profile discovered in an already-running browser has no
            // reliably owned window. Leave it running when leaving the mode.
            if record.window == nil, record.profileDirectory != nil {
                records.removeValue(forKey: target.id)
                continue
            }
            let app = record.application
            guard !app.isTerminated else { records.removeValue(forKey: target.id); continue }
            if target.kind == .browserProfile,
               keeping.contains(where: {
                   $0.kind == .application &&
                   $0.applicationURL.resolvingSymlinksInPath() == target.applicationURL.resolvingSymlinksInPath()
               }) {
                records.removeValue(forKey: target.id)
                continue
            }
            // A plain Yandex target may be the same window as the incoming
            // profile target. Resolve this before closing, not after it was
            // already quit. Its exact window ownership remains uncertain.
            if target.kind == .application, app.bundleIdentifier == "ru.yandex.desktop.yandex-browser" {
                let incomingProfiles = keeping.filter {
                    $0.kind == .browserProfile &&
                    $0.applicationURL.resolvingSymlinksInPath() == target.applicationURL.resolvingSymlinksInPath()
                }
                if !incomingProfiles.isEmpty {
                    guard let state = try? YandexProfileState.read(),
                          let list = windowList(of: app) else {
                        throw WorkspaceFailure(message: localized("Could not check active Yandex profiles"))
                    }
                    let live = !usableWindows(list).isEmpty
                    let presence = incomingProfiles.map { state.presence(of: $0.profile, hasLiveWindows: live) }
                    guard !presence.contains(.unavailable) else {
                        throw WorkspaceFailure(message: localized("Could not check active Yandex profiles"))
                    }
                    if presence.contains(.open) {
                        records.removeValue(forKey: target.id)
                        continue
                    }
                }
            }
            guard handled.insert(app.processIdentifier).inserted else { continue }
            let group = records.filter { $0.value.application.processIdentifier == app.processIdentifier }
            let closing = group.filter { closingIDs.contains($0.key) }
            guard let appWindows = windowList(of: app) else { throw closeFailure(target.name) }
            let ownedWindows = closing.values.compactMap(\.window)
            let hasOtherWindows = appWindows.contains { window in !ownedWindows.contains { CFEqual(window, $0) } }
            let hasRetainedTargets = group.keys.contains { !closingIDs.contains($0) }
            let retainedWindows = group.filter { !closingIDs.contains($0.key) }.values.compactMap(\.window)
            let protected = ["com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "com.apple.systemuiserver", Bundle.main.bundleIdentifier ?? ""]
            if !hasOtherWindows, !hasRetainedTargets, !protected.contains(app.bundleIdentifier ?? "") {
                // Quit while the windows still exist: browsers can save their
                // last session. Closing every window before quitting loses it.
                guard app.terminate() else { throw closeFailure(target.name) }
                let deadline = Date().addingTimeInterval(12)
                while !app.isTerminated && Date() < deadline { try await Task.sleep(for: .milliseconds(200)) }
                guard app.isTerminated else { throw closeFailure(target.name) }
                for id in closing.keys { records.removeValue(forKey: id) }
            } else {
                // Never quit an app with another mode's or an untracked window.
                for (id, item) in closing {
                    guard let window = item.window else { records.removeValue(forKey: id); continue }
                    if retainedWindows.contains(where: { CFEqual($0, window) }) {
                        records.removeValue(forKey: id)
                        continue
                    }
                    guard let currentWindows = windowList(of: app) else { throw closeFailure(target.name) }
                    guard currentWindows.contains(where: { CFEqual($0, window) }) else {
                        records.removeValue(forKey: id)
                        continue
                    }
                    guard let value = attribute(window, kAXCloseButtonAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { throw closeFailure(target.name) }
                    let button = value as! AXUIElement
                    guard AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else { throw closeFailure(target.name) }
                    let deadline = Date().addingTimeInterval(12)
                    var closed = false
                    while Date() < deadline {
                        if app.isTerminated { closed = true; break }
                        if let list = windowList(of: app), !list.contains(where: { CFEqual($0, window) }) { closed = true; break }
                        try await Task.sleep(for: .milliseconds(200))
                    }
                    guard closed else { throw closeFailure(target.name) }
                    records.removeValue(forKey: id)
                }
            }
        }
    }

    private func closeFailure(_ name: String) -> WorkspaceFailure {
        WorkspaceFailure(message: localized("Workspace close cancelled: %@", name))
    }

    private func isAlive(_ record: Record) -> Bool {
        guard !record.application.isTerminated else { return false }
        guard let window = record.window else {
            guard let profile = record.profileDirectory else { return true }
            guard let state = try? YandexProfileState.read() else { return false }
            guard let list = windowList(of: record.application) else { return true }
            return state.presence(of: profile, hasLiveWindows: !usableWindows(list).isEmpty) == .open
        }
        guard let list = windowList(of: record.application) else { return true }
        return list.contains { CFEqual($0, window) }
    }

    private func runningApplication(identifier: String, url: URL) -> NSRunningApplication? {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        return NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first {
            $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == canonical
        }
    }

    private func windows(of app: NSRunningApplication) -> [AXUIElement] {
        usableWindows(windowList(of: app) ?? [])
    }

    private func usableWindows(_ windows: [AXUIElement]) -> [AXUIElement] {
        let usable = windows.filter {
            let subrole = attribute($0, kAXSubroleAttribute) as? String
            if subrole == kAXStandardWindowSubrole { return true }
            // Some apps expose their main window as AXUnknown, or omit its
            // subrole. Dialogs and floating utility windows stay excluded.
            guard subrole == nil || subrole == kAXUnknownSubrole else { return false }
            return attribute($0, kAXRoleAttribute) as? String == kAXWindowRole
        }
        if let main = usable.first(where: { bool($0, kAXMainAttribute) == true }) {
            return [main] + usable.filter { !CFEqual($0, main) }
        }
        return usable
    }

    private func prepare(_ window: AXUIElement, in app: NSRunningApplication, target: WorkspaceTarget) async throws -> String? {
        if app.isHidden { app.unhide() }
        if bool(window, kAXMinimizedAttribute) == true {
            _ = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        // Already fullscreen means ready; activating it again would jump
        // through every existing Space during each mode switch.
        if bool(window, "AXFullScreen") == true { return nil }
        app.activate()
        _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(window, "AXFullScreen" as CFString, &settable) == .success,
              settable.boolValue,
              AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanTrue) == .success else {
            return localized("Opened without fullscreen: %@", target.name)
        }
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            if bool(window, "AXFullScreen") == true { return nil }
            try await Task.sleep(for: .milliseconds(150))
        }
        return localized("Fullscreen not confirmed: %@", target.name)
    }

    private func windowList(of app: NSRunningApplication) -> [AXUIElement]? {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 1)
        return attribute(element, kAXWindowsAttribute) as? [AXUIElement]
    }

    private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(element, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private func bool(_ element: AXUIElement, _ key: String) -> Bool? { attribute(element, key) as? Bool }

    private func start(_ executable: URL, arguments: [String], directory: URL? = nil) throws -> Process {
        commands.removeAll { !$0.isRunning }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        commands.append(process)
        return process
    }

    private func launchApplication(_ url: URL) async throws -> NSRunningApplication {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.allowsRunningApplicationSubstitution = false
        return try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
                if let app { continuation.resume(returning: app) }
                else { continuation.resume(throwing: error ?? WorkspaceFailure(message: localized("Workspace launch failed: %@", url.lastPathComponent))) }
            }
        }
    }

    private func openResource(_ resource: URL, application: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.allowsRunningApplicationSubstitution = false
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            NSWorkspace.shared.open([resource], withApplicationAt: application, configuration: configuration) { _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }
}
