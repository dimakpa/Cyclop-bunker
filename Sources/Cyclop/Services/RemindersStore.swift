import AppKit
@preconcurrency import EventKit

@MainActor
final class RemindersStore: ObservableObject {
    enum Access { case notRequested, granted, denied }
    enum Filter: String, CaseIterable, Identifiable {
        case today, tomorrow, all
        var id: String { rawValue }
        var title: String {
            switch self {
            case .today: return localized("Today")
            case .tomorrow: return localized("Tomorrow")
            case .all: return localized("All")
            }
        }
    }

    struct Entry: Identifiable, Sendable {
        let id: String
        let title: String
        let notes: String
        let due: Date?
        let isCompleted: Bool
    }

    @Published private(set) var access: Access = .notRequested
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var loading = false
    @Published private(set) var requestingAccess = false
    @Published var failure: String?
    @Published var filter: Filter = .today
    @Published var showCompleted = true

    private let store: EKEventStore
    private let authorizationStatus: @MainActor () -> EKAuthorizationStatus
    private let requestPermission: @MainActor () async -> (Bool, String?)
    private var confirmedAccess = false
    private var observers: [NSObjectProtocol] = []
    private var generation = 0
    private var enabled = false

    init(authorizationStatus: @escaping @MainActor () -> EKAuthorizationStatus = { EKEventStore.authorizationStatus(for: .reminder) },
         requestPermission: (@MainActor () async -> (Bool, String?))? = nil) {
        let eventStore = EKEventStore()
        store = eventStore
        self.authorizationStatus = authorizationStatus
        self.requestPermission = requestPermission ?? {
            await withCheckedContinuation { continuation in
                eventStore.requestFullAccessToReminders { granted, error in
                    continuation.resume(returning: (granted, error?.localizedDescription))
                }
            }
        }
    }

    private func currentAccess() -> Access {
        switch authorizationStatus() {
        case .fullAccess: return .granted
        // EventKit can report notDetermined immediately after its completion
        // has granted this store access. Honor that result for this session;
        // an explicit denial/restriction always takes precedence.
        case .notDetermined: return confirmedAccess ? .granted : .notRequested
        default:
            confirmedAccess = false
            return .denied
        }
    }

    func refreshAccess() {
        if enabled { start() }
        else { access = currentAccess() }
    }

    func openAccessSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") else { return }
        NSWorkspace.shared.open(url)
    }

    var visible: [Entry] {
        entries.filter {
            (showCompleted || !$0.isCompleted) && Self.includes($0.due, isCompleted: $0.isCompleted, in: filter, now: Date(), calendar: .current)
        }
    }

    // Calendar arithmetic, not 86400 seconds: local days can be 23 or 25 hours.
    nonisolated static func includes(_ due: Date?, isCompleted: Bool = false, in filter: Filter, now: Date, calendar: Calendar) -> Bool {
        if filter == .all { return true }
        guard let due, let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return false }
        if filter == .today {
            return isCompleted ? calendar.isDate(due, inSameDayAs: now) : due < tomorrow
        }
        return calendar.isDate(due, inSameDayAs: tomorrow)
    }

    func start() {
        enabled = true
        access = currentAccess()
        guard access == .granted else {
            generation += 1
            entries = []
            loading = false
            return
        }
        if observers.isEmpty {
            for name in [Notification.Name.EKEventStoreChanged, .NSCalendarDayChanged, .NSSystemTimeZoneDidChange] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { @Sendable [weak self] _ in
                    Task { @MainActor in self?.reload() }
                })
            }
        }
        reload()
    }

    func stop() {
        enabled = false
        generation += 1
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        entries = []
        loading = false
    }

    func requestAccess() async {
        guard !requestingAccess else { return }
        requestingAccess = true
        failure = nil
        defer { requestingAccess = false }
        let (granted, message) = await requestPermission()
        guard granted else {
            confirmedAccess = false
            access = .denied
            failure = message
            generation += 1
            entries = []
            loading = false
            return
        }
        confirmedAccess = true
        access = .granted
        // Discard data cached before the grant, without re-requesting access.
        store.reset()
        if enabled { start() }
    }

    func reload() {
        guard enabled else { return }
        guard currentAccess() == .granted else { start(); return }
        generation += 1
        let request = generation
        loading = true
        let predicate = store.predicateForReminders(in: nil)
        store.fetchReminders(matching: predicate) { @Sendable [weak self] reminders in
            let snapshot = reminders?.map { reminder in
                Entry(id: reminder.calendarItemIdentifier, title: reminder.title ?? "", notes: reminder.notes ?? "",
                      due: reminder.dueDateComponents.flatMap { components in
                          (components.calendar ?? Calendar.current).date(from: components)
                      }, isCompleted: reminder.isCompleted)
            }.sorted {
                if $0.isCompleted != $1.isCompleted { return !$0.isCompleted }
                if $0.due != $1.due { return ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            Task { @MainActor in
                guard let self, self.generation == request else { return }
                self.loading = false
                guard let snapshot else {
                    self.failure = localized("Could not load reminders.")
                    return
                }
                self.entries = snapshot
                self.failure = nil
            }
        }
    }

    @discardableResult
    func save(id: String?, title: String, notes: String, due: Date?) -> Bool {
        guard currentAccess() == .granted else { start(); return false }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let reminder: EKReminder
        if let id {
            guard let existing = store.calendarItem(withIdentifier: id) as? EKReminder else {
                failure = localized("This reminder is no longer available.")
                reload()
                return false
            }
            reminder = existing
        } else {
            reminder = EKReminder(eventStore: store)
            guard let calendar = store.defaultCalendarForNewReminders() else {
                failure = localized("No default reminders list is available.")
                return false
            }
            reminder.calendar = calendar
        }
        reminder.title = trimmed
        reminder.notes = notes
        // Preserve time, alarms and recurrence on existing items if only text changed.
        let existingDue = reminder.dueDateComponents.flatMap { ($0.calendar ?? Calendar.current).date(from: $0) }
        if existingDue != due {
            reminder.dueDateComponents = due.map { Calendar.current.dateComponents([.year, .month, .day], from: $0) }
        }
        do {
            try store.save(reminder, commit: true)
            reload()
            return true
        } catch {
            store.reset()
            failure = error.localizedDescription
            return false
        }
    }

    func complete(_ entry: Entry) {
        guard let reminder = store.calendarItem(withIdentifier: entry.id) as? EKReminder else { reload(); return }
        reminder.isCompleted = !entry.isCompleted
        do {
            try store.save(reminder, commit: true)
            reload()
        } catch {
            store.reset()
            failure = error.localizedDescription
        }
    }
}
