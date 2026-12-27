import Foundation

/// The shape of the sound on the line: 24,000 samples a second, one channel, sixteen bits. Both sides are Apple devices, so the byte order is the same everywhere.
public enum Sound {
    public static let rate = 24_000.0
    /// Twenty milliseconds. With everything around it that fits in one packet, also inside Tailscale.
    public static let samples = 480

    static func integer(_ x: Float) -> Int16 { Int16((max(-1, min(1, x)) * 32_767).rounded()) }
    static func fraction(_ x: Int16) -> Float { Float(x) / 32_767 }

    /// So quiet that skipping it goes unnoticed: below -50 dB.
    static func isQuiet(_ sound: [Int16]) -> Bool { sound.allSatisfy { abs(Int32($0)) < 104 } }
}

/// Cuts a continuous stream into pieces of twenty milliseconds.
struct Slicer {
    private var rest: [Int16] = []

    mutating func slice(_ stream: UnsafeBufferPointer<Float>) -> [[Int16]] {
        rest.append(contentsOf: stream.lazy.map(Sound.integer))
        var out: [[Int16]] = []
        while rest.count >= Sound.samples {
            out.append(Array(rest.prefix(Sound.samples)))
            rest.removeFirst(Sound.samples)
        }
        return out
    }
}

/// Absorbs packets that arrive unevenly. The worse the network, the longer it waits, but there are never more than 200 milliseconds in line.
struct JitterBuffer {
    static let shortest = 3, longest = 8, limit = 10

    /// An empty piece means the other side went silent there.
    private var queue: [(number: UInt64, sound: [Int16])] = []
    private var played: UInt64 = 0
    private var previous: [Int16] = []      // empty when it was silent before
    private var filled = 0                  // this many gaps were filled in a row
    private var running = false
    private var good = 0                    // this many pieces were played in a row without running dry
    private(set) var target = JitterBuffer.shortest
    private var rest: ArraySlice<Int16> = []

    var waiting: Int { queue.count }

    /// Every packet of the other side has its own number, also when it is silent. That is how a gap shows.
    mutating func add(_ number: UInt64, _ sound: [Int16]) {
        guard number > played else { return }       // too late, that moment has passed
        let place = queue.lastIndex { $0.number < number }.map { $0 + 1 } ?? 0
        queue.insert((number, sound), at: place)
        if queue.count > Self.limit { queue.removeFirst(queue.count - target) }
        // If somebody only says "yes", that is fewer pieces than it normally saves up. When the other side went silent, it therefore starts right away.
        if queue.count >= target || sound.isEmpty { running = true }
    }

    /// Fills exactly as much as asked. If there is nothing, it is silent.
    mutating func play(_ out: UnsafeMutableBufferPointer<Float>) {
        for i in out.indices {
            if rest.isEmpty { rest = next() }
            out[i] = rest.popFirst().map(Sound.fraction) ?? 0
        }
    }

    private mutating func next() -> ArraySlice<Int16> {
        let silence = ArraySlice<Int16>(repeating: 0, count: 48)        // two milliseconds, then it looks again
        guard running else { return silence }
        while let first = queue.first, first.sound.isEmpty { (played, previous) = (queue.removeFirst().number, []) }
        // The clocks of the iPhone and the Mac do not run exactly alike. When it fills up, it skips silences.
        if queue.count > target + 1, let first = queue.first, Sound.isQuiet(first.sound) { played = queue.removeFirst().number }
        guard let first = queue.first else {
            if !previous.isEmpty { (good, target) = (0, min(Self.longest, target + 1)) }        // dry in the middle of a sentence: the network stutters
            (running, previous) = (false, [])
            return silence
        }
        // One to three packets lost: repeat the previous piece, softer every time. Without that, every loss drains the buffer a bit more.
        if !previous.isEmpty, first.number > played + 1, filled < 3 {
            (played, filled, previous) = (played + 1, filled + 1, previous.map { $0 / 2 })
            return previous[...]
        }
        let now = queue.removeFirst()
        (played, previous, filled, good) = (now.number, now.sound, 0, good + 1)
        if good >= 1500 { (good, target) = (0, max(Self.shortest, target - 1)) }        // half a minute without trouble: a bit shorter again
        return now.sound[...]
    }
}
