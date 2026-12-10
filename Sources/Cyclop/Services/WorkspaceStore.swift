import AppKit

struct WorkspaceTarget: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case application, folder, browserProfile, command
    }

    var id = UUID()
    var name = ""
    var applicationPath = ""
    var kind: Kind = .application
    var resource = ""
    var command = ""
    var profile = ""

    var applicationURL: URL { URL(fileURLWithPath: (applicationPath as NSString).expandingTildeInPath).standardizedFileURL }
    var resourceURL: URL { URL(fileURLWithPath: (resource as NSString).expandingTildeInPath).standardizedFileURL }
    var detail: String {
        switch kind {
        case .application: return ""
        case .folder: return resourceURL.lastPathComponent
        case .browserProfile: return profile
        case .command: return resource.isEmpty ? command : "\(resourceURL.lastPathComponent) · \(command)"
        }
    }

    /// A favorite and a plain app search result reuse the same target only
    /// when their launch settings match. Different projects/profiles stay apart.
    func sameLaunch(as other: Self) -> Bool {
        applicationURL == other.applicationURL && kind == other.kind &&
        (kind != .folder && kind != .command || resourceURL == other.resourceURL) &&
        (kind != .command || command == other.command) &&
        (kind != .browserProfile || profile == other.profile)
    }
}

struct WorkspaceEntry: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    /// nil represents the single desktop marker in the saved order.
    var targetID: UUID?
    var closeOnExit = true
}

struct WorkspaceMode: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name = ""
    var entries: [WorkspaceEntry] = [WorkspaceEntry()]
    var targetIDs: [UUID] { entries.compactMap(\.targetID) }
}

struct WorkspacePlan: Equatable {
    let close: [UUID]
    let open: [UUID]
    let shared: Set<UUID>

    init(from previous: WorkspaceMode?, to next: WorkspaceMode) {
        let nextIDs = Set(next.targetIDs)
        shared = Set(previous?.targetIDs ?? []).intersection(nextIDs)
        close = previous?.entries.compactMap { entry in
            guard let id = entry.targetID, entry.closeOnExit, !nextIDs.contains(id) else { return nil }
            return id
        } ?? []
        open = next.targetIDs
    }
}

@MainActor
final class WorkspaceStore: ObservableObject {
    struct Configuration: Codable, Equatable {
        var targets: [WorkspaceTarget] = []
        var modes: [WorkspaceMode] = []
        var favorites: [UUID] = []

        mutating func normalize() {
            var seenTargets = Set<UUID>()
            targets = targets.filter { seenTargets.insert($0.id).inserted }
            let valid = Set(targets.map(\.id))
            var seenModes = Set<UUID>()
            modes = modes.filter { seenModes.insert($0.id).inserted }.map { mode in
                var result = mode
                var desktopSeen = false
                var entryIDs = Set<UUID>()
                var targetIDs = Set<UUID>()
                result.entries = mode.entries.filter { entry in
                    guard entryIDs.insert(entry.id).inserted else { return false }
                    if let id = entry.targetID { return valid.contains(id) && targetIDs.insert(id).inserted }
                    guard !desktopSeen else { return false }
                    desktopSeen = true
                    return true
                }
                if !desktopSeen { result.entries.insert(WorkspaceEntry(), at: 0) }
                return result
            }
            var seenFavorites = Set<UUID>()
            favorites = favorites.filter { valid.contains($0) && seenFavorites.insert($0).inserted }
        }
    }

    @Published private(set) var configuration = Configuration()
    @Published private(set) var fileBroken = false
    @Published private(set) var storageError: String?
    let file: URL

    init(file: URL = Support.file("workspaces.json")) {
        self.file = file
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            configuration = try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: file))
            configuration.normalize()
        } catch {
            fileBroken = true
            storageError = error.localizedDescription
        }
    }

    func target(_ id: UUID) -> WorkspaceTarget? { configuration.targets.first { $0.id == id } }

    @discardableResult
    func upsert(_ target: WorkspaceTarget, favorite: Bool = false) -> UUID? {
        guard !fileBroken else { return nil }
        var next = configuration
        let id: UUID
        if let existing = next.targets.first(where: { $0.sameLaunch(as: target) }) {
            id = existing.id
        } else {
            next.targets.append(target)
            id = target.id
        }
        if favorite && !next.favorites.contains(id) { next.favorites.append(id) }
        return persist(next) ? id : nil
    }

    @discardableResult
    func save(_ mode: WorkspaceMode) -> Bool {
        guard !mode.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        var next = configuration
        var trimmed = mode
        trimmed.name = mode.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = next.modes.firstIndex(where: { $0.id == mode.id }) { next.modes[index] = trimmed }
        else { next.modes.append(trimmed) }
        return persist(next)
    }

    func removeMode(_ id: UUID) {
        var next = configuration
        next.modes.removeAll { $0.id == id }
        _ = persist(next)
    }

    func unfavorite(_ id: UUID) {
        var next = configuration
        next.favorites.removeAll { $0 == id }
        _ = persist(next)
    }

    private func persist(_ candidate: Configuration) -> Bool {
        guard !fileBroken else { return false }
        var next = candidate
        next.normalize()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
            try encoder.encode(next).write(to: file, options: .atomic)
            configuration = next
            storageError = nil
            return true
        } catch {
            storageError = error.localizedDescription
            return false
        }
    }
}

struct WorkspaceApplication: Identifiable, Sendable {
    let path: String
    let name: String
    let searchKey: String
    var id: String { path }

    init(path: String, name: String, aliases: [String] = []) {
        self.path = path
        self.name = name
        searchKey = Self.normalized(([name, URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent] + aliases).joined(separator: " "))
    }

    static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: " ", with: "")
    }

    func matches(_ query: String) -> Bool { searchKey.contains(Self.normalized(query)) }

    var target: WorkspaceTarget { WorkspaceTarget(name: name, applicationPath: path) }
}

enum WorkspaceApplications {
    /// Enumerate bundles without opening them. App bundles are leaves: walking
    /// Xcode's frameworks would add helpers and make a simple search expensive.
    static func discover(roots: [URL]? = nil, additionalURLs: [URL] = []) -> [WorkspaceApplication] {
        let fm = FileManager.default
        let roots = roots ?? [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/System/Applications"),
                              URL(fileURLWithPath: "/System/Library/CoreServices/Applications"),
                              fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        var found: [String: WorkspaceApplication] = [:]

        func add(_ url: URL) {
            let url = url.resolvingSymlinksInPath().standardizedFileURL
            guard url.pathExtension.lowercased() == "app",
                  let bundle = Bundle(url: url), bundle.bundleIdentifier != Bundle.main.bundleIdentifier,
                  bundle.executableURL != nil,
                  bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true else { return }
            let filename = url.deletingPathExtension().lastPathComponent
            let localizedName = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName
            let name = localizedName.map { ($0 as NSString).pathExtension.lowercased() == "app" ? ($0 as NSString).deletingPathExtension : $0 } ?? filename
            let bundleName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ??
                bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? filename
            let aliases = [bundleName] + (filename == "Visual Studio Code" ? ["vscode"] : [])
            found[url.path] = WorkspaceApplication(path: url.path, name: name, aliases: aliases)
        }

        for root in roots {
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.localizedNameKey, .isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in enumerator {
                guard url.pathExtension.lowercased() == "app" else { continue }
                // A symlink is already a leaf. Calling skipDescendants on it
                // can skip the next sibling directory (for example Utilities).
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { enumerator.skipDescendants() }
                add(url)
            }
        }
        for url in additionalURLs { add(url) }
        return found.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
