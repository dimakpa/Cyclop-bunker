import Foundation
import Testing
@testable import Cyclop

@MainActor
struct WorkspaceTests {
    private func temporaryStore() throws -> (WorkspaceStore, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cyclop-workspaces-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (WorkspaceStore(file: folder.appendingPathComponent("workspaces.json")), folder)
    }

    @Test func equivalentFavoritesReuseTargetsButDifferentProjectsDoNot() throws {
        let (store, folder) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let plain = WorkspaceTarget(name: "Telegram", applicationPath: "/Applications/Telegram.app")
        let id = try #require(store.upsert(plain))
        var renamed = plain
        renamed.id = UUID()
        renamed.name = "Shared chat"
        #expect(store.upsert(renamed, favorite: true) == id)
        #expect(store.configuration.targets.count == 1)
        #expect(store.configuration.favorites == [id])

        let first = WorkspaceTarget(name: "Code", applicationPath: "/Applications/Code.app", kind: .folder, resource: "/tmp/project-a")
        var second = first
        second.id = UUID()
        second.resource = "/tmp/project-b"
        #expect(store.upsert(first) != store.upsert(second))
    }

    @Test func browserProfilesRemainSeparate() {
        let work = WorkspaceTarget(name: "Yandex", applicationPath: "/Applications/Yandex.app", kind: .browserProfile, profile: "Profile 1")
        var study = work
        study.profile = "Profile 2"
        #expect(!work.sameLaunch(as: study))
    }

    @Test func accessRefreshClearsRefusalOnlyAfterAnActualGrant() {
        @MainActor final class AccessProbe { var granted = false }
        let probe = AccessProbe()
        let editor = WorkspaceEditorState(checkAccess: { probe.granted })
        #expect(!editor.requireAccess())
        #expect(editor.accessRefused)
        editor.refreshAccess()
        #expect(editor.accessRefused)
        probe.granted = true
        editor.refreshAccess()
        #expect(editor.hasAccess)
        #expect(!editor.accessRefused)
        #expect(editor.requireAccess())
        probe.granted = false
        editor.refreshAccess()
        #expect(!editor.hasAccess)
        #expect(!editor.requireAccess())
        #expect(editor.accessRefused)
    }

    @Test func applicationSearchMatchesLocalizedNameFilenameAndAliases() {
        let app = WorkspaceApplication(path: "/Applications/Visual Studio Code.app", name: "Visual Studio Code", aliases: ["Code", "vscode"])
        #expect(app.matches("vscode"))
        #expect(app.matches("visual studio"))
        #expect(app.matches("CODE"))
        #expect(!app.matches("Telegram"))
        let localized = WorkspaceApplication(path: "/System/Applications/Mail.app", name: "Почта", aliases: ["Mail"])
        #expect(localized.matches("почта"))
        #expect(localized.matches("mail"))
    }

    @Test func discoveryIncludesNestedFoldersAndAdditionalAppsButSkipsBundleHelpers() throws {
        let (_, folder) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        func app(_ path: String, background: Bool = false) throws -> URL {
            let url = folder.appendingPathComponent(path)
            let contents = url.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
            let info: [String: Any] = ["CFBundleIdentifier": "test.\(UUID())", "CFBundleName": "Internal name",
                                       "CFBundleExecutable": "test", "CFBundlePackageType": "APPL", "LSBackgroundOnly": background]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
            try Data().write(to: contents.appendingPathComponent("MacOS/test"))
            return url
        }
        let editor = try app("Apps/Editor.app")
        let utility = try app("Apps/Utilities/Utility.app")
        let finder = try app("Elsewhere/Finder.app")
        let service = try app("Elsewhere/Service.xpc")
        _ = try app("Apps/Editor.app/Contents/Helpers/Hidden.app")
        _ = try app("Apps/Background.app", background: true)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("Apps/Alias.app"), withDestinationURL: editor)
        let result = WorkspaceApplications.discover(roots: [folder.appendingPathComponent("Apps")], additionalURLs: [finder, editor, service])
        #expect(Set(result.map(\.path)) == Set([editor.path, utility.path, finder.path]))
        #expect(result.first { $0.path == editor.path }?.name == "Editor")
    }

    @Test func savedOrderIncludesDesktopExactlyOnceAndSurvivesReload() throws {
        let (store, folder) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = try #require(store.upsert(WorkspaceTarget(name: "Chat", applicationPath: "/Applications/Chat.app")))
        let appEntry = WorkspaceEntry(targetID: id)
        let desktop = WorkspaceEntry()
        let mode = WorkspaceMode(name: "  Work  ", entries: [appEntry, desktop, WorkspaceEntry(), WorkspaceEntry(targetID: id), WorkspaceEntry(targetID: UUID())])
        #expect(store.save(mode))
        let loaded = WorkspaceStore(file: store.file)
        let result = try #require(loaded.configuration.modes.first)
        #expect(result.name == "Work")
        #expect(result.entries == [appEntry, desktop])
        #expect(loaded.configuration == store.configuration)
    }

    @Test func unreadableConfigurationIsNeverOverwritten() throws {
        let (store, folder) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = Data("{unfinished".utf8)
        try original.write(to: store.file)
        let broken = WorkspaceStore(file: store.file)
        #expect(broken.fileBroken)
        #expect(broken.upsert(WorkspaceTarget(name: "App", applicationPath: "/Applications/App.app")) == nil)
        #expect(!broken.save(WorkspaceMode(name: "New")))
        #expect(try Data(contentsOf: store.file) == original)
    }

    @Test func planClosesOnlyUnsharedTargetsAndRespectsKeepOpen() {
        let chat = UUID(), database = UUID(), music = UUID(), browser = UUID()
        let previous = WorkspaceMode(name: "Work", entries: [WorkspaceEntry(targetID: chat), WorkspaceEntry(targetID: database), WorkspaceEntry(targetID: music, closeOnExit: false)])
        let next = WorkspaceMode(name: "Study", entries: [WorkspaceEntry(targetID: browser), WorkspaceEntry(), WorkspaceEntry(targetID: chat)])
        let plan = WorkspacePlan(from: previous, to: next)
        #expect(plan.close == [database])
        #expect(plan.open == [browser, chat])
        #expect(plan.shared == [chat])
        #expect(WorkspacePlan(from: nil, to: next).close.isEmpty)
    }

    @Test func switchingKeepsSharedAppAndDoesNotRepeatItsLaunch() async throws {
        let (store, folder) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let chat = try #require(store.upsert(WorkspaceTarget(name: "Chat", applicationPath: "/Applications/Chat.app")))
        let work = try #require(store.upsert(WorkspaceTarget(name: "Work", applicationPath: "/Applications/Work.app")))
        let study = try #require(store.upsert(WorkspaceTarget(name: "Study", applicationPath: "/Applications/Study.app")))
        let first = WorkspaceMode(name: "Work", entries: [WorkspaceEntry(targetID: work), WorkspaceEntry(targetID: chat)])
        let second = WorkspaceMode(name: "Study", entries: [WorkspaceEntry(targetID: study), WorkspaceEntry(targetID: chat)])
        let fake = WorkspaceFakeExecutor()
        let runtime = WorkspaceRuntime(executor: fake)
        await runtime.select(first, store: store)
        await runtime.select(second, store: store)
        #expect(fake.opened == [work, chat, study])
        #expect(fake.closed == [work])
        #expect(runtime.activeModeID == second.id)
        #expect(!runtime.failed)
        #expect(!runtime.isSwitching)
    }

    @Test func cancelledCloseStopsTransitionBeforeOpeningNewApps() async throws {
        let (store, folder) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let firstID = try #require(store.upsert(WorkspaceTarget(name: "First", applicationPath: "/Applications/First.app")))
        let secondID = try #require(store.upsert(WorkspaceTarget(name: "Second", applicationPath: "/Applications/Second.app")))
        let first = WorkspaceMode(name: "First", entries: [WorkspaceEntry(targetID: firstID)])
        let second = WorkspaceMode(name: "Second", entries: [WorkspaceEntry(targetID: secondID)])
        let fake = WorkspaceFakeExecutor()
        let runtime = WorkspaceRuntime(executor: fake)
        await runtime.select(first, store: store)
        fake.refuseClose = true
        await runtime.select(second, store: store)
        #expect(fake.opened == [firstID])
        #expect(runtime.activeModeID == first.id)
        #expect(runtime.failed)
        #expect(!runtime.isSwitching)
    }

    @Test func failedLaunchDoesNotOrphanAppsOpenedEarlierInTransition() async throws {
        let (store, folder) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try #require(store.upsert(WorkspaceTarget(name: "First", applicationPath: "/Applications/First.app")))
        let second = try #require(store.upsert(WorkspaceTarget(name: "Second", applicationPath: "/Applications/Second.app")))
        let missing = try #require(store.upsert(WorkspaceTarget(name: "Missing", applicationPath: "/Applications/Missing.app")))
        let fake = WorkspaceFakeExecutor()
        let runtime = WorkspaceRuntime(executor: fake)
        await runtime.select(WorkspaceMode(name: "First", entries: [WorkspaceEntry(targetID: first)]), store: store)
        fake.refuseOpen = missing
        await runtime.select(WorkspaceMode(name: "Partial", entries: [WorkspaceEntry(targetID: second), WorkspaceEntry(targetID: missing)]), store: store)
        #expect(runtime.failed)
        #expect(runtime.activeModeID == nil)
        #expect(fake.live == [second])
        let empty = WorkspaceMode(name: "Desktop")
        await runtime.select(empty, store: store)
        #expect(fake.closed == [first, second])
        #expect(fake.live.isEmpty)
        #expect(runtime.activeModeID == empty.id)
    }
}

@MainActor
private final class WorkspaceFakeExecutor: WorkspaceExecuting {
    var opened: [UUID] = []
    var closed: [UUID] = []
    var live = Set<UUID>()
    var refuseClose = false
    var refuseOpen: UUID?
    func open(_ target: WorkspaceTarget) async throws -> String? {
        if refuseOpen == target.id { throw WorkspaceFailure(message: "Application missing") }
        if live.insert(target.id).inserted { opened.append(target.id) }
        return nil
    }
    func close(_ targets: [WorkspaceTarget], keeping: [WorkspaceTarget]) async throws {
        if refuseClose { throw WorkspaceFailure(message: "Save was cancelled") }
        for target in targets { live.remove(target.id); closed.append(target.id) }
    }
}
