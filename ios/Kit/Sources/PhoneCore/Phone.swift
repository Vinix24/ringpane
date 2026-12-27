import Foundation
import Observation

/// Keeps the pairing. In the app that is the keychain, in the tests it is memory.
public protocol PairingStore: Sendable {
    func read() -> Pairing?
    func write(_ pairing: Pairing?) throws
}

/// Where you are in a call.
public enum Call: Equatable, Sendable {
    case none
    case connecting(Agent)
    case connected(Agent, since: Date)
    case hangingUp
    /// A line may still be open. This stays, with the button to hang up, until the Mac says that everything is closed.
    case uncertain(Agent?)

    public var agent: Agent? {
        switch self {
        case .connecting(let a), .connected(let a, _): a
        case .uncertain(let a): a
        case .none, .hangingUp: nil
        }
    }
}

/// The state of the whole app: the phone book, the call and what went wrong. The screens read from this and do nothing themselves.
@MainActor @Observable
public final class Phone {
    public private(set) var pairing: Pairing?
    public private(set) var book: PhoneBook?
    public private(set) var call: Call = .none {
        didSet { stopSoundAfterCall() }     // the microphone goes off the moment you hang up, also when the Mac has not confirmed it yet
    }
    /// The Mac cannot be read right now, so what is on screen may be old.
    public private(set) var trouble: Problem?
    /// Something you tapped failed. Stays until you close it.
    public private(set) var notice: String?
    public private(set) var isPairing = false
    public let audio: any CallAudio

    @ObservationIgnored private let store: any PairingStore
    @ObservationIgnored private let transport: Connection.Transport
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private var turn = 0        // goes up with every call and every hang-up. An answer to an old turn no longer counts
    @ObservationIgnored private var macHungUp = Date.distantPast        // its phone book may still say for a moment that somebody is on the line
    @ObservationIgnored private var nobodySince: Date?
    @ObservationIgnored private var asked = 0       // so a slow answer does not overtake a newer one

    public init(store: any PairingStore, transport: @escaping Connection.Transport = Connection.network, clock: @escaping @Sendable () -> Date = { Date() }, audio: any CallAudio) {
        (self.store, self.transport, self.clock, self.audio) = (store, transport, clock, audio)
        pairing = store.read()
        audio.ended = { [weak self] in self?.theMacHungUp() }
    }

    private var connection: Connection? { pairing.map { Connection($0, transport: transport, clock: clock) } }

    /// Right after a restart of the iPhone the key is not readable until you unlock it.
    public func readAgain() { if pairing == nil { pairing = store.read() } }

    public func closeNotice() { notice = nil }

    // MARK: - Phone book

    public func refresh() async {
        guard let connection, let with = pairing else { return }
        asked += 1
        let (this, then) = (asked, turn)
        do {
            let new = try await connection.phoneBook()
            guard this == asked, with == pairing else { return }
            (book, trouble) = (new, nil)
            if then == turn { follow(new) }
        } catch let problem as Problem {
            if this == asked, with == pairing { trouble = problem }
        } catch {}      // cancelled because the screen went away
    }

    /// The Mac knows whether somebody is still on the line: it hangs up itself when your iPhone is gone for three minutes, and an agent can transfer you.
    func follow(_ new: PhoneBook) {
        let who = new.agents.first { $0.id == new.call } ?? (new.onLine ? .somebody : nil)
        nobodySince = who == nil && new.ringing == nil ? nobodySince ?? clock() : nil
        switch call {
        case .connected where who == nil && audio.state != .off && (nobodySince.map { clock() < $0 + 30 } ?? true):
            break       // during a transfer nobody is on the line for a moment, and the sound must stay. When the Mac hangs up, the sound says so itself
        case .connected(let now, let since) where who?.id != now.id:
            call = who.map { .connected($0, since: since) } ?? .none
        case .none:
            if let who, clock() >= macHungUp + 10 { call = .connected(who, since: clock()) }
        default: break
        }
    }

    /// Who is ringing now: the agent you tapped, or the one an agent transfers you to.
    public var ringing: Agent? {
        switch call {
        case .connecting(let agent): agent
        case .connected(let now, _): trouble == nil ? book.flatMap { b in b.agents.first { $0.id == b.ringing && $0.id != now.id } } : nil
        case .none, .hangingUp, .uncertain: nil
        }
    }

    // MARK: - Calling

    /// Calls an agent. If there is a call already, the Mac transfers it over the same line.
    public func call(_ agent: Agent) async {
        guard let connection, call != .hangingUp, call.agent?.id != agent.id else { return }
        switch call {
        case .connecting, .uncertain: return
        case .none, .connected, .hangingUp: break
        }
        let previous = call
        turn += 1
        let (this, called) = (turn, clock())
        (call, notice) = (.connecting(agent), nil)
        if previous == .none { audio.ring() }       // during a transfer the line is open, and the Mac lets it ring
        do {
            let result = try await connection.call(agent.id)
            guard this == turn else { return }
            switch result {
            case .ok(let route):
                if let wrong = await audio.begin(route, called: called) {
                    guard this == turn else { return stopSoundAfterCall() }
                    let closed = await hangUp()
                    notice = wrong + " " + (closed ? String(localized: "The Mac hung up again.", bundle: .module) : notice ?? "")
                    return
                }
                stopSoundAfterCall()
            case .refused(let reason):
                (call, notice) = (previous, Problem.mac(reason).text)
                return await refresh()
            }
            guard this == turn else { return }
            call = .connected(agent, since: clock())
        } catch {
            guard this == turn else { return }
            let problem = error as? Problem, text = problem?.text ?? String(localized: "The call was interrupted.", bundle: .module)
            if previous == .none || problem?.saidByMac == true, problem?.nothingDone != true {
                // The Mac may have connected while its answer got lost. Then somebody is listening without you hearing them.
                // During a transfer that only counts when the Mac itself says it failed. Otherwise a stuttering network would end your running call.
                if await hangUp() { notice = text + " " + String(localized: "The call was ended.", bundle: .module) }
                return
            }
            if problem == .notPaired, previous == .none {       // this answer has no signature, so make sure
                let closed = await hangUp()
                guard turn == this + 1 else { return }          // you called again meanwhile
                if closed || trouble == .notPaired { (call, notice) = (.none, text) }       // still "not paired"? Then the Mac really does not know this iPhone
                return
            }
            (call, notice) = (previous, text)
        }
        await refresh()
    }

    /// You are on a call, but the sound does not go through this app. For example because it restarted.
    public func pickUpSound() async {
        guard let connection, case .connected = call, audio.state == .off else { return }
        let this = turn
        do {
            let route = try await connection.route()
            guard this == turn, case .connected = call, audio.state == .off else { return }
            let wrong = await audio.begin(route, called: clock())
            stopSoundAfterCall()
            if this == turn { notice = wrong }
        } catch {
            if this == turn { notice = (error as? Problem)?.text }
        }
    }

    /// While iOS asks for the microphone, the call may already be over by the time you answer.
    private func stopSoundAfterCall() {
        switch call {
        case .none, .hangingUp, .uncertain: audio.stop()
        case .connecting, .connected: break
        }
    }

    private func theMacHungUp() {
        guard case .connected = call else { return }
        turn += 1
        (call, macHungUp) = (.none, clock())
        Task { await refresh() }
    }

    /// Always goes through, also while it is still connecting. Returns whether the Mac says that everything is closed.
    @discardableResult public func hangUp() async -> Bool {
        guard let connection, call != .hangingUp else { return false }
        turn += 1
        let (this, who) = (turn, call.agent)
        (call, notice) = (.hangingUp, nil)
        let wrong: String?
        do {
            wrong = try await connection.hangUp().map { Problem.mac($0).text }
        } catch {
            wrong = String(localized: "Hanging up is not confirmed.", bundle: .module) + " " + ((error as? Problem)?.text ?? String(localized: "Try again.", bundle: .module))
        }
        guard this == turn else { return false }
        (call, notice) = (wrong == nil ? .none : .uncertain(who), wrong)
        await refresh()
        return wrong == nil
    }

    // MARK: - Pairing

    public func pair(address: String, code: String, name: String) async {
        guard !isPairing else { return }
        guard let url = Pairing.address(from: address) else {
            notice = String(localized: "That address is not right. It looks like this: mac.yourname.ts.net:8443.", bundle: .module)
            return
        }
        (isPairing, notice) = (true, nil)
        defer { isPairing = false }
        do {
            let new = try await Connection.pair(url, code: code, name: name, transport: transport, clock: clock)
            try store.write(new)
            turn += 1
            (pairing, book, call, trouble) = (new, nil, .none, nil)
        } catch {
            notice = (error as? Problem)?.text ?? String(localized: "The key cannot be stored on this iPhone, so it is not paired.", bundle: .module)
            return
        }
        await refresh()
    }

    /// Erases the key on this iPhone. Hangs up first, because without the key that is no longer possible.
    public func unpair() async {
        if call != .none, await !hangUp(), trouble != .notPaired {
            notice = String(localized: "The pairing stays for now, because it is not certain that the Mac hung up. Try again.", bundle: .module)
            return
        }
        do { try store.write(nil) } catch {
            notice = String(localized: "The key cannot be erased. Try again.", bundle: .module)
            return
        }
        turn += 1
        (pairing, book, call, trouble, notice) = (nil, nil, .none, nil, nil)
    }
}
