import AudioLink
import AVFoundation
import PhoneCore
import UIKit

/// The sound of a call on the iPhone: the microphone to the Mac and the agent to your ear. Nothing is recorded or stored.
///
/// As long as it runs the app stays awake, also with the iPhone locked.
@MainActor @Observable
final class PhoneAudio: CallAudio {
    private(set) var state = AudioState.off
    var muted = false { didSet { running?.link.muted = muted } }
    var speaker = false { didSet { chooseSpeaker() } }

    @ObservationIgnored var ended: (@MainActor () -> Void)?
    @ObservationIgnored private var running: (route: AudioRoute, link: Link, handset: Handset, since: Date)?
    @ObservationIgnored private var tone: AVAudioPlayer?
    @ObservationIgnored private var active = false      // iOS holds its sound for this app
    @ObservationIgnored private var guardian: Task<Void, Never>?
    @ObservationIgnored private var turn = 0        // goes up at every begin and every end. Whoever was still waiting for iOS knows that it is no longer needed
    @ObservationIgnored private var paused = false      // iOS paused the sound, for example for a normal phone call
    @ObservationIgnored private var tried = Date.distantPast
    @ObservationIgnored private var broken = false      // iOS restarted its sound, and a new microphone did not work yet
    @ObservationIgnored private var session: AVAudioSession { .sharedInstance() }

    init() {
        let c = NotificationCenter.default
        c.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] message in
            let kind = message.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            MainActor.assumeIsolated { self?.interrupted(kind == AVAudioSession.InterruptionType.began.rawValue) }
        }
        c.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] message in
            let reason = (message.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            MainActor.assumeIsolated { self?.otherDevice(reason) }
        }
        c.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.again() }
        }
        c.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.paused == true { self?.resume() } }
        }
    }

    /// If the tone fails, it is silent until the line is open. The call goes on.
    func ring() {
        guard running == nil, tone == nil, let new = try? AVAudioPlayer(data: RingingTone.wav) else { return }
        do { try prepare() } catch { return }
        new.numberOfLoops = -1
        new.play()
        tone = new
        chooseSpeaker()
    }

    private func stopTone() {
        tone?.stop()
        tone = nil
    }

    func begin(_ route: AudioRoute, called: Date) async -> String? {
        turn += 1
        let this = turn
        stopTone()      // the agent picked up
        // The microphone may only go on while the app is in view. If you are away for a moment this waits, but no longer than the Mac keeps the line open.
        while UIApplication.shared.applicationState != .active {
            if running == nil { release() }
            guard Date.now < called + 150, (try? await Task.sleep(for: .milliseconds(300))) != nil else { return String(localized: "You were out of the app for too long.") }
            guard this == turn else { return nil }
        }
        if running?.route == route { return nil }
        if running != nil { close() }
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard this == turn else { return nil }      // hung up in the meantime
        guard allowed else { return String(localized: "This app may not use your microphone. Allow it in Settings, under the name of this app.") }
        do {
            let link = try Link(.phone, key: route.key, there: Address(ip: route.ip, port: route.port)), handset = try Handset(link)
            running = (route, link, handset, .now)
            try start()
        } catch {
            close()
            return String(localized: "The sound did not start.")
        }
        state = .starting
        guardian = Task { [weak self] in
            while !Task.isCancelled {
                self?.look()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        return nil
    }

    func stop() {
        turn += 1
        close()
    }

    private func close() {
        guardian?.cancel()
        stopTone()
        running?.handset.stop()
        running?.link.close()
        release()
        (guardian, running, paused, broken, muted, speaker, state) = (nil, nil, false, false, false, false, .off)
    }

    /// Other apps may make sound again.
    private func release() {
        if active { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
        active = false
    }

    /// The Mac hangs up itself when it does not hear this iPhone for three minutes. After four minutes of silence there is certainly nobody left.
    private func look() {
        guard let running else { return }
        let heard = running.link.lastHeard
        if running.link.ended || Date.now > (heard ?? running.since) + 240 {
            stop()
            ended?()
            return
        }
        if paused {
            // iOS does not always say when it is allowed again. With the app in view it therefore tries itself, and during a phone call that simply fails.
            if state != .stuttering { state = .stuttering }
            if UIApplication.shared.applicationState == .active, Date.now > tried + 3 { resume() }
            return
        }
        let new = heard.map { Date.now < $0 + 3 ? AudioState.good : .stuttering } ?? (Date.now < running.since + 5 ? .starting : .stuttering)
        if new != state { state = new }
    }

    // MARK: - iOS

    private func prepare() throws {
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
        active = true
        try session.setActive(true)
    }

    private func start() throws {
        try prepare()
        try running?.handset.start()
        paused = false
        chooseSpeaker()
    }

    /// Goes on after an interruption. If that fails because the app is not in view, it goes on as soon as you open it.
    private func resume() {
        guard running != nil else { return }
        tried = .now
        if broken { return again() }
        do { try start() } catch { paused = true }
    }

    private func interrupted(_ began: Bool) {
        guard let running else { return }
        if began {
            running.handset.stop()
            (paused, tried) = (true, .now)
        } else {
            resume()
        }
    }

    /// Earbuds in or out. Put them in and you hear the agent there, also when the speaker was on.
    private func otherDevice(_ reason: AVAudioSession.RouteChangeReason?) {
        guard !paused, let reason, [.newDeviceAvailable, .oldDeviceUnavailable].contains(reason) else { return }
        if reason == .newDeviceAvailable { speaker = false }
        resume()
    }

    /// Rare: iOS restarted its own sound. Then the old parts are worth nothing.
    private func again() {
        guard let old = running else { return }
        guard let handset = try? Handset(old.link) else {
            (paused, tried, broken) = (true, .now, true)
            return
        }
        broken = false
        running = (old.route, old.link, handset, old.since)
        resume()
    }

    /// At your ear the screen goes off, so your cheek touches nothing. On the speaker or with earbuds it does not.
    private func chooseSpeaker() {
        guard running != nil || tone != nil else {
            UIDevice.current.isProximityMonitoringEnabled = false
            return
        }
        try? session.overrideOutputAudioPort(speaker ? .speaker : .none)
        UIDevice.current.isProximityMonitoringEnabled = session.currentRoute.outputs.contains { $0.portType == .builtInReceiver }
    }
}
