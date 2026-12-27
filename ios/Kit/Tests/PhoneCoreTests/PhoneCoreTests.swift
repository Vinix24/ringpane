import Foundation
@testable import PhoneCore
import Testing

private let key = String(repeating: "00", count: 32)
private let pairing = Pairing(address: URL(string: "https://mac.example.ts.net")!, device: "ab12", key: key)
private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let writer = Agent(id: "writer", name: "Writer", state: .idle), planner = Agent(id: "planner", name: "Planner", state: .busy)
private let code = "ABCD-EFGH-JKMN-PQRS"
private let line = AudioRoute(ip: "100.64.0.1", port: 10991, key: Data(count: 32))

private let open = #"{"contract":"ringpane/1","result":"ok","line":{"ip":"100.64.0.1","port":10991,"key":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="}}"#
private let ok = #"{"contract":"ringpane/1","result":"ok"}"#
private let partial = #"{"contract":"ringpane/1","result":"partial"}"#
private func refused(_ why: String) -> String { #"{"contract":"ringpane/1","result":"refused","reason":"\#(why)"}"# }
private func failure(_ why: String) -> String { #"{"contract":"ringpane/1","error":"\#(why)"}"# }

private func book(_ call: String? = nil, ringing: String? = nil, onLine: Bool? = nil) -> String {
    func q(_ s: String?) -> String { s.map { "\"\($0)\"" } ?? "null" }
    return #"{"contract":"ringpane/1","agents":[{"id":"writer","name":"Writer","state":"idle","since":1799999000},{"id":"planner","name":"Planner","state":"busy","since":null}],"call":\#(q(call)),"ringing":\#(q(ringing)),"on_line":\#(onLine ?? (call != nil)),"measured":1800000000}"#
}

/// A stand-in for the Mac. It checks every request like the real one, and signs its answer.
private actor Mac {
    var says: [String: (Int, String)] = ["/agents": (200, book()), "/hangup": (200, ok)]
    var got: [String] = []
    private var signs = true, broken = false, key = String(repeating: "00", count: 32)
    private var waiting: [String: CheckedContinuation<Void, Never>] = [:]
    private var held: Set<String> = [], unsigned: Set<String> = []

    func say(_ path: String, _ text: String) { says[path] = (200, text) }
    func say(_ path: String, _ status: Int, _ text: String) { says[path] = (status, text) }
    func set(signs: Bool = true, broken: Bool = false) { (self.signs, self.broken) = (signs, broken) }
    /// After pairing, the app signs with the key from the code.
    func paired() { key = Contract.key(from: code) }
    func strangers(_ paths: String...) {
        unsigned = Set(paths)
        for p in paths { says[p] = (401, failure("x")) }
    }
    func hold(_ path: String) { held.insert(path) }
    func release(_ path: String) { held.remove(path); waiting.removeValue(forKey: path)?.resume() }
    func arrived(_ path: String) async { while waiting[path] == nil { await Task.yield() } }

    func answer(_ r: URLRequest) async throws -> (Data, URLResponse) {
        let path = r.url!.path, body = r.httpBody ?? Data()
        func head(_ k: String) -> String { r.value(forHTTPHeaderField: k) ?? "" }
        got.append(path)
        if broken { throw URLError(.cannotConnectToHost) }
        let pairs = path == "/pair", key = pairs ? Contract.key(from: code) : self.key
        #expect(head("X-Device") == (pairs ? "pair" : "ab12") && Int(head("X-Time")).map { $0 >= 1_800_000_000 } == true && head("X-Nonce").count == 32)
        #expect(!String(decoding: body, as: UTF8.self).contains(code))
        guard head("X-Signature") == Contract.sign(key, [r.httpMethod!, path, head("X-Time"), head("X-Nonce"), Contract.digest(body)]) else {
            #expect(pairs)      // only a wrong code may give a wrong signature
            return (Data(#"{"error":"x"}"#.utf8), HTTPURLResponse(url: r.url!, statusCode: 401, httpVersion: nil, headerFields: [:])!)
        }
        if held.contains(path) { await withCheckedContinuation { waiting[path] = $0 } }
        let (status, text) = says[path] ?? (404, failure("unknown request"))
        let signature = Contract.sign(key, ["answer", head("X-Nonce"), String(status), Contract.digest(Data(text.utf8))])!
        return (Data(text.utf8), HTTPURLResponse(url: r.url!, statusCode: status, httpVersion: nil, headerFields: signs && !unsigned.contains(path) ? ["X-Signature": signature] : [:])!)
    }
}

private final class Memory: PairingStore, @unchecked Sendable {
    var now: Pairing?
    var broken = false
    init(_ p: Pairing?) { now = p }
    func read() -> Pairing? { now }
    func write(_ p: Pairing?) throws { if broken { throw CocoaError(.fileWriteUnknown) }; now = p }
}

private final class Clock: @unchecked Sendable { var time = now }

struct ContractTests {
    /// These two values are in tests/test_ringpane.py too, so both sides do the same sum.
    @Test func sameSumAsTheMac() {
        let signature = Contract.sign(key, ["POST", "/call", "1800000000", String(repeating: "ab", count: 16), Contract.digest(Data(#"{"agent":"writer"}"#.utf8))])
        #expect(signature == "3e411f0cb0ca368888a78ada36a2179fd7822cd3ec0e151f5a97c58180a71cb3")
        for typed in [code, " abcd efgh jkmn pqrs", "ABCDEFGHJKMNPQRSé"] { #expect(Contract.key(from: typed) == "54d67fc8b25b771e51d545b6fdec397fffde0a820e051c231b0733181a9ddd98") }
    }

    @Test(arguments: ["", "00", String(repeating: "zz", count: 32), String(repeating: "+1", count: 32), String(repeating: "0", count: 63)])
    func brokenKey(_ k: String) { #expect(Contract.sign(k, ["x"]) == nil) }

    @Test func anUnknownStateDoesNotBreakThePhoneBook() throws {
        #expect(try JSONDecoder().decode(Agent.self, from: Data(#"{"id":"x","name":"X","state":"dancing","since":null}"#.utf8)).state == .unknown)
    }

    @Test func theLongestWaitIsOnTop() {
        func a(_ id: String, _ state: AgentState, _ since: Double?) -> Agent { Agent(id: id, name: id, state: state, since: since.map(Date.init(timeIntervalSince1970:))) }
        let b = PhoneBook(agents: [a("a", .idle, 1), a("b", .waiting, nil), a("c", .waiting, 20), a("d", .waiting, 10)], measured: now)
        #expect(b.waiting.map(\.id) == ["d", "c", "b"] && b.others.map(\.id) == ["a"])
    }

    @Test(arguments: [("mac.example.ts.net", "https://mac.example.ts.net"), (" https://mac.ts.net/ ", "https://mac.ts.net"), ("mac.ts.net:8443", "https://mac.ts.net:8443"), ("http://127.0.0.1:10990", "http://127.0.0.1:10990")])
    func goodAddress(_ typed: String, _ expected: String) { #expect(Pairing.address(from: typed)?.absoluteString == expected) }

    @Test func theAddressInTheSettings() {
        func shown(_ typed: String) -> String? { Pairing.address(from: typed).map { Pairing(address: $0, device: "", key: "").shown } }
        #expect(shown("mac.ts.net:8443") == "mac.ts.net:8443" && shown("https://mac.ts.net") == "mac.ts.net")
    }

    @Test(arguments: ["", "http://mac.ts.net", "ftp://mac.ts.net", "https://mac.ts.net/path", "https://a:b@mac.ts.net", "https://mac.ts.net?x=1", "no address"])
    func badAddress(_ typed: String) { #expect(Pairing.address(from: typed) == nil) }

    @Test func theToneIsAGoodWav() {
        let d = RingingTone.wav
        #expect(String(decoding: d.prefix(4), as: UTF8.self) == "RIFF" && d.count == 44 + 3 * 8000 * 2)
        #expect(d.dropFirst(44 + 16_000).allSatisfy { $0 == 0 })        // silent after one second
        #expect(d.dropFirst(44).prefix(16_000).contains { $0 != 0 })
    }
}

struct ConnectionTests {
    private let mac = Mac()
    private var connection: Connection { Connection(pairing, transport: { [mac] in try await mac.answer($0) }, clock: { now }) }

    @Test func phoneBook() async throws {
        let b = try await connection.phoneBook()
        #expect(b.agents.map(\.name) == ["Writer", "Planner"] && b.agents[0].since == Date(timeIntervalSince1970: 1_799_999_000) && b.measured == now)
    }

    @Test func calling() async throws {
        await mac.say("/call", open)
        #expect(try await connection.call("writer") == .ok(line))
        await mac.say("/line", open)
        #expect(try await connection.route() == line)
        await mac.say("/call", refused("it is asleep"))
        #expect(try await connection.call("writer") == .refused("it is asleep"))
        for broken in [ok, open.replacingOccurrences(of: "AAAA", with: "")] {       // no line, and half a key
            await mac.say("/call", broken)
            await #expect(throws: Problem.unreadable) { try await connection.call("writer") }
        }
    }

    @Test func anAnswerWithoutSignature() async {
        await mac.set(signs: false)
        for (status, problem) in [(200, Problem.notTrusted), (401, .notPaired), (502, .unreachable)] {
            await mac.say("/agents", status, book())
            await #expect(throws: problem) { try await connection.phoneBook() }
        }
    }

    @Test func theReasonOfTheMac() async {
        await mac.say("/agents", 503, failure("the settings are wrong"))
        await #expect(throws: Problem.mac("the settings are wrong", status: 503)) { try await connection.phoneBook() }
        await mac.say("/agents", book().replacingOccurrences(of: "ringpane/1", with: "ringpane/2"))
        await #expect(throws: Problem.unreadable) { try await connection.phoneBook() }
        await mac.set(broken: true)
        await #expect(throws: Problem.unreachable) { try await connection.phoneBook() }
    }
}

@MainActor struct PhoneTests {
    /// A stand-in for the microphone and the speaker.
    @MainActor final class FakeAudio: CallAudio {
        var routes: [AudioRoute] = [], works = true, called: Date?, stops = 0, rang = 0, rings = false, asksForMicrophone = false
        var state = AudioState.off, muted = false, speaker = false, ended: (@MainActor () -> Void)?
        private var question: CheckedContinuation<Void, Never>?

        func ring() { (rings, rang) = (true, rang + 1) }
        func begin(_ route: AudioRoute, called: Date) async -> String? {
            rings = false
            routes.append(route)
            self.called = called
            if asksForMicrophone { await withCheckedContinuation { question = $0 } }
            guard works else { return "The sound did not start." }
            state = .good
            return nil
        }
        func allow() async {
            while question == nil { await Task.yield() }
            question?.resume()
            question = nil
        }
        func stop() { (state, stops, rings) = (.off, stops + 1, false) }
    }

    private let mac = Mac(), store = Memory(pairing), audio = FakeAudio(), clock = Clock()

    private func newPhone() -> Phone { Phone(store: store, transport: { [mac] in try await mac.answer($0) }, clock: { [clock] in clock.time }, audio: audio) }

    /// A phone that is on a call with the writer.
    private func onACall() async -> Phone {
        let p = newPhone()
        await mac.say("/call", open)
        await mac.say("/agents", book("writer"))
        await p.call(writer)
        return p
    }

    /// An answer without a signature says "not paired". It may not come from the Mac, so the app hangs up to be sure.
    @Test func anUnsignedRefusalHangsUpToo() async {
        await mac.strangers("/call")
        let p = newPhone()
        await p.call(writer)
        #expect(await mac.got.contains("/hangup"))
        #expect(p.call == .none && p.notice == Problem.notPaired.text)
        await mac.say("/hangup", partial)
        await p.call(writer)
        #expect(p.call == .uncertain(writer))           // the Mac is not certain, so the button stays
    }

    /// The Mac forgot this iPhone. Then there is nothing to hang up, and the app does not get stuck.
    @Test func aMacThatForgotThisIPhone() async {
        await mac.strangers("/call", "/hangup", "/agents")
        let p = newPhone()
        await p.call(writer)
        #expect(p.call == .none && p.notice == Problem.notPaired.text)
    }

    @Test func readsTheKeyLater() {
        store.now = nil         // locked since it was switched on
        let p = newPhone()
        #expect(p.pairing == nil)
        store.now = pairing
        p.readAgain()
        #expect(p.pairing == pairing)
    }

    @Test func callAndHangUp() async {
        let p = await onACall()
        #expect(p.call == .connected(writer, since: now) && audio.routes == [line] && p.notice == nil)
        await mac.say("/agents", book())
        await p.hangUp()
        #expect(p.call == .none && p.notice == nil && audio.state == .off)
    }

    /// iOS only gives the microphone while the app is in view. The time to wait for that counts from your tap.
    @Test func countsFromYourTap() async {
        let p = newPhone()
        await mac.say("/call", open)
        await mac.hold("/call")
        let calls = Task { await p.call(writer) }
        await mac.arrived("/call")
        clock.time = now + 100
        await mac.release("/call")
        await calls.value
        #expect(audio.called == now)
    }

    @Test func hangUpWhileConnecting() async {
        let p = newPhone()
        await mac.say("/call", open)
        await mac.hold("/call")
        let calls = Task { await p.call(writer) }
        await mac.arrived("/call")
        #expect(p.call == .connecting(writer) && p.ringing == writer)
        await p.hangUp()
        await mac.release("/call")
        await calls.value
        #expect(p.call == .none && audio.routes.isEmpty)        // the late answer does not turn the microphone on
    }

    @Test func ringsUntilSomebodyPicksUp() async {
        let p = newPhone()
        await mac.say("/call", open)
        await mac.say("/agents", book("writer"))
        await mac.hold("/call")
        let calls = Task { await p.call(writer) }
        await mac.arrived("/call")
        #expect(audio.rings)
        await mac.release("/call")
        await calls.value
        #expect(!audio.rings && audio.state == .good)
        await mac.say("/agents", book("planner"))
        await p.call(planner)
        #expect(audio.rang == 1)        // during a transfer the Mac lets it ring, over the line
        #expect(p.call.agent == planner && audio.state == .good)
    }

    /// Ask an agent to transfer you, and the other one is on screen the moment it rings.
    @Test func showsWhoYouAreTransferredTo() async {
        let p = await onACall()
        #expect(p.ringing == nil)
        for call in ["writer", nil] {       // first the writer still listens, then there is nobody for a moment
            await mac.say("/agents", book(call, ringing: "planner"))
            await p.refresh()
            #expect(p.ringing?.id == "planner" && p.call.agent?.id == "writer" && audio.state == .good)
        }
        await mac.say("/agents", book("planner"))
        await p.refresh()
        #expect(p.ringing == nil && p.call.agent?.id == "planner")
    }

    @Test func aRefusalStopsTheTone() async {
        let p = newPhone()
        await mac.say("/call", refused("there is still text"))
        await p.call(writer)
        #expect(audio.rang == 1 && !audio.rings && p.call == .none && p.notice == "There is still text.")
    }

    @Test func aRefusedTransferKeepsTheRunningCall() async {
        let p = await onACall()
        await mac.say("/call", refused("there is still text"))
        await p.call(planner)
        #expect(p.call.agent == writer && p.notice == "There is still text." && audio.state == .good)
    }

    @Test func withoutSoundTheMacHangsUp() async {
        let p = newPhone()
        audio.works = false
        await mac.say("/call", open)
        await p.call(writer)
        #expect(p.call == .none && p.notice?.hasPrefix("The sound did not start. ") == true)
        #expect(await mac.got.contains("/hangup"))
    }

    @Test func theLineStaysOpenDuringATransfer() async {
        let p = await onACall(), stops = audio.stops
        await mac.say("/agents", book())            // an agent transfers you: nobody for a moment
        await p.refresh()
        #expect(p.call == .connected(writer, since: now))
        await mac.say("/agents", book("planner"))
        await p.refresh()
        #expect(p.call.agent?.id == "planner" && audio.stops == stops)
        await mac.say("/agents", book())
        audio.state = .off          // no agent and no sound: then it is over
        await p.refresh()
        #expect(p.call == .none)
    }

    @Test func nobodyOnTheLineForLongIsOver() async {
        let p = await onACall(), empty = PhoneBook(agents: [writer], measured: now)
        p.follow(empty)
        clock.time = now + 29
        p.follow(empty)
        #expect(p.call.agent == writer)
        p.follow(PhoneBook(agents: [writer], ringing: "planner", measured: now))        // waking somebody up takes long, and that is not nobody
        clock.time = now + 60
        p.follow(empty)
        clock.time = now + 89
        p.follow(empty)
        #expect(p.call.agent == writer)
        clock.time = now + 90
        p.follow(empty)
        #expect(p.call == .none && audio.state == .off)
    }

    /// The Mac may be out of reach at that moment. The microphone must not wait for it.
    @Test func hangingUpTurnsTheMicrophoneOffRightAway() async {
        let p = await onACall()
        await mac.hold("/hangup")
        let hangs = Task { _ = await p.hangUp() }
        await mac.arrived("/hangup")
        #expect(p.call == .hangingUp && audio.state == .off)
        await mac.release("/hangup")
        await hangs.value
    }

    /// The first time iOS asks for the microphone. If you hang up and only then tap Allow, it must not go on after all.
    @Test func hangUpWhileIosAsksForTheMicrophone() async {
        let p = newPhone()
        audio.asksForMicrophone = true
        await mac.say("/call", open)
        let calls = Task { await p.call(writer) }
        while audio.routes.isEmpty { await Task.yield() }
        await p.hangUp()
        await audio.allow()
        await calls.value
        #expect(p.call == .none && audio.state == .off)
    }

    @Test func theMacHangsUp() async {
        let p = await onACall()
        audio.ended?()
        #expect(p.call == .none)
        for _ in 1 ... 2 { await p.refresh() }      // the Mac is still hanging up and still names it
        #expect(p.book?.call == "writer" && p.call == .none)
    }

    @Test func pickUpTheSoundAgain() async {
        let p = newPhone()
        await mac.say("/agents", book("writer"))
        await p.refresh()
        #expect(p.call.agent?.id == "writer")
        await mac.say("/line", 409, failure("there is no open line"))
        await p.pickUpSound()
        #expect(audio.routes.isEmpty && p.notice == "There is no open line.")
        await mac.say("/line", open)
        await p.pickUpSound()
        #expect(audio.routes == [line] && p.notice == nil)
        await p.pickUpSound()
        #expect(audio.routes.count == 1)
    }

    @Test func anUnconfirmedHangUpKeepsTheButton() async {
        let p = await onACall()
        await mac.set(broken: true)
        await p.hangUp()
        #expect(p.call == .uncertain(writer) && p.trouble == .unreachable && p.notice != nil)
        await mac.set()
        await mac.say("/agents", book())
        await p.refresh()
        #expect(p.call == .uncertain(writer))       // the phone book says nothing about a line that is still open
        await p.call(planner)
        #expect(await mac.got.filter { $0 == "/call" }.count == 1)      // first hang up, then call again
        await mac.say("/hangup", partial)
        #expect(await !p.hangUp())
        #expect(p.call == .uncertain(writer))
        await mac.say("/hangup", ok)
        #expect(await p.hangUp())
        #expect(p.call == .none && p.notice == nil)
    }

    @Test func aLostAnswerHangsUp() async {
        for (status, closes) in [(504, true), (500, true), (504, false)] {
            let p = newPhone()
            await mac.say("/call", status, failure("that took too long"))
            await mac.say("/hangup", closes ? ok : partial)
            await p.call(writer)
            #expect(await mac.got.suffix(3) == ["/call", "/hangup", "/agents"])
            #expect(p.call == (closes ? .none : .uncertain(writer)) && audio.routes.isEmpty)
        }
    }

    @Test func aFailedTransfer() async {
        for (status, hangsUp) in [(504, true), (500, true), (409, false), (0, false)] {     // 0: the network stuttered
            let p = newPhone()
            await mac.say("/agents", book("planner"))
            await p.refresh()
            await mac.say("/call", status, failure("it did not work"))
            await mac.set(broken: status == 0)
            await mac.say("/hangup", partial)
            await mac.say("/agents", hangsUp ? book() : book("planner"))
            await p.call(writer)
            #expect(await mac.got.suffix(2).first == (hangsUp ? "/hangup" : "/call"))
            #expect(hangsUp ? p.call == .uncertain(writer) : p.call.agent?.id == "planner")
            await mac.set()
        }
    }

    @Test func aRejectedCallDoesNotNeedAHangUp() async {
        let p = newPhone()
        await mac.say("/call", 409, failure("somebody is calling already"))
        await p.call(writer)
        #expect(p.call == .none && p.notice == "Somebody is calling already.")
        #expect(await !mac.got.contains("/hangup"))
    }

    @Test func unpairingHangsUpFirst() async {
        let p = newPhone()
        await mac.say("/agents", book("writer"))
        await p.refresh()
        await mac.say("/hangup", partial)
        await p.unpair()
        #expect(store.now == pairing && p.pairing == pairing && p.notice != nil)
        await mac.say("/hangup", ok)
        await mac.say("/agents", book())
        await p.unpair()
        #expect(store.now == nil && p.call == .none && p.pairing == nil && p.book == nil)
    }

    @Test func somebodyOnTheLineWithoutAName() async {
        let p = newPhone()
        await mac.say("/agents", book(onLine: true))
        await p.refresh()
        #expect(p.call.agent == .somebody)      // the button to hang up must be there
        await mac.say("/agents", book())
        await p.refresh()
        #expect(p.call == .none)
    }

    @Test func troubleKeepsThePhoneBook() async {
        let p = newPhone()
        await p.refresh()
        await mac.set(broken: true)
        await p.refresh()
        #expect(p.book?.agents.count == 2 && p.trouble == .unreachable)
        await mac.set()
        await p.refresh()
        #expect(p.trouble == nil)
    }

    @Test func pairing_() async {
        store.now = nil
        let p = newPhone()
        await p.pair(address: "http://mac.example.ts.net", code: code, name: "iPhone")
        #expect(p.notice != nil && p.pairing == nil)
        #expect(await mac.got.isEmpty)
        await mac.say("/pair", #"{"contract":"ringpane/1","device":"ab12"}"#)
        await p.pair(address: "mac.example.ts.net", code: "AAAA-AAAA-AAAA-AAAA", name: "iPhone")
        #expect(p.notice != nil && store.now == nil)
        await mac.set(signs: false)         // another program pretends to be the Mac
        await p.pair(address: "mac.example.ts.net", code: code, name: "iPhone")
        #expect(p.notice == Problem.notTrusted.text && store.now == nil)
        await mac.set()
        await mac.paired()
        await p.pair(address: "mac.example.ts.net", code: code.lowercased(), name: "iPhone")
        #expect(store.now == Pairing(address: pairing.address, device: "ab12", key: Contract.key(from: code)) && p.pairing == store.now)
        #expect(p.book?.agents.count == 2 && p.notice == nil)
    }

    @Test func aKeyThatCannotBeStored() async {
        (store.now, store.broken) = (nil, true)
        let p = newPhone()
        await mac.say("/pair", #"{"contract":"ringpane/1","device":"ab12"}"#)
        await p.pair(address: "mac.example.ts.net", code: code, name: "iPhone")
        #expect(p.pairing == nil && p.notice != nil)
    }
}
