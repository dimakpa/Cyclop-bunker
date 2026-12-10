import Darwin
import Foundation

struct BunkerProfile: Codable, Sendable {
    struct Endpoint: Codable, Sendable {
        enum Transport: String, Codable, Sendable { case tcp, udp }

        let transport: Transport
        let address: String
        let port: Int
    }

    struct WorkVPN: Codable, Sendable {
        let service: String
        let peerIPv4: String
        let subnets: [String]
    }

    let proxyName: String
    let proxyIPv4: String
    let proxyPort: Int
    let expectedPublicIPv4: String
    let clashPort: Int
    let happSocksPort: Int
    let happLocalPorts: [Int]
    let happEndpoints: [Endpoint]
    let workVPN: WorkVPN?

    enum FileError: Error {
        case invalid
        case changed
    }

    static var file: URL { Support.file("bunker.json") }

    static func readData() throws -> Data? {
        do {
            return try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 8192, let profile = try? JSONDecoder().decode(Self.self, from: data),
              profile.isValid else { throw FileError.invalid }
        return profile
    }

    static func load() -> Self? {
        guard let data = try? readData() else { return nil }
        return try? decode(data)
    }

    func save(replacing original: Data?) throws -> Data {
        guard isValid else { throw FileError.invalid }
        guard try Self.readData() == original else { throw FileError.changed }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        try data.write(to: Self.file, options: .atomic)
        return data
    }

    // Only validated addresses, ports and names are interpolated in the PF
    // rules and authorization script.
    private var isValid: Bool {
        guard Self.validName(proxyName),
              Self.ipv4(proxyIPv4), Self.ipv4(expectedPublicIPv4),
              [proxyPort, clashPort, happSocksPort].allSatisfy(Self.port),
              clashPort != happSocksPort,
              happLocalPorts.count <= 8, happLocalPorts.allSatisfy(Self.port),
              (1...8).contains(happEndpoints.count),
              happEndpoints.allSatisfy({ Self.ipv4($0.address) && Self.port($0.port) })
        else { return false }
        guard let workVPN else { return true }
        return Self.validName(workVPN.service) && Self.ipv4(workVPN.peerIPv4)
            && (1...16).contains(workVPN.subnets.count) && workVPN.subnets.allSatisfy(Self.subnet)
    }

    private static func validName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,62}\z"#, options: .regularExpression) != nil
    }

    private static func ipv4(_ value: String) -> Bool {
        guard !value.utf8.contains(0) else { return false }
        var address = in_addr()
        return inet_pton(AF_INET, value, &address) == 1
    }

    private static func port(_ value: Int) -> Bool {
        (1...65535).contains(value)
    }

    private static func subnet(_ value: String) -> Bool {
        let fields = value.split(separator: "/", omittingEmptySubsequences: false)
        guard fields.count == 2, ipv4(String(fields[0])),
              let prefix = Int(fields[1]), (1...32).contains(prefix) else { return false }
        return String(prefix) == fields[1]
    }
}
