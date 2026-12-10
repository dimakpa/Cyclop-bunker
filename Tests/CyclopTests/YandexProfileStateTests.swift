import Foundation
import Testing
@testable import Cyclop

struct YandexProfileStateTests {
    private func state(active: [String]?) throws -> YandexProfileState {
        var profile: [String: Any] = ["info_cache": ["Default": ["name": "Personal"], "Profile 1": ["name": "Work"]]]
        if let active { profile["last_active_profiles"] = active }
        return try YandexProfileState(data: JSONSerialization.data(withJSONObject: ["profile": profile]))
    }

    @Test func onlyTheRequestedActiveProfileIsReused() throws {
        let state = try state(active: ["Profile 1"])
        #expect(state.presence(of: "Profile 1", hasLiveWindows: true) == .open)
        #expect(state.presence(of: "Default", hasLiveWindows: true) == .closed)
        #expect(state.contains("Default"))
        #expect(!state.contains("Missing profile"))
    }

    @Test func multipleProfilesDoNotDependOnDisplayNames() throws {
        let state = try state(active: ["Default", "Profile 1"])
        #expect(state.presence(of: "Default", hasLiveWindows: true) == .open)
        #expect(state.presence(of: "Profile 1", hasLiveWindows: true) == .open)
    }

    @Test func savedProfilesWithoutLiveWindowsAreNotConsideredOpen() throws {
        let state = try state(active: ["Default", "Profile 1"])
        #expect(state.presence(of: "Profile 1", hasLiveWindows: false) == .closed)
    }

    @Test func missingOrInconsistentMetadataDoesNotGuessAnAccount() throws {
        #expect(try state(active: nil).presence(of: "Default", hasLiveWindows: true) == .unavailable)
        #expect(try state(active: []).presence(of: "Default", hasLiveWindows: true) == .unavailable)
        #expect(try state(active: ["Deleted profile"]).presence(of: "Default", hasLiveWindows: true) == .unavailable)
    }

    @Test func brokenMetadataCannotBeMistakenForAnEmptyProfileList() {
        #expect(throws: (any Error).self) {
            try YandexProfileState(data: Data("{unfinished".utf8))
        }
    }
}
