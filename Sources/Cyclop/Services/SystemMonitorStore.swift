import Combine
import Darwin
import Foundation

struct MonitorProcess: Identifiable, Sendable {
    let id: Int32
    let name: String
    let memory: UInt64?
    let cpu: Double?
    let threads: Int
    let user: String
    let uid: uid_t
    let startSeconds: UInt64
    let startMicroseconds: UInt64
}

struct MonitorProcessGroup: Identifiable {
    let name: String
    let members: [MonitorProcess]
    let memory: UInt64?
    let cpu: Double?
    let threads: Int
    let user: String?
    var id: String { name }

    static func make(_ processes: [MonitorProcess], sort: SystemMonitorStore.Sort) -> [Self] {
        Dictionary(grouping: processes, by: \.name).map { name, members in
            let memory = members.compactMap(\.memory)
            let cpu = members.compactMap(\.cpu)
            let users = Set(members.map(\.user))
            return Self(name: name, members: members.sorted { a, b in
                let lhs = sort == .memory ? a.memory.map(Double.init) : a.cpu
                let rhs = sort == .memory ? b.memory.map(Double.init) : b.cpu
                return lhs == rhs ? a.id < b.id : (lhs ?? -1) > (rhs ?? -1)
            }, memory: memory.count == members.count ? memory.reduce(0, +) : nil,
               cpu: cpu.count == members.count ? cpu.reduce(0, +) : nil,
               threads: members.reduce(0) { $0 + $1.threads }, user: users.count == 1 ? users.first : nil)
        }.sorted { a, b in
            let lhs = sort == .memory ? a.memory.map(Double.init) : a.cpu
            let rhs = sort == .memory ? b.memory.map(Double.init) : b.cpu
            return lhs == rhs ? a.name < b.name : (lhs ?? -1) > (rhs ?? -1)
        }
    }
}

struct MonitorSnapshot: Sendable {
    enum Pressure: Int32, Sendable {
        case normal = 1, warning = 2, critical = 4
    }

    let date: Date
    let physical: UInt64
    let applications: UInt64
    let wired: UInt64
    let compressed: UInt64
    let cached: UInt64
    let swap: UInt64?
    let pressure: Pressure?
    let cpu: Double?
    let processes: [MonitorProcess]
    let unavailable: Int

    var used: UInt64 { applications + wired + compressed }
}

/// Only the visible monitor tab runs a clock. Sampling stays on its own actor,
/// and the pane observes this store directly rather than redrawing the shell.
@MainActor
final class SystemMonitorStore: ObservableObject {
    enum Sort { case memory, cpu }
    struct Point: Identifiable {
        let date: Date
        let cpu: Double
        var id: Date { date }
    }

    @Published private(set) var snapshot: MonitorSnapshot?
    @Published private(set) var history: [Point] = []
    @Published private(set) var unavailable = false
    @Published var sort: Sort = .memory
    @Published var expandedGroups: Set<String> = []
    @Published var pendingTermination: MonitorProcess?
    private let sampler = SystemMonitorSampler()
    private var task: Task<Void, Never>?
    private var generation = 0

    func setActive(_ active: Bool) {
        guard active else {
            pendingTermination = nil
            generation += 1
            task?.cancel()
            task = nil
            return
        }
        guard task == nil else { return }
        generation += 1
        let current = generation
        snapshot = nil
        history = []
        unavailable = false
        let sampler = sampler
        task = Task { [weak self] in
            await sampler.reset()
            while !Task.isCancelled {
                let next = await sampler.sample()
                guard !Task.isCancelled, let self, self.generation == current else { return }
                self.snapshot = next
                self.unavailable = next == nil
                if let next, let cpu = next.cpu {
                    self.history.append(Point(date: next.date, cpu: cpu))
                    self.history.removeAll { $0.date < next.date.addingTimeInterval(-60) }
                }
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
            }
        }
    }
}

/// No shell commands, task-for-pid entitlements, or privileged helper.
/// Inaccessible or exited processes are skipped; missing rusage stays nil.
actor SystemMonitorSampler {
    private struct Previous {
        let startSeconds: UInt64
        let startMicroseconds: UInt64
        let ticks: UInt64
    }
    private var previousCPU: [UInt32]?
    private var previousProcesses: [Int32: Previous] = [:]
    private var previousTime: UInt64?
    private var users: [uid_t: String] = [:]

    func reset() {
        previousCPU = nil
        previousProcesses = [:]
        previousTime = nil
    }

    func sample() -> MonitorSnapshot? {
        var vm = vm_statistics64_data_t()
        var vmCount = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let vmResult = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &vmCount)
            }
        }
        guard vmResult == KERN_SUCCESS,
              let physical = sysctl("hw.memsize", initial: UInt64(0)) else { return nil }
        var page: vm_size_t = 0
        guard host_page_size(mach_host_self(), &page) == KERN_SUCCESS else { return nil }
        let pageSize = UInt64(page)

        var load = host_cpu_load_info_data_t()
        var cpuCount = mach_msg_type_number_t(MemoryLayout.size(ofValue: load) / MemoryLayout<integer_t>.size)
        let cpuResult = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(cpuCount)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &cpuCount)
            }
        }
        var cpu: Double?
        if cpuResult == KERN_SUCCESS {
            let ticks = withUnsafeBytes(of: load.cpu_ticks) { Array($0.bindMemory(to: UInt32.self)) }
            if let previousCPU {
                let deltas = zip(ticks, previousCPU).map { UInt64($0 &- $1) }
                let total = deltas.reduce(0, +)
                if total > 0 { cpu = 100 * Double(total - deltas[Int(CPU_STATE_IDLE)]) / Double(total) }
            }
            previousCPU = ticks
        } else { previousCPU = nil }

        let now = mach_absolute_time()
        var timebase = mach_timebase_info_data_t()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom != 0 else { return nil }
        let elapsed = previousTime.map { Double(now &- $0) * Double(timebase.numer) / Double(timebase.denom) }
        previousTime = now
        let result = processes(elapsedNanoseconds: elapsed, timebase: timebase)
        let internalPages = UInt64(vm.internal_page_count)
        let purgeablePages = UInt64(vm.purgeable_count)
        let swap = sysctl("vm.swapusage", initial: xsw_usage())
        let pressure = sysctl("kern.memorystatus_vm_pressure_level", initial: Int32(0))
        return MonitorSnapshot(
            date: Date(), physical: physical,
            applications: (internalPages - min(internalPages, purgeablePages)) * pageSize,
            wired: UInt64(vm.wire_count) * pageSize,
            compressed: UInt64(vm.compressor_page_count) * pageSize,
            cached: (UInt64(vm.external_page_count) + purgeablePages) * pageSize,
            swap: swap?.xsu_used, pressure: pressure.flatMap(MonitorSnapshot.Pressure.init(rawValue:)),
            cpu: cpu, processes: result.rows, unavailable: result.unavailable
        )
    }

    private func processes(elapsedNanoseconds: Double?, timebase: mach_timebase_info_data_t)
        -> (rows: [MonitorProcess], unavailable: Int) {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { previousProcesses = [:]; return ([], 0) }
        var pids = [Int32](repeating: 0, count: Int(estimate) + 512)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard count > 0, count <= pids.count else { previousProcesses = [:]; return ([], 0) }
        var rows: [MonitorProcess] = []
        var missing = 0
        var next: [Int32: Previous] = [:]
        for pid in pids.prefix(Int(count)) where pid > 0 {
            var info = proc_taskallinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size) == size else {
                missing += 1
                continue
            }
            var usage = rusage_info_v2()
            let usageResult = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
                }
            }
            var name = [CChar](repeating: 0, count: 256)
            let nameResult = name.withUnsafeMutableBytes { proc_name(pid, $0.baseAddress, UInt32($0.count)) }
            let ticks = info.ptinfo.pti_total_user &+ info.ptinfo.pti_total_system
            let start = Previous(startSeconds: info.pbsd.pbi_start_tvsec,
                                 startMicroseconds: info.pbsd.pbi_start_tvusec, ticks: ticks)
            var cpu: Double?
            if let elapsedNanoseconds, elapsedNanoseconds > 0, let old = previousProcesses[pid],
               old.startSeconds == start.startSeconds, old.startMicroseconds == start.startMicroseconds,
               ticks >= old.ticks {
                cpu = 100 * Double(ticks - old.ticks) * Double(timebase.numer)
                    / Double(timebase.denom) / elapsedNanoseconds
            }
            next[pid] = start
            let uid = info.pbsd.pbi_uid
            if users[uid] == nil {
                users[uid] = getpwuid(uid).map { String(cString: $0.pointee.pw_name) } ?? String(uid)
            }
            rows.append(MonitorProcess(id: pid, name: nameResult > 0 ? String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : "PID \(pid)",
                                       memory: usageResult == 0 ? usage.ri_phys_footprint : nil,
                                       cpu: cpu, threads: Int(info.ptinfo.pti_threadnum), user: users[uid]!, uid: uid,
                                       startSeconds: start.startSeconds, startMicroseconds: start.startMicroseconds))
        }
        previousProcesses = next
        return (rows, missing)
    }

    private func sysctl<T>(_ name: String, initial: T) -> T? {
        var value = initial
        var size = MemoryLayout<T>.size
        let result = withUnsafeMutablePointer(to: &value) {
            Darwin.sysctlbyname(name, $0, &size, nil, 0)
        }
        return result == 0 && size == MemoryLayout<T>.size ? value : nil
    }
}
