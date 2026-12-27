import Foundation

/// Why something failed, in words for on the screen.
public enum Problem: Error, Equatable, Sendable {
    case unreachable
    case notPaired
    case notTrusted
    case unreadable
    /// The Mac said itself what went wrong.
    case mac(String, status: Int = 200)

    public var text: String {
        switch self {
        case .unreachable: String(localized: "Your Mac cannot be reached. Is Tailscale on, on your iPhone, and is the Mac on?", bundle: .module)
        case .notPaired: String(localized: "This iPhone is no longer paired. Unpair it in Settings, then pair it again.", bundle: .module)
        case .notTrusted: String(localized: "The answer did not verifiably come from your Mac. Nothing was done with it.", bundle: .module)
        case .unreadable: String(localized: "Your Mac gave an answer this app does not know. Update the app or the Mac.", bundle: .module)
        case .mac(let reason, _): reason.prefix(1).uppercased() + reason.dropFirst() + (reason.hasSuffix(".") ? "" : ".")
        }
    }

    /// The Mac answered itself.
    var saidByMac: Bool { if case .mac = self { true } else { false } }

    /// The Mac turned the request down before it did anything. In any other case it may have done it.
    var nothingDone: Bool {
        switch self {
        case .notPaired: true
        case .mac(_, let status): (400 ..< 500).contains(status) || status == 503
        case .unreachable, .notTrusted, .unreadable: false
        }
    }
}

public enum CallResult: Equatable, Sendable {
    case ok(AudioRoute)
    case refused(String)
}

/// Talks to the Mac. Signs every request, and only believes an answer that is signed too.
public struct Connection: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    let pairing: Pairing
    let transport: Transport
    let clock: @Sendable () -> Date

    public init(_ pairing: Pairing, transport: @escaping Transport = Connection.network, clock: @escaping @Sendable () -> Date = { Date() }) {
        (self.pairing, self.transport, self.clock) = (pairing, transport, clock)
    }

    /// Stores nothing on disk and follows no redirect to another address.
    public static let network: Transport = {
        let settings = URLSessionConfiguration.ephemeral
        settings.urlCache = nil
        settings.waitsForConnectivity = false
        let session = URLSession(configuration: settings, delegate: NoRedirect(), delegateQueue: nil)
        return { try await session.data(for: $0) }
    }()

    public func phoneBook() async throws -> PhoneBook { try await ask("GET", "/agents", nil, 12) }

    /// Waking up a sleeping agent can take a minute.
    public func call(_ agent: String) async throws -> CallResult {
        let a: Answer = try await ask("POST", "/call", ["agent": agent], 190)
        switch a.result {
        case "ok": return .ok(try a.route())
        case "refused": return .refused(a.reason ?? String(localized: "the Mac did not say why", bundle: .module))
        default: throw Problem.unreadable
        }
    }

    /// The route of the call that is already running, for when the app restarted.
    public func route() async throws -> AudioRoute {
        let a: Answer = try await ask("POST", "/line", [String: String](), 10)
        return try a.route()
    }

    /// `nil` when everything is closed, otherwise what the Mac says about it.
    public func hangUp() async throws -> String? {
        let a: Answer = try await ask("POST", "/hangup", [String: String](), 90)
        return a.result == "ok" ? nil : a.reason ?? String(localized: "it is not certain that everything hung up", bundle: .module)
    }

    /// Makes this iPhone the device of the Mac. If the answer does not know the code, it does not come from the Mac and nothing happens.
    public static func pair(_ address: URL, code: String, name: String, transport: @escaping Transport = Connection.network, clock: @escaping @Sendable () -> Date = { Date() }) async throws -> Pairing {
        let key = Contract.key(from: code)
        do {
            let n: DeviceNumber = try await Connection(Pairing(address: address, device: "pair", key: key), transport: transport, clock: clock).ask("POST", "/pair", ["name": name], 15)
            return Pairing(address: address, device: n.device, key: key)
        } catch Problem.notPaired {
            throw Problem.mac(String(localized: "that code is wrong or has expired. Ask for a new one on the Mac", bundle: .module))
        }
    }

    // MARK: - One request

    private struct DeviceNumber: Decodable { let device: String }
    private struct Answer: Decodable {
        struct Line: Decodable { let ip: String; let port: UInt16; let key: Data }
        let result: String
        let reason: String?
        let line: Line?

        func route() throws -> AudioRoute {
            guard let line, line.key.count == 32 else { throw Problem.unreadable }
            return AudioRoute(ip: line.ip, port: line.port, key: line.key)
        }
    }
    private struct Head: Decodable { let contract: String }
    private struct Failure: Decodable { let error: String }

    private func ask<A: Decodable>(_ method: String, _ path: String, _ fields: (any Encodable & Sendable)?, _ seconds: TimeInterval) async throws -> A {
        let body = try fields.map { try JSONEncoder().encode($0) } ?? Data()
        let time = String(Int(clock().timeIntervalSince1970))
        let nonce = (0 ..< 16).map { _ in UInt8.random(in: .min ... .max) }.hex
        guard let signature = Contract.sign(pairing.key, [method, path, time, nonce, Contract.digest(body)]) else { throw Problem.notPaired }
        var r = URLRequest(url: pairing.address.appending(path: path), timeoutInterval: seconds)
        r.httpMethod = method
        r.httpBody = fields == nil ? nil : body
        for (field, value) in ["X-Device": pairing.device, "X-Time": time, "X-Nonce": nonce, "X-Signature": signature, "Content-Type": "application/json"] {
            r.setValue(value, forHTTPHeaderField: field)
        }
        let (data, status, returned) = try await Self.send(r, transport)
        guard let expected = Contract.sign(pairing.key, ["answer", nonce, String(status), Contract.digest(data)]), Contract.same(returned, expected) else {
            // The Mac does not sign for somebody it does not know. Any other answer without a signature is not from the Mac.
            throw status == 401 ? Problem.notPaired : status >= 502 ? Problem.unreachable : Problem.notTrusted
        }
        guard status == 200 else { throw (try? JSONDecoder().decode(Failure.self, from: data)).map { Problem.mac($0.error, status: status) } ?? .unreadable }
        let reader = JSONDecoder()
        reader.dateDecodingStrategy = .secondsSince1970
        guard (try? reader.decode(Head.self, from: data))?.contract == Contract.name, let a = try? reader.decode(A.self, from: data) else { throw Problem.unreadable }
        return a
    }

    private static func send(_ r: URLRequest, _ transport: Transport) async throws -> (Data, Int, String) {
        do {
            let (data, answer) = try await transport(r)
            guard let http = answer as? HTTPURLResponse else { throw Problem.unreadable }
            return (data, http.statusCode, http.value(forHTTPHeaderField: "X-Signature") ?? "")
        } catch let problem as Problem {
            throw problem
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw Problem.unreachable
        }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest) async -> URLRequest? { nil }
}
