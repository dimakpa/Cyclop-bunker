import SwiftUI

struct SystemMonitorPane: View {
    @ObservedObject var monitor: SystemMonitorStore
    private var sort: SystemMonitorStore.Sort { monitor.sort }
    @State private var selected: Int32?
    private let accent = Color(red: 0.94, green: 0.68, blue: 0.40)

    @State private var selectedGroup: String?
    private var pendingTermination: MonitorProcess? { monitor.pendingTermination }
    @State private var terminationFeedback: String?

    private var groups: [MonitorProcessGroup] {
        MonitorProcessGroup.make(monitor.snapshot?.processes ?? [], sort: sort)
    }

    var body: some View {
        VStack(spacing: 8) {
            toolbar
            if let snapshot = monitor.snapshot {
                metrics(snapshot)
                HStack(alignment: .top, spacing: 14) {
                    cpuHistory
                        .frame(maxWidth: .infinity)
                    memoryDetails(snapshot)
                        .frame(maxWidth: .infinity)
                }
                .frame(height: 76)
                processTable
                footer(snapshot)
            } else {
                Spacer()
                if monitor.unavailable {
                    Label("System metrics unavailable", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.secondary)
                } else {
                    ProgressView().controlSize(.small)
                    Text("Reading system metrics…").foregroundStyle(Theme.secondary)
                }
                Spacer()
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.white)
        .allowsHitTesting(pendingTermination == nil)
        .overlay {
            if let process = pendingTermination { terminationConfirmation(process) }
        }
    }

    private var toolbar: some View {
        HStack {
            HStack(spacing: 2) {
                ForEach([SystemMonitorStore.Sort.memory, .cpu], id: \.self) { value in
                    Button {
                        monitor.sort = value
                        selected = nil
                        selectedGroup = nil
                        terminationFeedback = nil
                    } label: {
                        Text(value == .memory ? localized("Memory") : "CPU")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 12)
                            .frame(height: 23)
                            .background(RoundedRectangle(cornerRadius: 5).fill(sort == value ? Color.white.opacity(0.16) : .clear))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(sort == value ? [.isSelected] : [])
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.surface))
            Spacer()
            HStack(spacing: 5) {
                Circle().fill(monitor.snapshot == nil ? Theme.tertiary : accent).frame(width: 4, height: 4)
                Text("Every second").font(.system(size: 9)).foregroundStyle(Theme.secondary)
            }
        }
    }

    private func metrics(_ snapshot: MonitorSnapshot) -> some View {
        HStack(spacing: 7) {
            metric("Memory", value: Self.gib(snapshot.used), unit: "/ \(Self.gib(snapshot.physical)) \(localized("GiB"))", caption: pressureTitle(snapshot.pressure))
                .help(localized("Memory pressure reflects how hard macOS is working to supply memory, including compression and swap."))
            metric("CPU", value: snapshot.cpu.map(Self.number) ?? "—", unit: "%", caption: localized("Whole system · 0–100%"))
            metric("Swap", value: snapshot.swap.map(Self.gib) ?? "—", unit: localized("GiB"), caption: localized("Used on disk"))
        }
        .frame(height: 59)
    }

    private func metric(_ title: String, value: String, unit: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(localized(title).uppercased())
                .font(.system(size: 8, weight: .medium)).tracking(0.6)
                .foregroundStyle(Theme.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(size: 21, weight: .medium)).monospacedDigit()
                Text(unit).font(.system(size: 9)).foregroundStyle(Theme.secondary)
            }
            Text(caption).font(.system(size: 8)).foregroundStyle(Theme.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.055)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }

    private var cpuHistory: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("CPU · 60 seconds")
                Spacer()
                Text("100%")
            }
            .font(.system(size: 8)).foregroundStyle(Theme.secondary)
            GeometryReader { geometry in
                let points = monitor.history
                let end = monitor.snapshot?.date ?? Date()
                let positions = points.map { point in
                    CGPoint(x: max(0, 1 + point.date.timeIntervalSince(end) / 60) * geometry.size.width,
                            y: (1 - min(100, max(0, point.cpu)) / 100) * geometry.size.height)
                }
                ZStack {
                    Path { path in
                        for fraction in [0.0, 0.5, 1.0] {
                            let y = fraction * geometry.size.height
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(x: geometry.size.width, y: y))
                        }
                    }.stroke(Theme.hairline, lineWidth: 0.5)
                    Path { path in
                        guard let first = positions.first, let last = positions.last else { return }
                        path.move(to: CGPoint(x: first.x, y: geometry.size.height))
                        positions.forEach { path.addLine(to: $0) }
                        path.addLine(to: CGPoint(x: last.x, y: geometry.size.height))
                        path.closeSubpath()
                    }.fill(LinearGradient(colors: [accent.opacity(0.28), accent.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                    Path { path in
                        guard let first = positions.first else { return }
                        path.move(to: first)
                        positions.dropFirst().forEach { path.addLine(to: $0) }
                    }.stroke(accent, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                    if let last = positions.last {
                        Circle().fill(accent).frame(width: 3, height: 3).position(last)
                    }
                }
            }
            HStack { Text("−60 s"); Spacer(); Text("Now") }
                .font(.system(size: 8)).foregroundStyle(Theme.tertiary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(localized("CPU · 60 seconds"))
        .accessibilityValue(monitor.snapshot?.cpu.map { "\(Self.number($0))%" } ?? "—")
    }

    private func memoryDetails(_ snapshot: MonitorSnapshot) -> some View {
        VStack(spacing: 4) {
            memoryLine("App Memory", bytes: snapshot.applications, color: accent)
            memoryLine("Wired Memory", bytes: snapshot.wired, color: Color(red: 0.68, green: 0.58, blue: 0.87))
            memoryLine("Compressed", bytes: snapshot.compressed, color: Color.white.opacity(0.8))
            memoryLine("Cached Files", bytes: snapshot.cached, color: Theme.tertiary)
        }
        .padding(.top, 1)
    }

    private func memoryLine(_ title: String, bytes: UInt64, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 4, height: 4)
            Text(localized(title)).foregroundStyle(Theme.secondary)
            Spacer(minLength: 2)
            Text("\(Self.gib(bytes)) \(localized("GiB"))").monospacedDigit()
        }
        .font(.system(size: 9))
    }

    private var processTable: some View {
        VStack(spacing: 0) {
            columns(name: localized("Process"), memory: sort == .memory ? localized("Memory ↓") : "CPU ↓",
                    threads: localized("Threads"), ports: localized("Ports"), pid: "PID", user: localized("User"))
                .font(.system(size: 8)).foregroundStyle(Theme.secondary)
                .frame(height: 19)
                .background(Color.white.opacity(0.04))
                .help(localized("CPU per process: 100% = one core. Ports are Mach ports, not network ports; their count is unavailable."))
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(groups) { group in
                            if group.members.count > 1 {
                                groupRow(group)
                                if monitor.expandedGroups.contains(group.name) {
                                    ForEach(group.members) { process in processRow(process, indented: true) }
                                }
                            } else if let process = group.members.first {
                                processRow(process, indented: false)
                            }
                        }
                    }
                    .id("monitor-process-top")
                }
                .onChange(of: sort) { _, _ in proxy.scrollTo("monitor-process-top", anchor: .top) }
            }
            .frame(height: 125)
            .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
    }

    private func groupRow(_ group: MonitorProcessGroup) -> some View {
        let expanded = monitor.expandedGroups.contains(group.name)
        return Button {
            if expanded { monitor.expandedGroups.remove(group.name) }
            else { monitor.expandedGroups.insert(group.name) }
            selectedGroup = group.name
            selected = nil
            terminationFeedback = nil
        } label: {
            columns(name: group.name,
                    memory: sort == .memory ? group.memory.map(Self.bytes) ?? "—" : group.cpu.map { "\(Self.number($0))%" } ?? "—",
                    threads: String(group.threads), ports: "—", pid: "—", user: group.user ?? localized("Multiple"),
                    expanded: expanded, count: group.members.count)
                .font(.system(size: 9, weight: .medium)).foregroundStyle(.white)
                .frame(height: 25)
                .background(selectedGroup == group.name ? accent.opacity(0.13) : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(localized("%@ · %d processes. Click to expand. Totals include only available processes.", group.name, group.members.count))
        .accessibilityLabel(localized("%@ · %d processes", group.name, group.members.count))
        .accessibilityValue(expanded ? localized("Expanded") : localized("Collapsed"))
    }

    private func processRow(_ process: MonitorProcess, indented: Bool) -> some View {
        Button {
            selected = selected == process.id ? nil : process.id
            selectedGroup = nil
            terminationFeedback = nil
        } label: {
            columns(name: process.name,
                    memory: sort == .memory ? process.memory.map(Self.bytes) ?? "—" : process.cpu.map { "\(Self.number($0))%" } ?? "—",
                    threads: String(process.threads), ports: "—", pid: String(process.id), user: process.user,
                    indented: indented)
                .font(.system(size: 9)).foregroundStyle(.white)
                .frame(height: 25)
                .background(selected == process.id ? accent.opacity(0.13) : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(process.name)\nPID \(process.id) · \(process.user) · \(process.memory.map(Self.bytes) ?? "—")")
        .contextMenu {
            Button("Terminate Process…", role: .destructive) { monitor.pendingTermination = process }
                .disabled(!ProcessTermination.canTerminate(process))
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            if ProcessTermination.canTerminate(process) { monitor.pendingTermination = process }
        })
    }

    private func terminationConfirmation(_ process: MonitorProcess) -> some View {
        ZStack {
            Color.black.opacity(0.8)
            VStack(alignment: .leading, spacing: 12) {
                Text(localized("Terminate %@?", process.name))
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                Text("PID \(String(process.id)) · \(process.user)")
                    .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                Text("The tab or application may close. Unsaved data may be lost.")
                    .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Cancel") { monitor.pendingTermination = nil }
                        .keyboardShortcut(.cancelAction)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.surfaceHover))
                    Button("Terminate", role: .destructive) {
                        terminationFeedback = terminationMessage(ProcessTermination.terminate(process), pid: process.id)
                        monitor.pendingTermination = nil
                    }
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.13)))
                }
                .buttonStyle(.plain)
            }
            .padding(18).frame(width: 320)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.075)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 1))
        }
    }

    private func terminationMessage(_ result: ProcessTermination.Result, pid: Int32) -> String {
        switch result {
        case .requested: return localized("Termination requested for PID %d", pid)
        case .noLongerRunning: return localized("PID %d has already exited", pid)
        case .identityChanged: return localized("PID %d changed. Refresh and try again.", pid)
        case .notAllowed: return localized("This process cannot be terminated here")
        case .failed(let error): return localized("Cannot terminate PID %d: %@", pid, String(cString: strerror(error)))
        }
    }

    private func columns(name: String, memory: String, threads: String, ports: String, pid: String, user: String,
                         expanded: Bool? = nil, count: Int? = nil, indented: Bool = false) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                if indented { Color.clear.frame(width: 10) }
                if let expanded {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 7, weight: .semibold)).foregroundStyle(Theme.secondary)
                        .frame(width: 8)
                } else {
                    Color.clear.frame(width: 8)
                }
                Text(name).lineLimit(1).truncationMode(.tail)
                if let count {
                    Text("×\(count)").foregroundStyle(Theme.secondary).fixedSize()
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(memory).frame(width: 63, alignment: .trailing)
            Text(threads).frame(width: 39, alignment: .trailing)
            Text(ports).frame(width: 32, alignment: .trailing)
            Text(pid).frame(width: 44, alignment: .trailing)
            Text(user).lineLimit(1).truncationMode(.tail).frame(width: 68, alignment: .trailing)
        }
        .monospacedDigit()
        .padding(.horizontal, 5)
    }

    private func footer(_ snapshot: MonitorSnapshot) -> some View {
        HStack(spacing: 5) {
            if let terminationFeedback {
                Text(terminationFeedback).lineLimit(1).help(terminationFeedback)
            } else if let selectedGroup, let group = groups.first(where: { $0.name == selectedGroup }) {
                Text("\(group.name) · ×\(group.members.count)").foregroundStyle(.white).lineLimit(1)
            } else if let selected, let process = snapshot.processes.first(where: { $0.id == selected }) {
                Text(process.name).foregroundStyle(.white).lineLimit(1)
                Text("· \(process.user)").lineLimit(1)
            } else {
                Text(localized("%d processes · %d unavailable", snapshot.processes.count, snapshot.unavailable))
            }
            Spacer(minLength: 0)
            Text(snapshot.date, style: .time).monospacedDigit()
        }
        .font(.system(size: 8)).foregroundStyle(Theme.secondary)
        .frame(height: 13)
    }

    private func pressureTitle(_ pressure: MonitorSnapshot.Pressure?) -> String {
        switch pressure {
        case .normal: return localized("Memory pressure: normal")
        case .warning: return localized("Memory pressure: elevated")
        case .critical: return localized("Memory pressure: critical")
        case nil: return localized("Physical memory")
        }
    }

    private static func number(_ value: Double) -> String {
        String(format: "%.1f", locale: Locale(identifier: appLanguage), value)
    }
    private static func gib(_ bytes: UInt64) -> String { number(Double(bytes) / 1_073_741_824) }
    private static func bytes(_ value: UInt64) -> String {
        value >= 1_073_741_824 ? "\(gib(value)) \(localized("GiB"))"
            : "\(Int(value / 1_048_576)) \(localized("MiB"))"
    }
}
