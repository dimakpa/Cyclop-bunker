import Darwin
import Foundation
import OSLog

/// PF policy for the configured Happ and HTTP proxy chain.
/// The rules stay in the kernel when Cyclop closes.
enum BunkerFirewall {
    private static let stateDirectory = "/private/var/run/com.cyclop.bunker"
    private static let logger = Logger(subsystem: "com.cyclop.app", category: "Bunker")
    private static var stateFile: String { stateDirectory + "/active" }

    static var needsDisarm: Bool {
        receipt != nil
    }

    static var isArmed: Bool {
        receipt.flatMap { UInt64($0[1]) } != nil
    }

    static var armedIP: String? {
        guard let receipt, UInt64(receipt[1]) != nil else { return nil }
        return receipt.count == 3 ? String(receipt[2]) : BunkerProfile.load()?.expectedPublicIPv4
    }

    private static let bootSession: String? = {
        var buffer = [CChar](repeating: 0, count: 64)
        var size = buffer.count
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0, size > 1 else { return nil }
        return String(decoding: buffer.prefix(size - 1).map(UInt8.init(bitPattern:)), as: UTF8.self)
    }()

    private static var receipt: [Substring]? {
        guard let state = try? String(contentsOfFile: stateFile, encoding: .utf8) else { return nil }
        let fields = state.split(whereSeparator: \.isWhitespace)
        guard (2...3).contains(fields.count), bootSession.map({ fields[0] == $0 }) ?? true else { return nil }
        return fields
    }

    static func change(_ profile: BunkerProfile?, clashInterface: String = "") -> String? {
        if profile != nil, clashInterface.range(of: #"^utun[0-9]+\z"#, options: .regularExpression) == nil {
            return "Could not identify Clash TUN for Bunker"
        }
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", authorization, "--", script(for: profile, clashInterface: clashInterface), profile == nil ? "off" : "on"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "Could not open macOS authorization" }
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            logger.error("Bunker authorization exited with status \(process.terminationStatus)")
            return "Bunker change failed or was cancelled"
        }
        switch String(decoding: result, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
        case "OK": return nil
        case "BUSY":
            logger.error("Bunker requires PF to be idle")
            return "Another firewall is using PF"
        case "TUN":
            logger.error("The configured Clash TUN does not own the IPv4 route")
            return "Could not identify Clash TUN for Bunker"
        case "ROUTES":
            logger.error("Bunker could not identify the VPN or physical interfaces")
            return "Could not identify routes for Bunker"
        case "RULES":
            logger.error("PF rejected the Bunker rules")
            return "macOS rejected Bunker firewall rules"
        default:
            logger.error("Bunker firewall did not finish")
            return "Could not apply Bunker rules"
        }
    }

    private static let authorization = """
    on run argv
        do shell script ("/usr/bin/env -i /bin/bash -c " & quoted form of (item 1 of argv) & " cyclop-bunker " & quoted form of (item 2 of argv)) with administrator privileges
    end run
    """

    // Pass the script as a quoted argument. No user-writable file is executed
    // with administrator privileges, and commands use the system PATH.
    private static func script(for profile: BunkerProfile?, clashInterface: String) -> String {
        let workSetup: String
        let workRules: String
        if let work = profile?.workVPN {
            workSetup = #"""
            work_status=$(scutil --nc status "\#(work.service)")
            work_if=ppp0
            if [ "$(printf '%s\n' "$work_status" | head -1)" = Connected ]; then
                work_if=$(printf '%s\n' "$work_status" | awk '/InterfaceName : ppp[0-9]+$/ {print $NF; exit}')
                [[ "$work_if" =~ ^ppp[0-9]+$ ]] || fail ROUTES
            fi
            """#
            workRules = #"""
            table <cyclop_work> const { \#(work.subnets.joined(separator: ", ")) }
            pass out quick on $work_if inet from any to <cyclop_work> no state
            pass in quick on $work_if inet from <cyclop_work> to any no state
            pass out quick on { $physical } inet proto udp from any to \#(work.peerIPv4) port { 500, 4500 } no state
            pass in quick on { $physical } inet proto udp from \#(work.peerIPv4) port { 500, 4500 } to any no state
            pass out quick on { $physical } inet proto esp from any to \#(work.peerIPv4) no state
            pass in quick on { $physical } inet proto esp from \#(work.peerIPv4) to any no state
            """#
        } else {
            workSetup = ""
            workRules = ""
        }
        let transportRules = profile?.happEndpoints.map { endpoint in
            let transport = endpoint.transport.rawValue
            return """
            pass out quick on { $physical } inet proto \(transport) from any to \(endpoint.address) port \(endpoint.port) no state
            pass in quick on { $physical } inet proto \(transport) from \(endpoint.address) port \(endpoint.port) to any no state
            """
        }.joined(separator: "\n") ?? ""
        let loopbackPorts = profile.map {
            Set($0.happLocalPorts + [$0.happSocksPort, $0.clashPort]).sorted().map(String.init).joined(separator: ", ")
        } ?? ""
        return #"""
        set -eu
        export PATH=/usr/bin:/bin:/usr/sbin:/sbin
        export LC_ALL=C
        umask 022
        # The stock com.apple wildcard evaluates children in name order.
        anchor=com.apple/000.Cyclop-bunker
        state="\#(stateDirectory)"
        active="$state/active"
        fail() { printf '%s\n' "$1"; exit 0; }

        mkdir -p "$state"
        mkdir "$state/lock" 2>/dev/null || fail ERROR
        trap 'rmdir "$state/lock"' EXIT
        boot=$(sysctl -n kern.bootsessionuuid)
        if [ -f "$active" ] && [ "$(awk '{print $1}' "$active")" != "$boot" ]; then
            rm -f "$active"
        fi

        if [ "$1" = off ]; then
            [ -f "$active" ] || fail OK
            # Replace only our filter rules. Releasing our reference leaves any
            # other PF owners alone.
            pfctl -a "$anchor" -f /dev/null 2>/dev/null || fail ERROR
            pfctl -a com.apple/cyclop.bunker -f /dev/null 2>/dev/null || fail ERROR
            token=$(awk '{print $2}' "$active")
            if [[ "$token" =~ ^[0-9]+$ ]]; then
                pfctl -X "$token" >/dev/null 2>&1 || true
            fi
            rm -f "$active"
            fail OK
        fi

        [ "$1" = on ] || fail ERROR
        [ ! -e "$active" ] || fail ERROR
        # Existing PF states can bypass a new rule. Refuse a non-empty or active
        # firewall instead of flushing global state or other programs' rules.
        idle_pf() {
            local info main anchors states
            info=$(pfctl -s info 2>/dev/null) || return 1
            main=$(pfctl -sr 2>/dev/null) || return 1
            anchors=$(pfctl -a com.apple -s Anchors 2>/dev/null) || return 1
            states=$(pfctl -ss 2>/dev/null) || return 1
            [[ "$info" = "Status: Disabled"* && -z "$states" ]] || return 1
            printf '%s\n' "$main" | awk '
                NR == 1 && $1 == "scrub-anchor" && $2 == "\"com.apple/*\"" { scrub=1 }
                NR == 2 && $1 == "anchor" && $2 == "\"com.apple/*\"" && (NF == 2 || (NF == 3 && $3 == "all")) { filter=1 }
                END { exit !(NR == 2 && scrub && filter) }
            ' || return 1
            # Keep the stock AirDrop and Application Firewall rules loaded.
            printf '%s\n' "$anchors" | awk -v ours="$anchor" '
                NF == 0 || $1 == ours || $1 == "com.apple/200.AirDrop" || $1 == "com.apple/250.ApplicationFirewall" { next }
                { exit 1 }
            '
        }
        idle_pf || fail BUSY

        interface_for() {
            route -n get "$1" 2>/dev/null | awk '$1 == "interface:" {print $2}'
        }
        happ_status=$(scutil --nc status Happ)
        [ "$(printf '%s\n' "$happ_status" | head -1)" = Connected ] || fail ROUTES
        happ_if=$(printf '%s\n' "$happ_status" | awk '/InterfaceName : utun[0-9]+$/ {print $NF; exit}')
        [[ "$happ_if" =~ ^utun[0-9]+$ ]] || fail ROUTES
        tun_if="\#(clashInterface)"
        # Match the interface reported by Mihomo to the actual IPv4 route.
        [[ "$tun_if" != "$happ_if" && "$(interface_for 1.1.1.1)" == "$tun_if" ]] || fail TUN
        ifconfig "$tun_if" | awk '$1 == "inet" {found=1} END {exit !found}' || fail TUN

        \#(workSetup)
        physical=$(ifconfig -l | tr ' ' '\n' | awk '/^en[0-9]+$/ {if (n++) printf ", "; printf "%s", $0}')
        [ -n "$physical" ] || fail ROUTES

        rules=$(cat <<PF
        pass out quick on lo0 inet proto tcp from any to 127.0.0.1 port \#(profile?.happSocksPort ?? 0) user root no state
        block drop out quick on lo0 proto { tcp, udp } from any to any port { \#(loopbackPorts) }
        pass quick on lo0 all no state
        pass quick on $tun_if inet all no state
        \#(workRules)
        \#(transportRules)
        pass out quick on { $physical } inet proto udp from any port 68 to 255.255.255.255 port 67 no state
        pass in quick on { $physical } inet proto udp from any port 67 to any port 68 no state
        block drop quick all
        PF
        )
        printf '%s\n' "$rules" | pfctl -n -a "$anchor" -f - 2>/dev/null || fail RULES
        idle_pf || fail BUSY
        printf '%s pending\n' "$boot" > "$active"
        if ! printf '%s\n' "$rules" | pfctl -a "$anchor" -f - 2>/dev/null; then
            rm -f "$active"
            fail RULES
        fi
        result=$(pfctl -E 2>&1) || fail ERROR
        token=$(printf '%s\n' "$result" | awk '$1 == "Token" && $2 == ":" {print $3}')
        [[ "$token" =~ ^[0-9]+$ ]] || fail ERROR
        printf '%s %s %s\n' "$boot" "$token" "\#(profile?.expectedPublicIPv4 ?? "")" > "$active.new"
        mv -f "$active.new" "$active"
        fail OK
        """#
    }
}
