import Foundation
import Testing
import EventKit
@testable import Cyclop

struct RemindersFilterTests {
    @MainActor @Test func permissionCompletionIsUsedWhileAuthorizationStatusIsStale() async {
        @MainActor final class Status { var value: EKAuthorizationStatus = .notDetermined }
        let status = Status()
        let store = RemindersStore(authorizationStatus: { status.value }, requestPermission: { (true, nil) })
        await store.requestAccess()
        #expect(store.access == .granted)
        #expect(!store.requestingAccess)
        store.refreshAccess()
        #expect(store.access == .granted)
        status.value = .denied
        store.refreshAccess()
        #expect(store.access == .denied)
        status.value = .notDetermined
        store.refreshAccess()
        #expect(store.access == .notRequested)
    }

    @MainActor @Test func permissionFailureIsVisibleInsteadOfReturningToTheSameButton() async {
        let store = RemindersStore(authorizationStatus: { .notDetermined }, requestPermission: { (false, "Permission service unavailable") })
        await store.requestAccess()
        #expect(store.access == .denied)
        #expect(store.failure == "Permission service unavailable")
        #expect(!store.requestingAccess)
        #expect(store.entries.isEmpty)
    }

    @MainActor @Test func repeatedPressesDoNotCreateConcurrentRequests() async {
        @MainActor final class Request {
            var completion: CheckedContinuation<(Bool, String?), Never>?
            var count = 0
        }
        let request = Request()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let store = RemindersStore(authorizationStatus: { .notDetermined }, requestPermission: {
            request.count += 1
            return await withCheckedContinuation { completion in
                request.completion = completion
                signal.yield()
            }
        })
        let task = Task { await store.requestAccess() }
        for await _ in started { break }
        #expect(store.requestingAccess)
        await store.requestAccess()
        #expect(request.count == 1)
        store.stop()
        request.completion?.resume(returning: (true, nil))
        await task.value
        signal.finish()
        #expect(store.access == .granted)
        #expect(!store.loading)
        #expect(!store.requestingAccess)
    }

    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return result
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @Test func undatedRemindersAppearOnlyInAll() {
        let now = date(2026, 10, 26, 12)
        #expect(RemindersStore.includes(nil, in: .all, now: now, calendar: calendar))
        #expect(!RemindersStore.includes(nil, in: .today, now: now, calendar: calendar))
        #expect(!RemindersStore.includes(nil, in: .tomorrow, now: now, calendar: calendar))
    }

    @Test func todayIncludesOverdueButNotTomorrow() {
        let now = date(2026, 10, 26, 12)
        #expect(RemindersStore.includes(date(2026, 10, 25), in: .today, now: now, calendar: calendar))
        #expect(RemindersStore.includes(date(2026, 10, 26, 23), in: .today, now: now, calendar: calendar))
        #expect(!RemindersStore.includes(date(2026, 10, 27), in: .today, now: now, calendar: calendar))
    }

    @Test func tomorrowUsesCalendarDaysAcrossDaylightSaving() {
        // 25 October is 25 hours long in Berlin. Midnight + 86400 is still today.
        let now = date(2026, 10, 25, 12)
        #expect(!RemindersStore.includes(date(2026, 10, 25, 23), in: .tomorrow, now: now, calendar: calendar))
        #expect(RemindersStore.includes(date(2026, 10, 26), in: .tomorrow, now: now, calendar: calendar))
        #expect(!RemindersStore.includes(date(2026, 10, 27), in: .tomorrow, now: now, calendar: calendar))
    }

    @Test func todayShowsCompletedDueTodayButNotOldCompletedItems() {
        let now = date(2026, 10, 26, 12)
        #expect(RemindersStore.includes(date(2026, 10, 26), isCompleted: true, in: .today, now: now, calendar: calendar))
        #expect(!RemindersStore.includes(date(2026, 10, 25), isCompleted: true, in: .today, now: now, calendar: calendar))
        #expect(!RemindersStore.includes(date(2026, 10, 27), isCompleted: true, in: .today, now: now, calendar: calendar))
        #expect(RemindersStore.includes(date(2026, 10, 25), isCompleted: true, in: .all, now: now, calendar: calendar))
        #expect(RemindersStore.includes(nil, isCompleted: true, in: .all, now: now, calendar: calendar))
    }
}
