import Foundation
@testable import AudioLink
import Testing

private let key = Data((0 ..< 32).map { UInt8($0) })
private func tone(_ value: Int16 = 5000) -> [Int16] { [Int16](repeating: value, count: Sound.samples) }

/// One side of a call. A class, because the test macros cannot change a value.
private final class End {
    private var seal: Seal
    init(_ side: Side, key k: Data = key) throws { seal = try #require(Seal(key: k, side: side)) }
    func close(_ packet: Packet) -> Data { seal.close(packet) }
    func open(_ data: Data) -> (number: UInt64, packet: Packet, restarted: Bool)? { seal.open(data) }
}

@Suite struct SealTests {
    @Test func thereAndBack() throws {
        let p = try End(.phone), m = try End(.mac)
        let sound = (0 ..< Sound.samples).map { Int16($0 * 7 - 1000) }
        let one = try #require(m.open(p.close(.sound(sound)))), two = try #require(m.open(p.close(.alive)))
        #expect(one.packet == .sound(sound))
        #expect(two.packet == .alive)
        #expect(two.number == one.number + 1)
        #expect(p.open(m.close(.end))?.packet == .end)
    }

    /// A packet must fit inside Tailscale: 1280, with 48 for the headers.
    @Test func fitsInOnePacket() throws { #expect(try End(.phone).close(.sound(tone())).count == 989) }

    @Test func refusesWhatIsNotRight() throws {
        let p = try End(.phone), m = try End(.mac), stranger = try End(.phone, key: Data(repeating: 9, count: 32))
        let genuine = p.close(.alive)
        for i in genuine.indices {
            var broken = genuine
            broken[i] ^= 1
            #expect(m.open(broken) == nil, "byte \(i)")
        }
        #expect(m.open(stranger.close(.alive)) == nil)
        #expect(m.open(m.close(.alive)) == nil, "its own sound sent back")
        for short in [Data(), genuine.prefix(3), genuine.prefix(12), genuine.prefix(28), genuine.dropLast()] { #expect(m.open(short) == nil) }
        #expect(m.open(genuine) != nil, "a stranger must not block the genuine one")
        #expect(m.open(genuine) == nil, "the second time")
        #expect(Seal(key: Data(count: 31), side: .mac) == nil)
    }

    @Test func outOfOrderIsFineButOldIsNot() throws {
        let p = try End(.phone), m = try End(.mac)
        let row = (0 ..< 100).map { _ in p.close(.alive) }
        #expect(m.open(row[50]) != nil)
        #expect(m.open(row[49]) != nil)
        #expect(m.open(row[49]) == nil)
        #expect(m.open(row[99]) != nil)
        #expect(m.open(row[36]) != nil)
        #expect(m.open(row[35]) == nil, "too old to know whether it came in before")
    }

    /// If the app restarts during a call, the Mac must believe it right away. And the same nonce never comes twice.
    @Test func restart() throws {
        let old = try End(.phone), m = try End(.mac), before = (0 ..< 200).map { _ in old.close(.alive) }
        #expect(m.open(before[0])?.restarted == true)
        #expect(before[1 ..< 150].allSatisfy { m.open($0)?.restarted == false })
        let new = try End(.phone), one = new.close(.alive)
        #expect(m.open(one)?.restarted == true)
        #expect(m.open(before[199]) == nil, "from before the restart, and never seen")
        #expect(m.open(new.close(.alive))?.restarted == false, "something old does not put it back")
        #expect(Set((before + [one]).map { $0.prefix(Seal.head) }).count == 201)
    }
}

@Suite struct JitterBufferTests {
    private final class Queue {
        private var buffer = JitterBuffer()
        var target: Int { buffer.target }
        var waiting: Int { buffer.waiting }
        func add(_ number: UInt64, _ sound: [Int16]) { buffer.add(number, sound) }
        @discardableResult func play(_ pieces: Int = 1) -> [Float] {
            var out = [Float](repeating: 9, count: Sound.samples * pieces)
            out.withUnsafeMutableBufferPointer { buffer.play($0) }
            return out
        }
    }

    private func loud(_ x: [Float]) -> Int { x.count { $0 != 0 } / Sound.samples }

    @Test func waitsUntilThereIsEnoughAndPlaysInOrder() {
        let q = Queue()
        q.add(2, tone(200))
        q.add(1, tone(100))
        #expect(q.play() == [Float](repeating: 0, count: Sound.samples))
        q.add(3, tone(300))
        #expect((0 ..< 3).map { _ in Sound.integer(q.play()[5]) } == [100, 200, 300])
        q.add(2, tone(200))
        #expect(q.waiting == 0, "too late")
    }

    @Test func neverMoreThan200Milliseconds() {
        let q = Queue()
        for n in 1 ... 500 {
            q.add(UInt64(n), tone(Int16(n)))
            #expect(q.waiting <= JitterBuffer.limit)
        }
        #expect(Sound.integer(q.play()[0]) > 480, "it drops the oldest, not the newest")
    }

    @Test func badNetworkWaitsLongerAndGoodNetworkShorterAgain() {
        let q = Queue()
        var n = UInt64(0)
        for _ in 0 ..< 20 {
            for _ in 0 ..< q.target { n += 1; q.add(n, tone()) }
            q.play(q.target + 1)
        }
        #expect(q.target == JitterBuffer.longest)
        for _ in 0 ..< q.target { n += 1; q.add(n, tone()) }
        for _ in 0 ..< 9000 { n += 1; q.add(n, tone()); q.play() }
        #expect(q.target == JitterBuffer.shortest)
    }

    /// An agent that finished talking is not a bad network.
    @Test func aPauseDoesNotMakeItSlower() {
        let q = Queue()
        var n = UInt64(0)
        for _ in 0 ..< 20 {
            for _ in 0 ..< 4 { n += 1; q.add(n, tone()) }
            n += 1
            q.add(n, [])
            #expect(loud(q.play(6)) == 4)
        }
        #expect(q.target == JitterBuffer.shortest)
    }

    @Test func aShortWordDoesNotGetStuck() {
        let q = Queue()
        q.add(1, tone())
        q.add(2, [])
        #expect(loud(q.play(2)) == 1)
    }

    /// Packets 4 and 5 never arrive. Then the previous piece rings on, softer every time, and the rest stays on time.
    @Test func fillsAGap() {
        let q = Queue()
        for n in [1, 2, 3, 6, 7] { q.add(UInt64(n), tone(Int16(n * 1000))) }
        #expect((0 ..< 7).map { _ in Sound.integer(q.play()[5]) } == [1000, 2000, 3000, 1500, 750, 6000, 7000])
        #expect(q.target == JitterBuffer.shortest)
    }

    @Test func aBigGapHoldsNothingUp() {
        let q = Queue()
        for n in [1, 2, 3, 9001] { q.add(UInt64(n), tone()) }
        q.play(6)
        #expect(Sound.integer(q.play()[5]) == 5000)
        #expect(q.waiting == 0)
    }

    @Test func skipsSilenceWhenItFillsUp() {
        let q = Queue()
        for n in 1 ... 6 { q.add(UInt64(n), tone(n < 3 ? 0 : 5000)) }
        q.play()
        #expect(q.waiting == 4)
    }
}

@Suite struct ShapeTests {
    private func wave(_ hz: Double, _ rate: Double, _ n: Int) -> [Float] { (0 ..< n).map { Float(sin(2 * .pi * hz * Double($0) / rate)) } }
    private func strength(_ x: some Collection<Float>) -> Float { (x.reduce(0) { $0 + $1 * $1 } / Float(x.count)).squareRoot() }

    @Test func slicesExactly() {
        var s = Slicer(), out: [[Int16]] = []
        for i in 0 ..< 10 { out += [Float](repeating: Float(i) / 10, count: 313).withUnsafeBufferPointer { s.slice($0) } }
        #expect(out.count == 3130 / Sound.samples)
        #expect(out.allSatisfy { $0.count == Sound.samples })
        #expect(out[0][312] == 0 && out[0][313] == Sound.integer(0.1))
        #expect(Sound.integer(3) == 32_767 && Sound.integer(-3) == -32_767)
    }

    @Test func speechStaysAndSqueaksDisappear() {
        var a = Resampler(), b = Resampler(), c = Resampler()
        #expect(abs(strength(a.halve(wave(1000, 48_000, 4800)).dropFirst(50)) - 0.707) < 0.01)
        #expect(strength(b.halve(wave(18_000, 48_000, 4800)).dropFirst(50)) < 0.01, "would sound like 6 kHz otherwise")
        #expect(abs(strength(c.double(wave(1000, 24_000, 2400)).dropFirst(50)) - 0.707) < 0.01)
    }

    @Test func inPiecesOrAtOnceIsTheSame() {
        let x = wave(700, 48_000, 4803)
        var a = Resampler(), b = Resampler(), pieces: [Float] = [], i = 0
        for size in [1, 7, 512, 0, 511, 3, 512, 1000, 1, 1, 2255] { pieces += b.halve(Array(x[i ..< i + size])); i += size }
        #expect(i == 4803)
        #expect(pieces == a.halve(x))
    }
}

@Suite(.serialized) struct LinkTests {
    private func pair(_ port: UInt16) throws -> (Link, Link) {
        let address = Address(ip: "127.0.0.1", port: port)
        let mac = try Link(.mac, key: key, here: address)
        return (try Link(.phone, key: key, there: address), mac)
    }

    private func close(_ links: Link...) { links.forEach { $0.close() } }

    private func hear(_ link: Link, _ pieces: Int) -> [Float] {
        var out = [Float](repeating: 0, count: Sound.samples * pieces)
        out.withUnsafeMutableBufferPointer { link.listen($0) }
        return out
    }

    /// Talks 20 ms at a time in real time, and returns what the other side heard.
    private func talk(_ from: Link, _ to: Link, _ value: Float, _ pieces: Int) async throws -> [Float] {
        var out: [Float] = []
        for _ in 0 ..< pieces {
            [Float](repeating: value, count: Sound.samples).withUnsafeBufferPointer(from.say)
            try await Task.sleep(for: .milliseconds(20))
            out += hear(to, 1)
        }
        return out
    }

    private func heard(_ out: [Float], _ value: Float) -> Bool { out.count { abs($0 - value) < 0.001 } > 15 * Sound.samples }

    @Test func bothSidesHearEachOther() async throws {
        let (phone, mac) = try pair(39_511)
        defer { close(phone, mac) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(mac.lastHeard != nil, "without sound the Mac already knows that the phone is there")
        #expect(heard(try await talk(phone, mac, 0.25, 25), 0.25))
        #expect(heard(try await talk(mac, phone, -0.5, 25), -0.5))
    }

    @Test func mutedMeansNothingToHearButStillThere() async throws {
        let (phone, mac) = try pair(39_512)
        defer { close(phone, mac) }
        phone.muted = true
        #expect(try await talk(phone, mac, 0.25, 40).allSatisfy { $0 == 0 })
        #expect(Date().timeIntervalSince(try #require(mac.lastHeard)) < 0.7)
    }

    /// From wifi to 5G: the phone suddenly comes from somewhere else.
    @Test func aNewAddressOfThePhoneWorksRightAway() async throws {
        let (first, mac) = try pair(39_513)
        defer { mac.close() }
        _ = try await talk(first, mac, 0.1, 15)
        first.close()
        let then = try Link(.phone, key: key, there: Address(ip: "127.0.0.1", port: 39_513))
        defer { then.close() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(heard(try await talk(mac, then, 0.5, 25), 0.5))
        #expect(heard(try await talk(then, mac, 0.25, 25), 0.25), "the new one counts from 1 again")
    }

    /// iOS cleans up the socket when the app is paused.
    @Test func aCleanedUpSocketComesBack() async throws {
        let (phone, mac) = try pair(39_517)
        defer { close(phone, mac) }
        try await Task.sleep(for: .milliseconds(100))
        let nothing = open("/dev/null", O_RDWR)
        dup2(nothing, try #require(phone.mailbox).socketID)
        Darwin.close(nothing)
        #expect(try await talk(mac, phone, 0.5, 10).suffix(Sound.samples).allSatisfy { $0 == 0 })
        try await Task.sleep(for: .seconds(4))
        #expect(heard(try await talk(mac, phone, 0.5, 25), 0.5))
    }

    @Test func aStrangerGetsNothing() async throws {
        let (phone, mac) = try pair(39_514), stranger = try Link(.phone, key: Data(repeating: 7, count: 32), there: Address(ip: "127.0.0.1", port: 39_514))
        defer { close(phone, mac, stranger) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await talk(mac, phone, 0.5, 25).contains { $0 != 0 })
        #expect(stranger.lastHeard == nil)
    }

    /// Like on the Mac: two audio devices at 48,000 with pieces of 512, each on its own thread.
    @Test func theBridgeWorksWithPiecesOfTheMac() async throws {
        let (phone, mac) = try pair(39_518)
        defer { close(phone, mac) }
        let bridge = Bridge(mac), hears = DispatchQueue(label: "hears"), speaks = DispatchQueue(label: "speaks")
        try await Task.sleep(for: .milliseconds(100))
        var atThePhone: [Float] = [], onTheMac: [Float] = [], done = 0
        for turn in 1 ... 40 {
            [Float](repeating: 0.25, count: Sound.samples).withUnsafeBufferPointer(phone.say)
            try await Task.sleep(for: .milliseconds(20))
            while done + 512 <= turn * 960 {
                hears.sync { bridge.hear([Float](repeating: -0.5, count: 512)) }
                onTheMac += speaks.sync { bridge.give(512) }
                done += 512
            }
            atThePhone += hear(phone, 1)
        }
        #expect(onTheMac.count == done)
        #expect(atThePhone.count { abs($0 + 0.5) < 0.01 } > 20 * Sound.samples)
        #expect(onTheMac.count { abs($0 - 0.25) < 0.01 } > 20 * 960)
    }

    @Test func hangingUpArrivesRightAway() async throws {
        let (phone, mac) = try pair(39_516)
        defer { phone.close() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!phone.ended)
        mac.close(end: true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(phone.ended)
    }

    @Test func anAddressInUseSaysSo() throws {
        let address = Address(ip: "127.0.0.1", port: 39_515), first = try Link(.mac, key: key, here: address)
        defer { first.close() }
        #expect(throws: LinkError.addressInUse) { try Link(.mac, key: key, here: address) }
        #expect(throws: LinkError.key) { try Link(.mac, key: Data(count: 5), here: address) }
    }
}
