import Foundation
import os

/// The sound between the phone and the Mac. `say` takes what sounds here, `listen` gives what the other side says. Both may be called from the audio thread.
public final class Link: @unchecked Sendable {      // `seal`, `mailbox`, `contact`, `silent` and `last` only on `queue`, the rest behind a lock
    private let queue = DispatchQueue(label: "link", qos: .userInteractive)
    private let slicer = OSAllocatedUnfairLock(initialState: Slicer())
    private let buffer = OSAllocatedUnfairLock(initialState: JitterBuffer())
    private let heard = OSAllocatedUnfairLock<Date?>(initialState: nil)
    private let mute = OSAllocatedUnfairLock(initialState: false)
    private let over = OSAllocatedUnfairLock(initialState: false)
    private var seal: Seal
    private(set) var mailbox: Mailbox?
    private let there: Address?
    private var contact = DispatchTime.now()        // when something came from the Mac, or when the phone started a new contact
    private var heartbeat: (any DispatchSourceTimer)?
    private var silent = false
    private var last: DispatchTime?         // the last thing that went to the other side

    /// The Mac gives `here`, the phone `there`.
    public init(_ side: Side, key: Data, here: Address? = nil, there: Address? = nil) throws {
        guard let seal = Seal(key: key, side: side) else { throw LinkError.key }
        (self.seal, self.there) = (seal, there)
        mailbox = try newMailbox(here: here)
        let clock = DispatchSource.makeTimerSource(queue: queue)
        clock.schedule(deadline: .now(), repeating: .milliseconds(500))
        clock.setEventHandler { [weak self] in
            guard let self else { return }
            // When the app was paused during a normal phone call, iOS may have cleaned up the socket. Without a sign of the Mac, the phone therefore keeps starting a new one.
            if there != nil, contact + .seconds(3) < .now() {
                contact = .now()
                mailbox = (try? newMailbox()) ?? mailbox
            }
            if let last, last + .milliseconds(400) > .now() { return }
            send(.alive)
        }
        heartbeat = clock
        clock.resume()
    }

    deinit { heartbeat?.cancel() }

    /// When something last came from the other side.
    public var lastHeard: Date? { heard.withLock { $0 } }

    /// The other side hung up.
    public var ended: Bool { over.withLock { $0 } }

    /// When muted, the other side hears nothing and the line stays open.
    public var muted: Bool {
        get { mute.withLock { $0 } }
        set { mute.withLock { $0 = newValue } }
    }

    /// Sound of this side: `Sound.rate`, one channel.
    public func say(_ stream: UnsafeBufferPointer<Float>) {
        let pieces = slicer.withLock { [s = UncheckedIn(stream)] in $0.slice(s.stream) }, muted = muted
        if !pieces.isEmpty { queue.async { [weak self] in pieces.forEach { self?.ship(muted ? nil : $0) } } }
    }

    public func listen(_ out: UnsafeMutableBufferPointer<Float>) {
        buffer.withLock { [o = UncheckedOut(out)] in $0.play(o.out) }
    }

    /// With `end` the other side hears right away that you hung up. Three times, because a packet can get lost.
    public func close(end: Bool = false) {
        queue.sync {
            if end { for _ in 0 ..< 3 { send(.end) } }
            heartbeat?.cancel()
            (heartbeat, mailbox) = (nil, nil)
        }
    }

    private func newMailbox(here: Address? = nil) throws -> Mailbox {
        try Mailbox(here: here, there: there, queue: queue) { [weak self] in self?.received($0) ?? false }
    }

    // MARK: - On `queue`

    /// Complete silence does not cross the line, which saves mobile data. The other side hears right away that it is silent.
    private func ship(_ sound: [Int16]?) {
        if let sound, sound.contains(where: { $0 != 0 }) {
            silent = false
            send(.sound(sound))
        } else if !silent {
            silent = true
            send(.alive)
        }
    }

    private func send(_ packet: Packet) {
        guard let mailbox else { return }
        last = .now()
        mailbox.send(seal.close(packet))
    }

    private func received(_ data: Data) -> Bool {
        guard let (number, packet, restarted) = seal.open(data) else { return false }
        if restarted { buffer.withLock { $0 = JitterBuffer() } }
        heard.withLock { $0 = Date() }
        contact = .now()
        switch packet {
        case .sound(let sound): buffer.withLock { $0.add(number, sound) }
        case .alive: buffer.withLock { $0.add(number, []) }
        case .end: over.withLock { $0 = true }
        }
        return true
    }
}

/// Only used within the same call, so the memory exists that long.
private struct UncheckedIn: @unchecked Sendable { let stream: UnsafeBufferPointer<Float>; init(_ s: UnsafeBufferPointer<Float>) { stream = s } }
private struct UncheckedOut: @unchecked Sendable { let out: UnsafeMutableBufferPointer<Float>; init(_ o: UnsafeMutableBufferPointer<Float>) { out = o } }
