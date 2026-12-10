import Darwin
import Foundation
import Testing
@testable import Cyclop

struct SystemMonitorProcessTests {
    private func row(_ pid: Int32, _ name: String, memory: UInt64? = 10, cpu: Double? = 1,
                     user: String = "test", uid: uid_t = geteuid(), start: UInt64 = 1,
                     microseconds: UInt64 = 0) -> MonitorProcess {
        MonitorProcess(id: pid, name: name, memory: memory, cpu: cpu, threads: 2, user: user,
                       uid: uid, startSeconds: start, startMicroseconds: microseconds)
    }

    @Test func exactNamesGroupWithoutMergingBrowserProcessTypes() {
        let groups = MonitorProcessGroup.make([
            row(10, "Yandex Helper (Renderer)", memory: 100, cpu: 25),
            row(11, "Yandex Helper (Renderer)", memory: 200, cpu: 125),
            row(12, "Yandex Helper (GPU)", memory: 50),
            row(13, "yandex Helper (Renderer)", memory: 40)
        ], sort: .memory)
        #expect(groups.count == 3)
        #expect(groups.first?.name == "Yandex Helper (Renderer)")
        #expect(groups.first?.members.map(\.id) == [11, 10])
        #expect(groups.first?.memory == 300)
        #expect(groups.first?.cpu == 150)
        #expect(groups.first?.threads == 4)
    }

    @Test func cpuSortUsesGroupTotalsAndMissingCountersStayUnknown() {
        let groups = MonitorProcessGroup.make([
            row(10, "A", memory: 100, cpu: 30), row(11, "A", memory: nil, cpu: 30, user: "other"),
            row(12, "B", memory: 200, cpu: 50), row(13, "C", cpu: nil)
        ], sort: .cpu)
        #expect(groups.map(\.name) == ["A", "B", "C"])
        #expect(groups.first?.memory == nil)
        #expect(groups.first?.user == nil)
        #expect(groups.last?.cpu == nil)
    }

    @Test func unknownMetricsHaveStableOrdering() {
        let groups = MonitorProcessGroup.make([
            row(11, "B", memory: nil), row(12, "A", memory: nil), row(10, "A", memory: nil)
        ], sort: .memory)
        #expect(groups.map(\.name) == ["A", "B"])
        #expect(groups.first?.members.map(\.id) == [10, 12])
    }

    @Test func systemForeignAndOwnProcessesCannotBeSignalled() {
        #expect(ProcessTermination.terminate(row(1, "launchd")) == .notAllowed)
        #expect(ProcessTermination.terminate(row(getpid(), "Cyclop")) == .notAllowed)
        #expect(ProcessTermination.terminate(row(123, "system", uid: 0)) == .notAllowed)
        #expect(ProcessTermination.terminate(row(123, "other", uid: geteuid() &+ 1)) == .notAllowed)
    }

    @MainActor @Test func closingMonitorCancelsPendingConfirmation() {
        let store = SystemMonitorStore()
        store.pendingTermination = row(123, "sleep")
        store.setActive(false)
        #expect(store.pendingTermination == nil)
    }

    private func child() throws -> (Process, MonitorProcess) {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["60"]
        try child.run()
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(child.processIdentifier, PROC_PIDTBSDINFO, 0, &info, size) == size else {
            child.terminate()
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return (child, row(child.processIdentifier, "sleep", uid: info.pbi_uid,
                           start: info.pbi_start_tvsec, microseconds: info.pbi_start_tvusec))
    }

    @Test func changedIdentityDoesNotTerminateTheProcess() throws {
        let (child, captured) = try child()
        defer { if child.isRunning { child.terminate() } }
        let stale = row(captured.id, captured.name, uid: captured.uid,
                        start: captured.startSeconds + 1, microseconds: captured.startMicroseconds)
        #expect(ProcessTermination.terminate(stale) == .identityChanged)
        #expect(child.isRunning)
    }

    @Test func terminationSignalsOnlyTheSelectedChild() async throws {
        let (selected, captured) = try child()
        let (neighbour, _) = try child()
        defer {
            if selected.isRunning { selected.terminate() }
            if neighbour.isRunning { neighbour.terminate() }
        }
        #expect(ProcessTermination.terminate(captured) == .requested)
        for _ in 0..<100 {
            if !selected.isRunning { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(!selected.isRunning)
        #expect(selected.terminationReason == .uncaughtSignal)
        #expect(selected.terminationStatus == SIGTERM)
        #expect(neighbour.isRunning)
        #expect(ProcessTermination.terminate(captured) == .noLongerRunning)
    }
}
