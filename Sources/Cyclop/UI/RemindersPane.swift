import SwiftUI

struct RemindersPane: View {
    @ObservedObject var reminders: RemindersStore
    @ObservedObject var privacy: PrivacyMode
    @State private var editing = false
    @State private var editingID: String?
    @State private var title = ""
    @State private var notes = ""
    @State private var hasDue = true
    @State private var due = Date()

    private var hidden: Bool { privacy.hides(.reminders, "reminders") }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch reminders.access {
            case .notRequested:
                Spacer()
                Text(localized("Show and manage your Mac reminders here."))
                    .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                if reminders.requestingAccess {
                    ProgressView().controlSize(.small)
                    Text(localized("Requesting Reminders access…"))
                        .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                } else {
                    Button(localized("Allow Reminders Access")) { Task { await reminders.requestAccess() } }
                }
                Button(localized("Open Privacy Settings")) { reminders.openAccessSettings() }
                    .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                Spacer()
            case .denied:
                Spacer()
                Text(localized("Allow Reminders access in System Settings → Privacy & Security → Reminders."))
                    .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                Button(localized("Open Privacy Settings")) { reminders.openAccessSettings() }
                Spacer()
            case .granted:
                if hidden {
                    Spacer()
                    Button(localized("Show")) { privacy.reveal("reminders") }
                    Spacer()
                } else if editing {
                    editor
                } else {
                    list
                }
            }
            if let failure = reminders.failure {
                Text(failure).font(.system(size: 11)).foregroundStyle(Theme.secondary).textSelection(.enabled)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.top, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { reminders.refreshAccess() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reminders.refreshAccess()
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ForEach(RemindersStore.Filter.allCases) { filter in
                    Button(filter.title) { reminders.filter = filter }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(reminders.filter == filter ? .white : Theme.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(Capsule().fill(reminders.filter == filter ? Theme.surfaceHover : .clear))
                }
                Spacer(minLength: 0)
                Button { edit(nil) } label: { Image(systemName: "plus") }
                    .help(localized("Add Reminder"))
            }
            if reminders.loading && reminders.entries.isEmpty {
                ProgressView().controlSize(.small)
            } else if reminders.visible.isEmpty {
                Text(localized("No reminders for this period."))
                    .font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(reminders.visible) { entry in
                            HStack(alignment: .top, spacing: 9) {
                                Button { reminders.complete(entry) } label: {
                                    Image(systemName: entry.isCompleted ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 15)).foregroundStyle(Theme.secondary)
                                }.help(localized(entry.isCompleted ? "Mark Incomplete" : "Complete Reminder"))
                                Button { edit(entry) } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(entry.title).font(.system(size: 12)).multilineTextAlignment(.leading)
                                            .strikethrough(entry.isCompleted).opacity(entry.isCompleted ? 0.55 : 1)
                                        if !entry.notes.isEmpty {
                                            Text(entry.notes).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                                                .lineLimit(2).multilineTextAlignment(.leading)
                                        }
                                        if let due = entry.due {
                                            Text(due, style: .date).font(.system(size: 10)).foregroundStyle(Theme.tertiary)
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }
                            }
                        }
                    }
                }
            }
            HStack {
                Button(localized(reminders.showCompleted ? "Hide Completed" : "Show Completed")) {
                    reminders.showCompleted.toggle()
                }.font(.system(size: 10)).foregroundStyle(Theme.secondary)
                Spacer(minLength: 0)
                Button(localized("Open Reminders")) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Reminders.app"))
                }.font(.system(size: 10)).foregroundStyle(Theme.secondary)
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(localized("Reminder title"), text: $title)
                .textFieldStyle(.plain).font(.system(size: 14))
                .padding(9).background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
            TextEditor(text: $notes)
                .font(.system(size: 12)).scrollContentBackground(.hidden)
                .padding(6).background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
            Toggle(localized("Due date"), isOn: $hasDue).toggleStyle(.checkbox).font(.system(size: 11))
            if hasDue {
                DatePicker(localized("Date"), selection: $due, displayedComponents: [.date])
                    .datePickerStyle(.field).font(.system(size: 11))
            }
            HStack {
                Button(localized("Cancel")) { editing = false }
                Spacer()
                Button(localized("Save")) {
                    if reminders.save(id: editingID, title: title, notes: notes, due: hasDue ? due : nil) { editing = false }
                }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.font(.system(size: 12))
        }
    }

    private func edit(_ entry: RemindersStore.Entry?) {
        editingID = entry?.id
        title = entry?.title ?? ""
        notes = entry?.notes ?? ""
        hasDue = entry == nil ? reminders.filter != .all : entry?.due != nil
        due = entry?.due ?? Calendar.current.date(byAdding: .day, value: reminders.filter == .tomorrow ? 1 : 0, to: Date()) ?? Date()
        editing = true
    }
}
