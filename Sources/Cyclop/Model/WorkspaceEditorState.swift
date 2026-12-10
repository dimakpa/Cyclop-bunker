import Combine
import Foundation
import AppKit
import ApplicationServices

/// Owned by the shared model, rather than the transient notch view. Opening a
/// native file chooser or leaving the notch must not discard an edited mode.
@MainActor
final class WorkspaceEditorState: ObservableObject {
    enum Screen { case modes, editor, picker, favorite }

    @Published var screen: Screen = .modes
    @Published var draft = WorkspaceMode()
    @Published var favorite = WorkspaceTarget()
    @Published var showsFavorites = true
    @Published var query = ""
    @Published private(set) var applications: [WorkspaceApplication] = []
    @Published private(set) var isLoadingApplications = false
    @Published var dragged: UUID?
    @Published var error = ""
    @Published private(set) var hasAccess = false
    @Published private(set) var accessRefused = false
    private let checkAccess: @MainActor () -> Bool
    private var applicationsLoaded = false
    private var applicationLoad: Task<[WorkspaceApplication], Never>?
    private var icons: [String: NSImage] = [:]
    lazy var yandexProfiles: [(directory: String, name: String)] = {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Yandex/YandexBrowser/Local State")
        guard let data = try? Data(contentsOf: file), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = json["profile"] as? [String: Any], let cache = profile["info_cache"] as? [String: [String: Any]] else { return [] }
        return cache.map { (directory: $0.key, name: ($0.value["name"] as? String) ?? $0.key) }.sorted { $0.directory < $1.directory }
    }()

    init(checkAccess: @escaping @MainActor () -> Bool = { AXIsProcessTrusted() }) {
        self.checkAccess = checkAccess
        refreshAccess()
    }

    func refreshAccess() {
        let granted = checkAccess()
        // The view polls only while mounted. Do not redraw the app list each
        // second when the actual permission has not changed.
        if hasAccess != granted { hasAccess = granted }
        if granted && accessRefused { accessRefused = false }
    }

    func requireAccess() -> Bool {
        refreshAccess()
        accessRefused = !hasAccess
        return hasAccess
    }

    func loadApplicationsIfNeeded() async {
        guard !applicationsLoaded else { return }
        let task: Task<[WorkspaceApplication], Never>
        if let applicationLoad { task = applicationLoad }
        else {
            // Include Finder and apps running from another installation folder.
            let urls = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleURL) +
                [URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")]
            task = Task.detached(priority: .utility) { WorkspaceApplications.discover(additionalURLs: urls) }
            applicationLoad = task
            isLoadingApplications = true
        }
        applications = await task.value
        applicationsLoaded = true
        applicationLoad = nil
        isLoadingApplications = false
    }

    func icon(for path: String) -> NSImage {
        if let icon = icons[path] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: (path as NSString).expandingTildeInPath)
        icons[path] = icon
        return icon
    }
}
