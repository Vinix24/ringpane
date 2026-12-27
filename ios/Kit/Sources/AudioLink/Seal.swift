import CryptoKit
import Foundation

/// Which side sent a packet, so nobody can send your own sound back to you.
public enum Side: UInt8, Sendable {
    case phone = 1, mac = 2

    var other: Side { self == .phone ? .mac : .phone }
}

/// What is inside a packet.
public enum Packet: Equatable, Sendable {
    /// Twenty milliseconds of sound, see `Sound`.
    case sound([Int16])
    /// No sound right now, but the other side is still there.
    case alive
    /// The Mac hung up.
    case end
}

/// Encrypts and checks every packet on its own. There is no handshake: after a stutter or a move from wifi to 5G the very next packet simply counts again.
///
/// A packet is the side (1 byte), the start (5) and a number (6), followed by the encrypted content. Those first twelve bytes are also the nonce of ChaCha20-Poly1305.
/// The key is valid for one line. The start is a new random number every time a side starts, and the number counts from 1. So a nonce does not return when the app restarts.
struct Seal {
    private static let mark = Data("RL1".utf8)      // the version. Not sent, but part of the check
    static let head = 12

    private let key: SymmetricKey
    private let side: Side
    private let start = Data((0 ..< 5).map { _ in UInt8.random(in: .min ... .max) })
    private var number: UInt64 = 0
    private var theirs: Data?               // the start of the other side
    private var past: Set<Data> = []        // and its earlier starts. What still comes from those is old, or repeated by a stranger
    private var highest: UInt64 = 0
    private var seen: UInt64 = 0            // the 64 numbers up to and including `highest`

    init?(key: Data, side: Side) {
        guard key.count == 32 else { return nil }
        (self.key, self.side) = (SymmetricKey(data: key), side)
    }

    mutating func close(_ packet: Packet) -> Data {
        number += 1
        let head = [side.rawValue] + start + withUnsafeBytes(of: number.bigEndian) { Data($0.suffix(6)) }
        let inside = switch packet {
        case .alive: Data([0])
        case .sound(let sound): Data([1]) + sound.withUnsafeBytes { Data($0) }
        case .end: Data([2])
        }
        // Can only fail with a nonce that is not twelve bytes.
        let box = try! ChaChaPoly.seal(inside, using: key, nonce: ChaChaPoly.Nonce(data: head), authenticating: Self.mark + head)
        return head + box.ciphertext + box.tag
    }

    /// The number, the content and whether the other side just started counting again. `nil` when it is not from the other side of this call, or came in before.
    mutating func open(_ data: Data) -> (number: UInt64, packet: Packet, restarted: Bool)? {
        let data = Data(data)       // starts counting at zero
        guard data.count > Self.head + 16, data[0] == side.other.rawValue else { return nil }
        let head = data.prefix(Self.head), their = Data(data[1 ..< 6]), restarted = their != theirs, n = head.suffix(6).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard restarted ? !past.contains(their) : isNew(n), let nonce = try? ChaChaPoly.Nonce(data: head),
              let box = try? ChaChaPoly.SealedBox(nonce: nonce, ciphertext: data[Self.head ..< data.count - 16], tag: data.suffix(16)),
              let inside = try? ChaChaPoly.open(box, using: key, authenticating: Self.mark + head), let packet = Self.read(inside) else { return nil }
        if restarted {
            if let theirs { past.insert(theirs) }
            (theirs, highest, seen) = (their, 0, 0)
        }
        remember(n)
        return (n, packet, restarted)
    }

    private static func read(_ inside: Data) -> Packet? {
        switch (inside.first, inside.count) {
        case (0, 1): .alive
        case (2, 1): .end
        case (1, 1 + Sound.samples * 2):
            .sound([Int16](unsafeUninitializedCapacity: Sound.samples) { box, count in
                count = inside.dropFirst().copyBytes(to: UnsafeMutableRawBufferPointer(box)) / 2
            })
        default: nil
        }
    }

    private func isNew(_ n: UInt64) -> Bool { n > highest || (highest - n < 64 && seen & (1 << (highest - n)) == 0) }

    private mutating func remember(_ n: UInt64) {
        if n > highest {
            seen = n - highest < 64 ? seen << (n - highest) | 1 : 1
            highest = n
        } else {
            seen |= 1 << (highest - n)
        }
    }
}
