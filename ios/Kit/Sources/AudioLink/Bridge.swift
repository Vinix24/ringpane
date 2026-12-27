import Foundation

/// Between the audio devices of the Mac, at 48,000 samples a second, and the line.
///
/// `hear` and `give` each run on the audio thread of their own device. They share nothing.
public final class Bridge: @unchecked Sendable {
    private let link: Link
    private var down = Resampler()      // only in `hear`
    private var up = Resampler(), spare: [Float] = []       // only in `give`

    public init(_ link: Link) { self.link = link }

    /// What sounds on the Mac, so the voice of the agent, goes to the iPhone.
    public func hear(_ sound: [Float]) { down.halve(sound).withUnsafeBufferPointer(link.say) }

    /// What the iPhone sent, exactly as much as the device needs now.
    public func give(_ needed: Int) -> [Float] {
        while spare.count < needed {
            var piece = [Float](repeating: 0, count: 240)
            piece.withUnsafeMutableBufferPointer { link.listen($0) }
            spare += up.double(piece)
        }
        defer { spare.removeFirst(needed) }
        return Array(spare.prefix(needed))
    }
}
