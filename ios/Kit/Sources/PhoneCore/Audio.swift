import Foundation

/// Where the sound of a call goes. The key is valid for one line.
public struct AudioRoute: Equatable, Sendable {
    public let ip: String
    public let port: UInt16
    public let key: Data

    public init(ip: String, port: UInt16, key: Data) { (self.ip, self.port, self.key) = (ip, port, key) }
}

public enum AudioState: Equatable, Sendable {
    /// No sound goes through this iPhone.
    case off
    case starting, good
    /// The Mac cannot be heard for a moment. The app keeps trying.
    case stuttering
}

/// The microphone and the speaker of the iPhone. The tests use a stand-in.
@MainActor public protocol CallAudio: AnyObject {
    var state: AudioState { get }
    var muted: Bool { get set }
    var speaker: Bool { get set }
    /// The Mac hung up, or could not be heard for too long.
    var ended: (@MainActor () -> Void)? { get set }

    /// The tone you hear until somebody picks up. `begin` and `stop` end it.
    func ring()
    /// Turns the sound on, or leaves it as it is when it already runs along this route. Returns why it failed. `called` is when you tapped.
    func begin(_ route: AudioRoute, called: Date) async -> String?
    func stop()
}

/// The tone of a phone that rings: 425 Hz, one second on and two seconds off.
public enum RingingTone {
    static let rate = 8000

    /// Once on and off, as a wav. Play it in a loop.
    public static let wav: Data = {
        let samples = (0 ..< 3 * rate).map { i -> Int16 in
            guard i < rate else { return 0 }
            let edge = min(1, Double(i) / 80, Double(rate - i) / 80)        // without this, the begin and the end click
            return Int16(9000 * edge * sin(2 * .pi * 425 * Double(i) / Double(rate)))
        }
        var out = Data()
        func text(_ t: String) { out.append(contentsOf: t.utf8) }
        func number<T: FixedWidthInteger>(_ n: T) { withUnsafeBytes(of: n.littleEndian) { out.append(contentsOf: $0) } }
        let size = UInt32(samples.count * 2)
        text("RIFF"); number(36 + size); text("WAVEfmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(1))
        number(UInt32(rate)); number(UInt32(rate * 2)); number(UInt16(2)); number(UInt16(16)); text("data"); number(size)
        samples.forEach { number($0) }
        return out
    }()
}
