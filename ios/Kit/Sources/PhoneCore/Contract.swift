import CryptoKit
import Foundation

/// What the Mac and the app agree on: `ringpane/1`. The other side is in `mac/ringpane`.
public enum Contract {
    public static let name = "ringpane/1"

    /// The signature under a request or an answer, or `nil` when the key is not right.
    public static func sign(_ key: String, _ parts: [String]) -> String? {
        guard let secret = Data(hex: key), secret.count == 32 else { return nil }
        let text = ([name] + parts).joined(separator: "\n")
        return HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: secret)).hex
    }

    /// The key of this device, from the code the Mac shows. The Mac does the same sum, so the code and the key never cross the network.
    public static func key(from code: String) -> String {
        let bare = code.uppercased().unicodeScalars.filter { ("A" ... "Z").contains($0) || ("0" ... "9").contains($0) }.map(String.init).joined()
        return HMAC<SHA256>.authenticationCode(for: Data((name + "\npair").utf8), using: SymmetricKey(data: Data(bare.utf8))).hex
    }

    public static func digest(_ body: Data) -> String { SHA256.hash(data: body).hex }

    /// Compares without showing where the difference is.
    static func same(_ a: String, _ b: String) -> Bool {
        let (x, y) = (Array(a.utf8), Array(b.utf8))
        return x.count == y.count && zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

extension Sequence where Element == UInt8 {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

extension Data {
    init?(hex: String) {
        let characters = Array(hex.utf8)
        guard characters.count.isMultiple(of: 2) else { return nil }
        var out = Data(capacity: characters.count / 2)
        for i in stride(from: 0, to: characters.count, by: 2) {
            guard let byte = UInt8(String(decoding: characters[i ... i + 1], as: UTF8.self), radix: 16), characters[i] != UInt8(ascii: "+") else { return nil }
            out.append(byte)
        }
        self = out
    }
}

/// What an agent is doing. A word this app does not know becomes `unknown`: a newer Mac does not break an older app.
public enum AgentState: String, Codable, Sendable {
    case waiting, busy, idle, asleep, unknown

    public init(from decoder: Decoder) throws {
        self = AgentState(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public struct Agent: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let state: AgentState
    public let since: Date?

    public init(id: String, name: String, state: AgentState, since: Date? = nil) { (self.id, self.name, self.state, self.since) = (id, name, state, since) }

    /// Somebody is on the line, but the Mac does not say who.
    public static let somebody = Agent(id: "", name: String(localized: "Your agent", bundle: .module), state: .unknown)
}

public struct PhoneBook: Codable, Equatable, Sendable {
    public let agents: [Agent]
    /// Who is on the line.
    public let call: String?
    /// Who is being called and has not picked up yet, also when an agent does the transfer.
    public let ringing: String?
    public let onLine: Bool
    public let measured: Date

    enum CodingKeys: String, CodingKey { case agents, call, ringing, onLine = "on_line", measured }

    public init(agents: [Agent], call: String? = nil, ringing: String? = nil, onLine: Bool? = nil, measured: Date) {
        (self.agents, self.call, self.ringing, self.onLine, self.measured) = (agents, call, ringing, onLine ?? (call != nil), measured)
    }

    /// Whoever waits for you comes first, the longest wait on top. The rest stays in the order of the Mac.
    public var waiting: [Agent] {
        agents.filter { $0.state == .waiting }.sorted { ($0.since ?? .distantFuture) < ($1.since ?? .distantFuture) }
    }

    public var others: [Agent] { agents.filter { $0.state != .waiting } }
}

/// What stays after pairing. The key belongs in the keychain of the iPhone and nowhere else.
public struct Pairing: Codable, Equatable, Sendable {
    public let address: URL
    public let device: String
    public let key: String

    public init(address: URL, device: String, key: String) { (self.address, self.device, self.key) = (address, device, key) }

    /// The address the way you typed it, with the port.
    public var shown: String { [address.host() ?? "", address.port.map(String.init)].compactMap { $0 }.joined(separator: ":") }

    /// Turns what somebody types into an address. Only https, because no key crosses an open line. Plain http only works to this device itself.
    public static func address(from text: String) -> URL? {
        let bare = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !bare.isEmpty, let parts = URLComponents(string: bare.contains("://") ? bare : "https://" + bare), let host = parts.host, !host.isEmpty,
              parts.scheme == "https" || (parts.scheme == "http" && ["127.0.0.1", "localhost"].contains(host)),
              parts.path.isEmpty, parts.query == nil, parts.fragment == nil, parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }
}
