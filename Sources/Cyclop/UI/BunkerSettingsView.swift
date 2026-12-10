import SwiftUI

struct BunkerSettingsView: View {
    @ObservedObject var network: NetworkStatusStore
    @Binding var expanded: Bool
    @State private var draft = Draft()
    @State private var original: Data?
    @State private var workVPN: BunkerProfile.WorkVPN?
    @State private var fileUnreadable = false
    @State private var message: String?
    @State private var saved = false

    private var locked: Bool {
        network.changing || network.bunkerEnabled || BunkerFirewall.needsDisarm
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 9) {
                if network.bunkerEnabled || BunkerFirewall.needsDisarm {
                    Text(localized("Turn off Bunker in Network to edit its settings"))
                        .foregroundStyle(Theme.secondary)
                }
                fields.disabled(locked || fileUnreadable)
                HStack {
                    Button(localized("Show bunker.json")) {
                        NSWorkspace.shared.activateFileViewerSelecting([BunkerProfile.file])
                    }
                    .disabled(original == nil && !fileUnreadable)
                    Spacer()
                    Button(localized("Save"), action: save)
                        .disabled(locked || fileUnreadable)
                }
                if let message {
                    Text(localized(message))
                        .foregroundStyle(saved ? Theme.secondary : Color.orange)
                }
            }
            .padding(.top, 6)
            .font(.system(size: 11))
        } label: {
            Label(localized("Connection settings"), systemImage: "shield")
                .font(.system(size: 11.5, weight: .medium))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .onChange(of: expanded) { _, open in
            if open { reload() }
        }
        .onAppear { if expanded { reload() } }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 6) {
                field("Proxy IPv4", text: $draft.proxyIP)
                field("Port", text: $draft.proxyPort).frame(width: 56)
            }
            field("Expected public IPv4", text: $draft.expectedIP)

            HStack {
                Text(localized("Happ servers")).fontWeight(.medium)
                Spacer()
                Button {
                    draft.endpoints.append(Draft.Endpoint())
                } label: {
                    Label(localized("Add server"), systemImage: "plus")
                }
                .disabled(draft.endpoints.count >= 8)
            }
            ForEach($draft.endpoints) { $endpoint in
                HStack(alignment: .bottom, spacing: 6) {
                    Picker(localized("Protocol"), selection: $endpoint.transport) {
                        Text("TCP").tag(BunkerProfile.Endpoint.Transport.tcp)
                        Text("UDP").tag(BunkerProfile.Endpoint.Transport.udp)
                    }
                    .labelsHidden()
                    .accessibilityLabel(localized("Protocol"))
                    .frame(width: 58)
                    field("Server IPv4", text: $endpoint.address)
                    field("Port", text: $endpoint.port).frame(width: 52)
                    Button {
                        draft.endpoints.removeAll { $0.id == endpoint.id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(localized("Remove server"))
                    .disabled(draft.endpoints.count == 1)
                    .padding(.bottom, 4)
                }
            }

            DisclosureGroup(localized("Advanced")) {
                VStack(spacing: 6) {
                    field("Proxy name in Clash", text: $draft.proxyName)
                    HStack(alignment: .top, spacing: 6) {
                        field("Clash port", text: $draft.clashPort)
                        field("Happ SOCKS5 port", text: $draft.happPort)
                    }
                    field("Other Happ ports", text: $draft.extraPorts)
                }
                .padding(.top, 5)
            }
        }
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(localized(title)).foregroundStyle(Theme.secondary)
            TextField(localized(title), text: text)
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
        }
    }

    private func reload() {
        original = nil
        workVPN = nil
        draft = Draft()
        fileUnreadable = false
        message = nil
        saved = false
        do {
            original = try BunkerProfile.readData()
            if let original {
                let profile = try BunkerProfile.decode(original)
                draft = Draft(profile)
                workVPN = profile.workVPN
            }
        } catch {
            fileUnreadable = true
            message = "Could not read bunker.json"
        }
    }

    private func save() {
        guard !locked, !fileUnreadable else { return }
        saved = false
        do {
            let profile = draft.profile(workVPN: workVPN)
            original = try profile.save(replacing: original)
            draft = Draft(profile)
            message = "Bunker settings saved"
            saved = true
        } catch BunkerProfile.FileError.invalid {
            message = "Check the IPv4 addresses, ports and proxy name"
        } catch BunkerProfile.FileError.changed {
            message = "bunker.json changed. Close and reopen connection settings"
        } catch {
            message = "Could not save bunker.json"
        }
    }
}

private extension BunkerSettingsView {
    struct Draft {
        struct Endpoint: Identifiable {
            let id = UUID()
            var transport: BunkerProfile.Endpoint.Transport = .tcp
            var address = ""
            var port = "443"

            var value: BunkerProfile.Endpoint {
                .init(transport: transport, address: address.trimmed, port: Int(port.trimmed) ?? 0)
            }
        }

        var proxyName = "Bunker-Exit"
        var proxyIP = ""
        var proxyPort = "3128"
        var expectedIP = ""
        var clashPort = "7897"
        var happPort = "10808"
        var extraPorts = "10801, 10809"
        var endpoints = [Endpoint()]

        init() {}

        init(_ profile: BunkerProfile) {
            proxyName = profile.proxyName
            proxyIP = profile.proxyIPv4
            proxyPort = String(profile.proxyPort)
            expectedIP = profile.expectedPublicIPv4
            clashPort = String(profile.clashPort)
            happPort = String(profile.happSocksPort)
            extraPorts = profile.happLocalPorts.map(String.init).joined(separator: ", ")
            endpoints = profile.happEndpoints.map { Endpoint(transport: $0.transport, address: $0.address, port: String($0.port)) }
        }

        func profile(workVPN: BunkerProfile.WorkVPN?) -> BunkerProfile {
            BunkerProfile(
                proxyName: proxyName.trimmed,
                proxyIPv4: proxyIP.trimmed,
                proxyPort: Int(proxyPort.trimmed) ?? 0,
                expectedPublicIPv4: expectedIP.trimmed.isEmpty ? proxyIP.trimmed : expectedIP.trimmed,
                clashPort: Int(clashPort.trimmed) ?? 0,
                happSocksPort: Int(happPort.trimmed) ?? 0,
                happLocalPorts: extraPorts.split(separator: ",").map { Int(String($0).trimmed) ?? 0 },
                happEndpoints: endpoints.map(\.value),
                workVPN: workVPN
            )
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
