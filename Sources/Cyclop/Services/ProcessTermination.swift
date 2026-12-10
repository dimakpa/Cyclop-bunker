import Darwin
import Foundation

enum ProcessTermination {
    enum Result: Equatable {
        case requested, noLongerRunning, identityChanged, notAllowed
        case failed(Int32)
    }

    static func canTerminate(_ process: MonitorProcess) -> Bool {
        process.id > 1 && process.id != getpid() && process.uid == geteuid() && process.uid != 0
    }

    /// Re-read the start time immediately before signalling: a PID from an
    /// older sample may already belong to a different process.
    static func terminate(_ process: MonitorProcess) -> Result {
        guard canTerminate(process) else { return .notAllowed }
        var current = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: current))
        guard proc_pidinfo(process.id, PROC_PIDTBSDINFO, 0, &current, size) == size else {
            let error = errno
            return error == ESRCH ? .noLongerRunning : .failed(error)
        }
        guard current.pbi_start_tvsec == process.startSeconds,
              current.pbi_start_tvusec == process.startMicroseconds,
              current.pbi_uid == process.uid else { return .identityChanged }
        guard Darwin.kill(process.id, SIGTERM) == 0 else {
            let error = errno
            return error == ESRCH ? .noLongerRunning : .failed(error)
        }
        // SIGTERM is a request, not proof of exit: some processes handle or
        // ignore it. The next samples show whether the process actually left.
        return .requested
    }
}
