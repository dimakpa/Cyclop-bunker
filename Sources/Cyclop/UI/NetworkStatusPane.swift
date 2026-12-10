import SwiftUI

struct NetworkStatusPane: View {
    @ObservedObject var store: NetworkStatusStore
    @State private var selected: NetworkStatusStore.Stage = .happ
    @State private var hovered: NetworkStatusStore.Stage?

    private typealias Stage = NetworkStatusStore.Stage
    private typealias Health = NetworkStatusStore.Health

    private var activeRoute: [Stage] { store.snapshot?.activeRoute ?? [.mac, .site] }

    private var displayedStage: Stage {
        let stage = hovered ?? selected
        return activeRoute.contains(stage) ? stage : .site
    }

    private var publicIP: String {
        let ip = store.snapshot?.exit?.ip
        if store.bunkerEnabled {
            guard store.bunkerArmed else { return "—" }
            if store.snapshot == nil { return "—" }
            guard let ip else { return localized("No connection") }
            if let expectedIP = BunkerFirewall.armedIP, ip != expectedIP { return localized("Unexpected public IP") }
        }
        return ip ?? "—"
    }

    var body: some View {
        VStack(spacing: 11) {
            header
            route
            details(for: displayedStage)
            Spacer(minLength: 0)
        }
        .padding(.top, 5)
        .foregroundStyle(.white)
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(localized("Public IP"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Theme.secondary)
                    Text(publicIP)
                        .font(.system(size: 23, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .textSelection(.enabled)
                    Text(regionName(store.snapshot?.exit?.region) ?? localized("IP not verified"))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 6) {
                        if store.changing { ProgressView().controlSize(.mini) }
                        Text(localized("Proxy for Mac"))
                            .accessibilityHidden(true)
                        Toggle(isOn: Binding(get: { store.snapshot?.tun == true }, set: { enabled in
                            store.setProxyEnabled(enabled)
                        })) {
                            Text(localized("Proxy for Mac"))
                        }
                        .toggleStyle(NotchToggleStyle())
                        .accessibilityLabel(Text(localized("Proxy for Mac")))
                        .accessibilityValue(Text(localized(store.snapshot?.tun == true ? "TUN on" : "TUN off")))
                        .disabled(store.changing || store.bunkerEnabled || store.snapshot?.tun == nil)
                        .help(localized("Controls Clash TUN"))
                    }
                    Text(localized(store.snapshot?.tun == nil ? "Clash is unavailable" : store.snapshot?.tun == true ? "TUN on" : "TUN off"))
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.secondary)
                    HStack(spacing: 6) {
                        Text(localized("Bunker"))
                            .accessibilityHidden(true)
                        Toggle(isOn: Binding(get: { store.bunkerEnabled }, set: store.setBunkerEnabled)) {
                            Text(localized("Bunker"))
                        }
                        .toggleStyle(NotchToggleStyle())
                        .accessibilityLabel(Text(localized("Bunker")))
                        .disabled(store.changing)
                    }
                    .help(bunkerHelp)
                }
            }
            if let error = store.changeError {
                Text(localized(error))
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            }
        }
        .padding(10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
    }

    private var route: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(localized("Internet route"))
                    .fontWeight(.medium)
                Spacer(minLength: 4)
                if !visibleVPNNames.isEmpty {
                    Text("VPN · " + visibleVPNNames.joined(separator: ", "))
                        .lineLimit(1)
                        .foregroundStyle(Theme.secondary)
                }
            }
            HStack(spacing: 0) {
                ForEach(activeRoute) { stage in
                    if stage != .mac {
                        Rectangle()
                            .fill(Color.white.opacity(0.20))
                            .frame(height: 1)
                            .padding(.bottom, 16)
                    }
                    node(stage)
                }
            }
        }
        .padding(9)
        .background(Theme.surface.opacity(0.72), in: RoundedRectangle(cornerRadius: 10))
    }

    private var bunkerHelp: String {
        guard let ip = BunkerFirewall.armedIP ?? BunkerProfile.load()?.expectedPublicIPv4 else {
            return localized("Set up bunker.json first")
        }
        return localized("Expected public IP: %@", ip)
    }

    private var visibleVPNNames: [String] {
        let names = store.snapshot?.vpnNames ?? []
        guard let workVPN = BunkerProfile.load()?.workVPN else { return names }
        return names.filter { $0.caseInsensitiveCompare(workVPN.service) != .orderedSame }
    }

    private func node(_ stage: Stage) -> some View {
        let health = store.snapshot?.stages[stage]?.health ?? .unknown
        return Button {
            selected = stage
        } label: {
            VStack(spacing: 3) {
                Image(systemName: stage.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(stage.tint)
                    .frame(width: 37, height: 36)
                    .background(stage.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(stage.tint.opacity(displayedStage == stage ? 0.62 : 0.23)))
                    .overlay(alignment: .topTrailing) {
                        Circle().fill(color(health)).frame(width: 8, height: 8)
                            .overlay(Circle().strokeBorder(.black, lineWidth: 1))
                            .offset(x: 2, y: -2)
                    }
                Text(localized(stage.title))
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .frame(width: 51)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = stage }
            else if hovered == stage { hovered = nil }
        }
        .accessibilityValue(Text(status(health)))
    }

    private func details(for stage: Stage) -> some View {
        let readings = store.history[stage] ?? []
        let current = store.snapshot?.stages[stage]
        let health = current?.health ?? .unknown
        let latest = current?.address == nil ? readings.last { $0.address != nil } : current
        let successes = readings.filter { $0.health == .up }.count
        let cells = Array<NetworkStatusStore.Reading?>(repeating: nil, count: max(0, 12 - readings.count)) + readings.map(Optional.some)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(localized(stage.title)).fontWeight(.medium)
                    Label { Text(status(health)) } icon: { Image(systemName: "circle.fill").font(.system(size: 5)) }
                        .font(.system(size: 11))
                        .foregroundStyle(color(health))
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(latest?.address ?? "—").monospacedDigit().textSelection(.enabled)
                    Text(current?.address == nil && latest?.address != nil ? localized("Last known address") : regionName(latest?.region) ?? localized(stage.addressLabel))
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.secondary)
                }
            }
            Divider().overlay(Theme.surface)
            HStack {
                Text(localized("Last checks"))
                Spacer()
                Text("\(successes) / \(readings.count)").monospacedDigit()
            }
            .font(.system(size: 11))
            .foregroundStyle(Theme.secondary)
            HStack(spacing: 3) {
                ForEach(cells.indices, id: \.self) { index in
                    let reading = cells[index]
                    RoundedRectangle(cornerRadius: 2)
                        .fill(reading.map { color($0.health) } ?? Color.white.opacity(0.09))
                        .frame(height: 7)
                        .help(reading.map { status($0.health) } ?? localized("No check yet"))
                }
            }
            HStack {
                Text(localized("Earlier"))
                Spacer()
                if let time = store.snapshot?.time { Text(time, style: .time).monospacedDigit() }
            }
            .font(.system(size: 10))
            .foregroundStyle(Theme.tertiary)
        }
        .padding(10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
    }

    private func status(_ health: Health) -> String {
        switch health {
        case .up: localized("Responding")
        case .intermittent: localized("Interrupted")
        case .off: localized("Off")
        case .unknown: localized("Not verified")
        }
    }

    private func color(_ health: Health) -> Color {
        switch health {
        case .up: .green
        case .intermittent: .orange
        case .off: .red
        case .unknown: .gray
        }
    }

    private func regionName(_ code: String?) -> String? {
        code.flatMap { Locale.current.localizedString(forRegionCode: $0) }
    }
}

private extension NetworkStatusStore.Stage {
    var title: String {
        switch self {
        case .mac: "Mac"
        case .clash: "Clash"
        case .happ: "Happ"
        case .proxy: "Proxy"
        case .site: "Site"
        }
    }

    var symbol: String {
        switch self {
        case .mac: "laptopcomputer"
        case .clash: "arrow.triangle.branch"
        case .happ: "shield.lefthalf.filled"
        case .proxy: "point.3.connected.trianglepath.dotted"
        case .site: "globe"
        }
    }

    var tint: Color {
        switch self {
        case .clash: Color(red: 0.64, green: 0.78, blue: 0.99)
        case .happ: Color(red: 0.80, green: 0.71, blue: 1)
        case .proxy: Color(red: 0.94, green: 0.68, blue: 0.40)
        default: .white.opacity(0.80)
        }
    }

    var addressLabel: String {
        switch self {
        case .mac, .clash: "Local address"
        case .happ: "IP through Happ"
        case .proxy: "IP through proxy"
        case .site: "IP visible to the site"
        }
    }
}
