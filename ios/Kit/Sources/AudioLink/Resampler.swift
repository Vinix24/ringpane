import Foundation

/// From 48,000 to 24,000 samples a second and back, for the audio devices of the Mac. On the iPhone, iOS does this.
///
/// The filter removes what lies above 12 kHz, otherwise that comes back as crackle.
public struct Resampler: Sendable {
    /// A half-band filter of 31 points with a Hann window. The sum is 1.
    private static let taps: [Float] = {
        let raw = (0 ..< 31).map { i -> Double in
            let x = Double(i - 15), hann = 0.5 - 0.5 * cos(2 * .pi * Double(i + 1) / 32)
            return (x == 0 ? 0.5 : sin(.pi * x / 2) / (.pi * x)) * hann
        }
        let sum = raw.reduce(0, +)
        return raw.map { Float($0 / sum) }
    }()

    private var old = [Float](repeating: 0, count: 30)
    private var odd = false

    public init() {}

    private mutating func filter(_ new: [Float]) -> [Float] {
        let all = old + new
        old = Array(all.suffix(30))
        return new.indices.map { i in
            var sum: Float = 0
            for j in 0 ..< 31 { sum += Self.taps[j] * all[i + j] }
            return sum
        }
    }

    public mutating func halve(_ samples: [Float]) -> [Float] {
        let smooth = filter(samples), begin = odd ? 1 : 0
        odd = (samples.count - begin) % 2 == 1 || (samples.isEmpty && odd)
        return stride(from: begin, to: smooth.count, by: 2).map { smooth[$0] }
    }

    public mutating func double(_ samples: [Float]) -> [Float] { filter(samples.flatMap { [$0 * 2, 0] }) }
}
