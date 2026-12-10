import Foundation

/// Only profile directory metadata, never cookies, accounts or tab sessions.
/// `last_active_profiles` is maintained by the browser; its contents alone do
/// not prove the browser is running, so callers must also check live windows.
struct YandexProfileState {
    enum Presence { case open, closed, unavailable }

    private struct State: Decodable {
        struct Profiles: Decodable {
            struct Entry: Decodable {}
            let info_cache: [String: Entry]
            let last_active_profiles: [String]?
        }
        let profile: Profiles
    }

    private let directories: Set<String>
    private let activeDirectories: Set<String>?

    init(data: Data) throws {
        let state = try JSONDecoder().decode(State.self, from: data)
        directories = Set(state.profile.info_cache.keys)
        activeDirectories = state.profile.last_active_profiles.map(Set.init)
    }

    static func read() throws -> Self {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Yandex/YandexBrowser/Local State")
        return try Self(data: Data(contentsOf: file))
    }

    func contains(_ directory: String) -> Bool { directories.contains(directory) }

    func presence(of directory: String, hasLiveWindows: Bool) -> Presence {
        guard hasLiveWindows else { return .closed }
        guard let activeDirectories, !activeDirectories.isEmpty,
              activeDirectories.isSubset(of: directories) else { return .unavailable }
        return activeDirectories.contains(directory) ? .open : .closed
    }
}
