import PhoneCore
import PhoneUI
import SwiftUI
import UIKit

@main
struct RingpaneApp: App {
    @State private var phone = Phone(store: Keychain(), audio: PhoneAudio())

    var body: some Scene { WindowGroup { Root(phone: phone) } }
}

/// Picks the screen. Only looks at the Mac while the app is in view.
struct Root: View {
    let phone: Phone
    @AppStorage("theme") private var theme = Theme.dark
    @Environment(\.scenePhase) private var phase
    @State private var settings = false
    @State private var call = false
    @State private var background: BackgroundTime?

    var body: some View {
        Group {
            if phone.pairing == nil {
                PairScreen(phone, device: UIDevice.current.name)
            } else {
                PhoneBookScreen(phone, toSettings: { settings = true }, toCall: { call = true })
            }
        }
        .covered(phase != .active)
        .fullScreenCover(isPresented: $call) { CallScreen(phone) { call = false }.covered(phase != .active) }
        .sheet(isPresented: $settings) { SettingsScreen(phone, theme: $theme, version: version) { settings = false }.covered(phase != .active).preferredColorScheme(theme.scheme) }
        .preferredColorScheme(theme.scheme)
        .onChange(of: phone.call) { old, new in
            if new == .none { call = false } else if old == .none { call = true }
            if case .connecting = new { stayAwake(true) } else { stayAwake(new == .hangingUp) }
        }
        .onChange(of: phone.pairing) { if phone.pairing == nil { settings = false } }
        .task(id: Looking(on: phase == .active, pairing: phone.pairing)) {
            guard phase == .active else { return }
            phone.readAgain()
            while !Task.isCancelled, phone.pairing != nil {
                await phone.refresh()
                try? await Task.sleep(for: .seconds(phone.call == .none ? 6 : 2))
            }
        }
    }

    /// Waking up a sleeping agent takes up to a minute, and many iPhones lock earlier than that.
    private func stayAwake(_ on: Bool) {
        UIApplication.shared.isIdleTimerDisabled = on
        background?.done()
        background = on ? BackgroundTime() : nil
    }

    private struct Looking: Equatable {
        let on: Bool
        let pairing: Pairing?
    }

    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
}

/// Asks iOS for half a minute more when you leave the app while it is connecting.
@MainActor private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() { id = UIApplication.shared.beginBackgroundTask { [weak self] in MainActor.assumeIsolated { self?.done() } } }

    func done() {
        if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
        id = .invalid
    }
}
