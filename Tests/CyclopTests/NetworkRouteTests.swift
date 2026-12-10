import Foundation
import Testing
@testable import Cyclop

@MainActor
struct NetworkRouteTests {
    @Test func hidesClashAndProxyWhenTunIsOff() {
        #expect(snapshot(tun: false, vpns: ["Happ", "ICS"]).activeRoute == [.mac, .happ, .site])
    }

    @Test func showsOnlyMacAndSiteWithoutTunOrHapp() {
        #expect(snapshot(tun: false, vpns: ["ICS"]).activeRoute == [.mac, .site])
    }

    @Test func showsTheConfiguredChainWithTunOn() {
        #expect(snapshot(tun: true, vpns: ["Happ", "ICS"]).activeRoute == [.mac, .clash, .happ, .proxy, .site])
        #expect(snapshot(tun: true, vpns: []).activeRoute == [.mac, .clash, .proxy, .site])
        #expect(snapshot(tun: true, vpns: ["Happ"], proxyUsesHapp: false).activeRoute == [.mac, .clash, .proxy, .site])
    }

    @Test func omitsHappWhenTheOrdinaryRequestUsesADifferentExit() {
        #expect(snapshot(tun: false, vpns: ["Happ"], exit: "192.0.2.1").activeRoute == [.mac, .site])
    }

    private func snapshot(tun: Bool, vpns: [String], proxyUsesHapp: Bool = true, exit: String = "192.0.2.2") -> NetworkStatusStore.Snapshot {
        .init(tun: tun, exit: .init(ip: exit, region: nil), vpnNames: vpns, proxyUsesHapp: proxyUsesHapp,
              stages: [.happ: .init(health: .up, address: "192.0.2.2")], time: Date())
    }
}
