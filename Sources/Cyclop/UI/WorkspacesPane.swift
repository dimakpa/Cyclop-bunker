import SwiftUI
import UniformTypeIdentifiers
import ApplicationServices

struct WorkspacesPane: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var runtime: WorkspaceRuntime
    @ObservedObject var session: WorkspaceEditorState
    @Binding var wantsKeyboard: Bool
    @FocusState private var field: String?

    var body: some View {
        GeometryReader { geometry in
            content
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .task {
            await session.loadApplicationsIfNeeded()
        }
        .task {
            while !Task.isCancelled {
                session.refreshAccess()
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
            }
        }
        .onChange(of: wantsKeyboard) { _, wants in
            if !wants { field = nil }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.fileBroken {
                Text(localized("Workspaces file cannot be read"))
                    .font(.system(size: 12)).foregroundStyle(Theme.secondary)
            } else {
                switch session.screen {
                case .modes: modes
                case .editor: editor
                case .picker: picker
                case .favorite: favoriteEditor
                }
            }
            if !session.error.isEmpty {
                Text(session.error).font(.system(size: 10)).foregroundStyle(.orange).textSelection(.enabled)
            }
            if session.accessRefused {
                Text(localized("Workspace Accessibility required"))
                    .font(.system(size: 10)).foregroundStyle(.orange)
            }
            if let failure = store.storageError {
                Text(failure).font(.system(size: 10)).foregroundStyle(.orange).textSelection(.enabled)
            }
        }
        .foregroundStyle(.white)
        .controlSize(.small)
        .padding(.top, 2)
        .disabled(runtime.isSwitching)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var modes: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(localized("Workspaces")).font(.system(size: 13, weight: .medium))
                Spacer()
                Button {
                    session.draft = WorkspaceMode()
                    session.error = ""
                    session.screen = .editor
                    field = "mode"
                } label: { Image(systemName: "plus") }
                .buttonStyle(NotchButtonStyle()).help(localized("Add Workspace"))
            }
            ScrollView(showsIndicators: false) {
                VStack(spacing: 6) {
                    ForEach(store.configuration.modes) { mode in modeRow(mode) }
                    if store.configuration.modes.isEmpty {
                        Text(localized("Add your first workspace"))
                            .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                            .frame(maxWidth: .infinity, minHeight: 90)
                    }
                }
            }
            if !session.hasAccess {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Text(localized("Workspace Accessibility short"))
                            .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                        Spacer()
                        Button(localized("Allow")) {
                            WorkspaceWindowExecutor.requestAccess()
                            WorkspaceWindowExecutor.openAccessSettings()
                        }.font(.system(size: 11)).buttonStyle(.plain)
                    }
                    Button(localized("Show this copy of Cyclop")) {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }.font(.system(size: 10)).buttonStyle(.plain).foregroundStyle(Theme.secondary)
                        .help(Bundle.main.bundleURL.path)
                }
            }
            if !runtime.status.isEmpty {
                Text(runtime.status).font(.system(size: 10))
                    .foregroundStyle(runtime.failed ? Color.orange : Theme.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private func modeRow(_ mode: WorkspaceMode) -> some View {
        HStack(spacing: 8) {
            Button {
                guard session.requireAccess() else { return }
                session.error = ""
                Task { await runtime.select(mode, store: store) }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "square.stack.3d.up").foregroundStyle(Theme.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mode.name).font(.system(size: 12, weight: .medium))
                        Text(mode.targetIDs.compactMap(store.target).map(\.name).joined(separator: " · "))
                            .font(.system(size: 10)).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 3)
                    if runtime.activeModeID == mode.id { Image(systemName: "checkmark").font(.system(size: 11)) }
                }
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button {
                session.draft = mode
                session.error = ""
                session.screen = .editor
            } label: { Image(systemName: "pencil") }
            .buttonStyle(NotchButtonStyle()).help(localized("Edit"))
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
        .contextMenu {
            Button(localized("Delete"), role: .destructive) { store.removeMode(mode.id) }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            back(localized("Workspaces")) { session.screen = .modes; session.error = "" }
            input(localized("Name"), text: $session.draft.name, focus: "mode")
            HStack {
                Text(localized("Order")).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                    .help(localized("Workspace launch order help"))
                Spacer()
                Button { session.screen = .picker; session.showsFavorites = true; session.query = "" } label: { Image(systemName: "plus") }
                    .buttonStyle(NotchButtonStyle()).help(localized("Add apps"))
            }
            ScrollView(showsIndicators: false) {
                VStack(spacing: 6) {
                    ForEach(session.draft.entries) { entry in
                        entryRow(entry)
                            .onDrag {
                                session.dragged = entry.id
                                return NSItemProvider(object: entry.id.uuidString as NSString)
                            }
                            .onDrop(of: [.utf8PlainText], delegate: WorkspaceOrderDrop(entry: entry.id, entries: $session.draft.entries, dragged: $session.dragged))
                    }
                }
            }
            HStack {
                action(localized("Cancel")) { session.screen = .modes; session.error = "" }
                Spacer()
                action(localized("Save Workspace"), prominent: true) {
                    guard !session.draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        session.error = localized("Enter a workspace name"); field = "mode"; return
                    }
                    if store.save(session.draft) { session.screen = .modes; session.error = "" }
                }
            }
        }
    }

    private func entryRow(_ entry: WorkspaceEntry) -> some View {
        let target = entry.targetID.flatMap(store.target)
        let shared = entry.targetID.map { id in store.configuration.modes.contains { $0.id != session.draft.id && $0.targetIDs.contains(id) } } ?? false
        return HStack(spacing: 9) {
            if let target { appIcon(target.applicationPath) }
            else { Image(systemName: "desktopcomputer").frame(width: 25).foregroundStyle(Theme.secondary) }
            VStack(alignment: .leading, spacing: 2) {
                Text(target?.name ?? localized("Desktop")).font(.system(size: 12))
                if let target, !target.detail.isEmpty {
                    Text(target.detail).font(.system(size: 10)).foregroundStyle(Theme.secondary).lineLimit(1)
                        .help(target.resource.isEmpty ? target.detail : target.resource)
                }
            }
            Spacer(minLength: 3)
            if target != nil {
                if shared {
                    Text(localized("Shared")).font(.system(size: 10)).foregroundStyle(Theme.secondary)
                        .help(localized("Shared workspace target help"))
                } else {
                    Picker("", selection: closeBinding(entry.id)) {
                        Text(localized("Close on exit")).tag(true)
                        Text(localized("Keep open")).tag(false)
                    }.labelsHidden().pickerStyle(.menu).frame(width: 132).font(.system(size: 10))
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .contextMenu {
            if entry.targetID != nil {
                Button(localized("Remove")) { session.draft.entries.removeAll { $0.id == entry.id } }
            }
        }
    }

    private func closeBinding(_ id: UUID) -> Binding<Bool> {
        Binding(get: { session.draft.entries.first { $0.id == id }?.closeOnExit ?? true }, set: { value in
            if let index = session.draft.entries.firstIndex(where: { $0.id == id }) { session.draft.entries[index].closeOnExit = value }
        })
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                back(localized("Workspace")) { session.screen = .editor }
                Spacer()
                if session.showsFavorites {
                    Button { beginFavorite() } label: { Image(systemName: "plus") }
                        .buttonStyle(NotchButtonStyle()).help(localized("Add Favorite"))
                }
            }
            .frame(height: 26)
            HStack(spacing: 2) {
                pickerTab(localized("Favorites"), favorites: true)
                pickerTab(localized("Applications"), favorites: false)
            }
            .padding(2).background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface))
            if !session.showsFavorites { input(localized("Search applications"), text: $session.query, focus: "search") }
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 5) {
                    if session.showsFavorites {
                        if store.configuration.favorites.isEmpty {
                            VStack(spacing: 10) {
                                Text(localized("No workspace favorites yet"))
                                    .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                                action(localized("Add Favorite")) { beginFavorite() }
                            }
                            .frame(maxWidth: .infinity, minHeight: 100)
                        }
                        ForEach(store.configuration.favorites, id: \.self) { id in
                            if let target = store.target(id) {
                                targetChoice(target).contextMenu {
                                    Button(localized("Remove from Favorites")) { store.unfavorite(id) }
                                }
                            }
                        }
                    } else {
                        if session.isLoadingApplications {
                            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                        }
                        ForEach(matchingApplications) { app in targetChoice(app.target) }
                        if !session.isLoadingApplications && matchingApplications.isEmpty {
                            Text(localized("No applications found")).font(.system(size: 11)).foregroundStyle(Theme.secondary).padding(.top, 15)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            HStack { Spacer(); action(localized("Done"), prominent: true) { session.screen = .editor } }
        }
    }

    private var matchingApplications: [WorkspaceApplication] {
        let value = WorkspaceApplication.normalized(session.query.trimmingCharacters(in: .whitespacesAndNewlines))
        return value.isEmpty ? session.applications : session.applications.filter { $0.searchKey.contains(value) }
    }

    private func pickerTab(_ title: String, favorites: Bool) -> some View {
        Button {
            session.showsFavorites = favorites
            field = favorites ? nil : "search"
        } label: {
            Text(title).font(.system(size: 11, weight: .medium))
                .frame(maxWidth: .infinity).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(session.showsFavorites == favorites ? Theme.surfaceHover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(session.showsFavorites == favorites ? .isSelected : [])
    }

    private func beginFavorite() {
        session.favorite = WorkspaceTarget()
        session.screen = .favorite
        session.error = ""
    }

    private func targetChoice(_ target: WorkspaceTarget) -> some View {
        let existing = store.configuration.targets.first { $0.sameLaunch(as: target) }
        let selected = existing.map { session.draft.targetIDs.contains($0.id) } ?? false
        return Button {
            guard let id = store.upsert(target) else { return }
            if session.draft.targetIDs.contains(id) { session.draft.entries.removeAll { $0.targetID == id } }
            else { session.draft.entries.append(WorkspaceEntry(targetID: id)) }
        } label: {
            HStack(spacing: 9) {
                appIcon(target.applicationPath)
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.name).font(.system(size: 12)).lineLimit(1)
                    if !target.detail.isEmpty { Text(target.detail).font(.system(size: 10)).foregroundStyle(Theme.secondary).lineLimit(1) }
                }
                Spacer()
                Image(systemName: selected ? "checkmark" : "plus").font(.system(size: 11)).foregroundStyle(Theme.secondary)
            }
            .padding(9).background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private var favoriteEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            back(localized("Favorites")) { session.screen = .picker; session.error = "" }
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        input(localized("Application path"), text: $session.favorite.applicationPath, focus: "application")
                        Button { chooseApplication() } label: { Image(systemName: "folder") }
                            .buttonStyle(NotchButtonStyle()).help(localized("Choose Application"))
                    }
                    input(localized("Name"), text: $session.favorite.name, focus: "favoriteName")
                    Picker(localized("Launch"), selection: $session.favorite.kind) {
                        Text(localized("Open application")).tag(WorkspaceTarget.Kind.application)
                        Text(localized("Open folder or document")).tag(WorkspaceTarget.Kind.folder)
                        Text(localized("Yandex profile")).tag(WorkspaceTarget.Kind.browserProfile)
                        Text(localized("Terminal command")).tag(WorkspaceTarget.Kind.command)
                    }.font(.system(size: 11))
                    if session.favorite.kind == .folder || session.favorite.kind == .command {
                        HStack(spacing: 6) {
                            input(localized(session.favorite.kind == .command ? "Working folder" : "Folder or document"), text: $session.favorite.resource, focus: "resource")
                            Button { chooseResource() } label: { Image(systemName: "folder") }.buttonStyle(NotchButtonStyle())
                        }
                    }
                    if session.favorite.kind == .command { input(localized("Command"), text: $session.favorite.command, focus: "command") }
                    if session.favorite.kind == .browserProfile {
                        if yandexProfiles.isEmpty {
                            input(localized("Profile directory"), text: $session.favorite.profile, focus: "profile")
                        } else {
                            Picker(localized("Profile"), selection: $session.favorite.profile) {
                                Text(localized("Choose profile")).tag("")
                                ForEach(yandexProfiles, id: \.directory) { profile in Text(profile.name).tag(profile.directory) }
                            }.font(.system(size: 11))
                        }
                    }
                }
            }
            HStack {
                action(localized("Cancel")) { session.screen = .picker; session.error = "" }
                Spacer()
                action(localized("Save Favorite"), prominent: true) { saveFavorite() }
            }
        }
    }

    private var yandexProfiles: [(directory: String, name: String)] {
        session.yandexProfiles
    }

    private func saveFavorite() {
        guard let bundle = Bundle(url: session.favorite.applicationURL), let identifier = bundle.bundleIdentifier,
              identifier != Bundle.main.bundleIdentifier else { session.error = localized("Choose Application"); return }
        if session.favorite.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            session.favorite.name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? session.favorite.applicationURL.deletingPathExtension().lastPathComponent
        }
        if session.favorite.kind == .browserProfile && (identifier != "ru.yandex.desktop.yandex-browser" || session.favorite.profile.isEmpty) {
            session.error = localized("Choose a Yandex profile directory"); return
        }
        if session.favorite.kind == .folder && session.favorite.resource.isEmpty { session.error = localized("Folder or document"); return }
        if session.favorite.kind == .command && (session.favorite.command.isEmpty || session.favorite.resource.isEmpty) {
            session.error = localized("Choose a command and working folder"); return
        }
        guard let id = store.upsert(session.favorite, favorite: true) else { return }
        if !session.draft.targetIDs.contains(id) { session.draft.entries.append(WorkspaceEntry(targetID: id)) }
        session.error = ""
        session.showsFavorites = true
        session.screen = .picker
    }

    private func chooseApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            session.favorite.applicationPath = url.path
            session.favorite.name = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleName") as? String ?? url.deletingPathExtension().lastPathComponent
        }
    }

    private func chooseResource() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = session.favorite.kind == .folder
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            session.favorite.resource = url.path
        }
    }

    private func appIcon(_ path: String) -> some View {
        Image(nsImage: session.icon(for: path))
            .resizable().scaledToFit().frame(width: 25, height: 25)
    }

    private func input(_ title: String, text: Binding<String>, focus: String) -> some View {
        TextField(title, text: text)
            .textFieldStyle(.plain).font(.system(size: 11)).tint(Theme.secondary)
            .focused($field, equals: focus)
            .frame(minWidth: 0, maxWidth: .infinity)
            .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
    }

    private func back(_ title: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 5) { Image(systemName: "chevron.left"); Text(title) }
                .font(.system(size: 11)).foregroundStyle(Theme.secondary)
        }.buttonStyle(.plain)
    }

    private func action(_ title: String, prominent: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).font(.system(size: 11, weight: .medium))
                .foregroundStyle(prominent ? Color.black : Color.white)
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(prominent ? Color.white : Theme.surface))
        }.buttonStyle(.plain)
    }
}

private struct WorkspaceOrderDrop: DropDelegate {
    let entry: UUID
    @Binding var entries: [WorkspaceEntry]
    @Binding var dragged: UUID?

    func dropEntered(info: DropInfo) {
        guard let dragged, dragged != entry,
              let from = entries.firstIndex(where: { $0.id == dragged }),
              let to = entries.firstIndex(where: { $0.id == entry }) else { return }
        withAnimation(Theme.contentAnimation) { entries.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to) }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { dragged = nil; return true }
}
