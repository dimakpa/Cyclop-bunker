import Combine
import Darwin
import Foundation

@MainActor
final class NetworkStatusStore: ObservableObject {
    enum Stage: String, CaseIterable, Identifiable, Sendable {
        case mac, clash, happ, proxy, site

        var id: Self { self }
    }

    enum Health: Sendable { case up, intermittent, off, unknown }

    struct Exit: Decodable, Equatable, Sendable {
        let ip: String
        let region: String?
    }

    struct Reading: Sendable {
        let health: Health
        let address: String?
        var region: String? = nil
    }

    struct Snapshot: Sendable {
        let tun: Bool?
        let exit: Exit?
        let vpnNames: [String]
        let proxyUsesHapp: Bool
        let stages: [Stage: Reading]
        let time: Date

        var activeRoute: [Stage] {
            let tunneled = tun == true
            let happConnected = vpnNames.contains { $0.caseInsensitiveCompare("Happ") == .orderedSame }
            let happIP = stages[.happ]?.address
            let usesHapp = happConnected && (tunneled ? proxyUsesHapp :
                exit == nil || happIP == nil || exit?.ip == happIP)
            var route: [Stage] = [.mac]
            if tunneled { route.append(.clash) }
            if usesHapp { route.append(.happ) }
            if tunneled { route.append(.proxy) }
            route.append(.site)
            return route
        }
    }

    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var history: [Stage: [Reading]] = [:]
    @Published private(set) var changing = false
    @Published private(set) var changeError: String?
    @Published private(set) var bunkerEnabled = BunkerFirewall.needsDisarm
    @Published private(set) var bunkerArmed = BunkerFirewall.isArmed

    private var polling: Task<Void, Never>?
    private var sampling: Task<Void, Never>?
    private var networkPaneVisible = false

    init() {
        updatePolling()
    }

    func start() {
        networkPaneVisible = true
        updatePolling()
    }

    func stop() {
        networkPaneVisible = false
        updatePolling()
    }

    private func updatePolling() {
        guard networkPaneVisible || bunkerArmed else {
            polling?.cancel()
            polling = nil
            sampling?.cancel()
            sampling = nil
            return
        }
        guard polling == nil else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func refresh() {
        guard sampling == nil, !changing else { return }
        sampling = Task { [weak self] in
            let result = await NetworkStatusProbe.sample()
            guard !Task.isCancelled, let self else { return }
            sampling = nil
            if let expectedIP = BunkerFirewall.armedIP, result.tun == true,
               let ip = result.exit?.ip, ip != expectedIP {
                changing = true
                let closed = await Task.detached { NetworkStatusProbe.stopTunForBunker() }.value
                changeError = closed ? "Public IP changed. Clash TUN was stopped" : "Public IP changed. Could not stop Clash TUN"
                accept(closed ? await NetworkStatusProbe.sample() : result)
                changing = false
                return
            }
            accept(result)
        }
    }

    func setProxyEnabled(_ enabled: Bool) {
        guard !changing, !BunkerFirewall.needsDisarm, let current = snapshot?.tun, current != enabled else { return }
        changing = true
        changeError = nil
        sampling?.cancel()
        sampling = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) { NetworkStatusProbe.changeTun(enabled) }.value
            changeError = result
            accept(await NetworkStatusProbe.sample())
            changing = false
        }
    }

    func setBunkerEnabled(_ enabled: Bool) {
        guard !changing, enabled != BunkerFirewall.needsDisarm else { return }
        changing = true
        changeError = nil
        sampling?.cancel()
        sampling = nil
        Task {
            changeError = await Task.detached(priority: .userInitiated) {
                guard enabled else { return BunkerFirewall.change(nil) }
                guard let profile = BunkerProfile.load() else { return "Set up bunker.json first" }
                return NetworkStatusProbe.enableBunker(profile)
            }.value
            bunkerEnabled = BunkerFirewall.needsDisarm
            bunkerArmed = BunkerFirewall.isArmed
            snapshot = nil
            changing = false
            updatePolling()
            refresh()
        }
    }

    private func accept(_ result: Snapshot) {
        snapshot = result
        bunkerEnabled = BunkerFirewall.needsDisarm
        bunkerArmed = BunkerFirewall.isArmed
        for (stage, reading) in result.stages {
            history[stage, default: []].append(reading)
            if history[stage, default: []].count > 12 {
                history[stage]?.removeFirst()
            }
        }
    }
}

private enum NetworkStatusProbe {
    typealias Store = NetworkStatusStore
    typealias Exit = Store.Exit

    private struct ClashState: Decodable, Sendable {
        struct Tun: Decodable, Sendable {
            let enable: Bool
            let device: String?
        }

        let tun: Tun
        let mixedPort: Int
        let mode: String

        enum CodingKeys: String, CodingKey {
            case tun, mode
            case mixedPort = "mixed-port"
        }
    }

    private struct HappConfig: Decodable, Sendable {
        let port: Int
        let proxyUsesHapp: Bool
        let bunkerProfile: Bool
    }

    private struct ClashRules: Decodable {
        struct Rule: Decodable {
            let type: String
            let payload: String?
            let proxy: String
        }

        let rules: [Rule]
    }

    private static let traceURL = "https://www.cloudflare.com/cdn-cgi/trace"
    private static let socket = "/var/run/clash-verge-service/users/\(getuid())/verge-mihomo.sock"

    static func sample() async -> Store.Snapshot {
        let state = await Task.detached { clashState() }.value
        let bunker = BunkerFirewall.isArmed
        async let direct = Task.detached { checkExit() }.value
        async let proxied = Task.detached { bunker ? nil : state.flatMap { proxyExit(port: $0.mixedPort) } }.value
        async let happ = Task.detached { () -> (HappConfig?, Exit?) in
            guard let config = happConfig() else { return (nil, nil) }
            if BunkerFirewall.needsDisarm { return (config, nil) }
            return (config, checkExit(proxy: "socks5h://127.0.0.1:\(config.port)"))
        }.value
        async let vpnState = Task.detached { connectedVPNs() }.value
        async let mac = Task.detached { localIPv4() }.value
        let (exit, proxyProbe, happResult, vpns, local) = await (direct, proxied, happ, vpnState, mac)
        let proxy = bunker ? exit.flatMap { $0.ip == BunkerFirewall.armedIP ? $0 : nil } : proxyProbe
        let (happSettings, happExit) = happResult
        let happConnected = vpns?.contains { $0.caseInsensitiveCompare("Happ") == .orderedSame }
        let proxyHealth: Store.Health = proxy != nil ? .up : state == nil || happConnected == false ? .unknown : .intermittent
        let stages: [Store.Stage: Store.Reading] = [
            .mac: .init(health: local == nil ? .unknown : .up, address: local),
            .clash: .init(health: state == nil ? .off : .up, address: state.flatMap { $0.mixedPort > 0 ? "127.0.0.1:\($0.mixedPort)" : nil }),
            .happ: .init(health: happConnected == false ? .off : happExit != nil || (happConnected == true && bunker) ? .up : happConnected == true ? .intermittent : .unknown, address: happExit?.ip, region: happExit?.region),
            .proxy: .init(health: proxyHealth, address: proxy?.ip, region: proxy?.region),
            .site: .init(health: exit == nil ? .unknown : .up, address: exit?.ip, region: exit?.region),
        ]
        return Store.Snapshot(tun: state?.tun.enable, exit: exit, vpnNames: vpns ?? [], proxyUsesHapp: happSettings?.proxyUsesHapp == true, stages: stages, time: Date())
    }

    static func enableBunker(_ profile: BunkerProfile) -> String? {
        guard let state = clashState() else { return "Clash is unavailable" }
        guard connectedVPNs()?.contains("Happ") == true else { return "Connect Happ first" }
        guard state.mode.lowercased() == "rule", state.mixedPort == profile.clashPort,
              happConfig(profile)?.bunkerProfile == true,
              let data = run("/usr/bin/curl", controllerArguments + ["http://localhost/rules"]),
              let rules = try? JSONDecoder().decode(ClashRules.self, from: data).rules,
              rules.count == 2,
              rules[0].type.lowercased() == "network", rules[0].payload?.lowercased() == "udp",
              rules[0].proxy == "REJECT", rules[1].type.lowercased() == "match", rules[1].proxy == profile.proxyName
        else { return "Bunker requires the configured route through Happ and the proxy" }

        let startedTun = !state.tun.enable
        if startedTun, !patchTun(true) { return "Clash did not turn TUN on" }
        var rollbackTun = startedTun
        defer { if rollbackTun, !BunkerFirewall.needsDisarm { _ = patchTun(false) } }

        guard let device = activeTunDevice() else { return "Could not identify Clash TUN for Bunker" }
        let error = BunkerFirewall.change(profile, clashInterface: device)
        rollbackTun = startedTun && error != nil
        return error
    }

    private static func activeTunDevice() -> String? {
        for attempt in 0..<3 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.15) }
            if let tun = clashState()?.tun, tun.enable, let device = tun.device, !device.isEmpty { return device }
        }
        return nil
    }

    static func stopTunForBunker() -> Bool {
        patchTun(false) && clashState()?.tun.enable == false
    }

    /// Ask the running core to change only TUN. Verify the ordinary request
    /// reaches the same exit as the explicit proxy before leaving TUN on.
    static func changeTun(_ enabled: Bool) -> String? {
        guard let before = clashState() else { return "Clash is unavailable" }
        guard before.tun.enable != enabled else { return nil }
        // The Verge app can also install system DNS settings when it enables
        // TUN. Let it undo those settings if that is how TUN was started.
        if !enabled, vergeOwnsTun() { return "TUN was enabled in Clash. Turn it off there" }
        let expected = enabled ? proxyExit(port: before.mixedPort) : nil
        if enabled, expected == nil { return "Proxy did not respond" }

        let changed = patchTun(enabled)
        if changed, clashState()?.tun.enable == enabled {
            if !enabled { return nil }
            for attempt in 0..<2 {
                if attempt > 0 { Thread.sleep(forTimeInterval: 0.6) }
                if checkExit()?.ip == expected?.ip { return nil }
            }
        }
        if enabled, !patchTun(false) || clashState()?.tun.enable != false {
            return "TUN could not be restored. Check Clash"
        }
        return enabled ? "Proxy route not verified. TUN is off" : "Clash did not turn TUN off"
    }

    private static func clashState() -> ClashState? {
        guard let data = run("/usr/bin/curl", controllerArguments + ["http://localhost/configs"]) else { return nil }
        return try? JSONDecoder().decode(ClashState.self, from: data)
    }

    private static var controllerArguments: [String] {
        ["-q", "-fsS", "--max-time", "3", "--noproxy", "*", "--unix-socket", socket]
    }

    private static func patchTun(_ enabled: Bool) -> Bool {
        run("/usr/bin/curl", controllerArguments + [
            "--request", "PATCH", "--header", "Content-Type: application/json",
            "--data", enabled ? #"{"tun":{"enable":true}}"# : #"{"tun":{"enable":false}}"#,
            "http://localhost/configs"
        ]) != nil
    }

    private static func proxyExit(port: Int) -> Exit? {
        guard (1...65535).contains(port) else { return nil }
        return checkExit(proxy: "http://127.0.0.1:\(port)")
    }

    private static var clashDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/io.github.clash-verge-rev.clash-verge-rev")
    }

    private static func vergeOwnsTun() -> Bool {
        let file = clashDirectory.appendingPathComponent("verge.yaml")
        guard let contents = try? String(contentsOf: file, encoding: .utf8) else { return false }
        return contents.split(separator: "\n").contains { $0 == "enable_tun_mode: true" }
    }

    private static func checkExit(proxy: String? = nil) -> Exit? {
        var arguments = ["-q", "-4fsS", "--max-time", "4", "--noproxy", proxy == nil ? "*" : ""]
        if let proxy { arguments += ["--proxy", proxy] }
        guard let data = run("/usr/bin/curl", arguments + [traceURL]) else { return nil }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        guard let ip = lines.first(where: { $0.hasPrefix("ip=") }).map({ String($0.dropFirst(3)) }) else { return nil }
        var address = in_addr()
        guard inet_pton(AF_INET, ip, &address) == 1 else { return nil }
        let region = lines.first(where: { $0.hasPrefix("loc=") }).map { String($0.dropFirst(4)) }
        return Exit(ip: ip, region: region)
    }

    private static func happConfig(_ profile: BunkerProfile? = nil) -> HappConfig? {
        let path = clashDirectory.appendingPathComponent("clash-verge.yaml").path
        // Read only the loopback port and the route's link to Happ.
        // The profile's credentials stay in Clash.
        let script = """
        path, proxy_name, proxy_ip, proxy_port, happ_port = ARGV
        config = YAML.safe_load(File.read(path), aliases: true)
        nodes = Array(config['proxies'])
        happ = nodes.find { |node| node['name'].to_s.match?(/\\Ahapp\\b/i) &&
          node['type'] == 'socks5' && %w[127.0.0.1 localhost].include?(node['server']) }
        if happ
          rules = Array(config['rules']).map { |rule| rule.to_s.split(',').map(&:strip) }
          rules = rules.reject { |kind, network| kind == 'NETWORK' && network.to_s.downcase == 'udp' }
          target = rules.first[1] if config['mode'] == 'rule' && rules.first&.first == 'MATCH'
          exit_node = nodes.find { |node| node['name'] == target }
          uses_happ = exit_node&.fetch('dialer-proxy', nil) == happ['name']
          bunker_profile = uses_happ && target == proxy_name && exit_node['type'] == 'http' &&
            exit_node['server'] == proxy_ip && exit_node['port'].to_s == proxy_port &&
            happ['server'] == '127.0.0.1' && happ['port'].to_s == happ_port &&
            config['allow-lan'] == false && config.dig('dns', 'nameserver') == ["https://1.1.1.1/dns-query##{proxy_name}"]
          puts JSON.generate(port: happ['port'], proxyUsesHapp: uses_happ, bunkerProfile: bunker_profile)
        end
        """
        let settings = profile.map { [$0.proxyName, $0.proxyIPv4, String($0.proxyPort), String($0.happSocksPort)] }
            ?? ["", "", "", ""]
        guard let data = run("/usr/bin/ruby", ["-ryaml", "-rjson", "-e", script, path] + settings),
              let config = try? JSONDecoder().decode(HappConfig.self, from: data),
              (1...65535).contains(config.port) else { return nil }
        return config
    }

    private static func connectedVPNs() -> [String]? {
        guard let data = run("/usr/sbin/scutil", ["--nc", "list"]) else { return nil }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            guard line.contains("(Connected)") else { return nil }
            return line.split(separator: "\"").dropFirst().first.map(String.init)
        }
    }

    private static func localIPv4() -> String? {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0 else { return nil }
        defer { freeifaddrs(interfaces) }
        var current = interfaces
        while let interface = current {
            let entry = interface.pointee
            current = entry.ifa_next
            guard String(cString: entry.ifa_name).hasPrefix("en"),
                  entry.ifa_flags & UInt32(IFF_RUNNING) != 0,
                  let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
        }
        return nil
    }

    private static func run(_ path: String, _ arguments: [String]) -> Data? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }
}
