import PhoneCore
import SwiftUI

/// During a call: with whom, how long, transfer and hang up. Always dark, like the call screen of the iPhone itself.
public struct CallScreen: View {
    let phone: Phone
    let minimise: () -> Void

    public init(_ phone: Phone, minimise: @escaping () -> Void = {}) { (self.phone, self.minimise) = (phone, minimise) }

    public var body: some View {
        GeometryReader { area in
            ScrollView {
                VStack(spacing: 0) {
                    HStack {
                        Button(T("To the phone book"), systemImage: "chevron.down", action: minimise)
                            .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 20, weight: .semibold)).foregroundStyle(Style.soft).frame(width: 44, height: 44).contentShape(.rect)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    Spacer(minLength: 8)
                    middle
                    Spacer(minLength: 8)
                    VStack(spacing: 14) {
                        if let notice = phone.notice { Notice(symbol: "exclamationmark.circle", text: notice, close: phone.closeNotice) }
                        if let trouble = phone.trouble, phone.notice?.contains(trouble.text) != true { Notice(symbol: "wifi.slash", text: trouble.text) }
                        if openQuestion { Notice(symbol: "questionmark.bubble", text: T("There is an open question. Answer it on screen, not on the phone."), colour: Style.gold) }
                        if connected, phone.audio.state == .off { continueHere }
                        if phone.audio.state != .off { controls }
                        transfer
                    }
                    .padding(.horizontal, 20)
                }
                .frame(minHeight: area.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        // The button is fixed at the bottom. Also with large letters and a few notices you must be able to hang up.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            hangUp.padding(.horizontal, 20).padding(.vertical, 16)
                .background { LinearGradient(stops: [.init(color: Style.night.opacity(0), location: 0), .init(color: Style.night, location: 0.3)], startPoint: .top, endPoint: .bottom).ignoresSafeArea() }
        }
        .background { LinearGradient(colors: [Style.navyLight, Style.navy, Style.night], startPoint: .top, endPoint: .bottom).ignoresSafeArea() }
        .environment(\.colorScheme, .dark)
    }

    private var agent: Agent? { phone.ringing ?? phone.call.agent }
    private var connected: Bool { if case .connected = phone.call { phone.ringing == nil } else { false } }
    private var openQuestion: Bool { phone.book?.agents.first { $0.id == agent?.id }?.state == .waiting }

    private var middle: some View {
        VStack(spacing: 18) {
            ZStack {
                Ripples(moving: !connected)
                if let agent { Portrait(agent: agent, size: 116) } else { Logo(80) }
            }
            .frame(height: 250)
            Text(agent?.name ?? (phone.call == .hangingUp ? T("Hang up") : T("Your agent"))).heading(38).foregroundStyle(Style.ink).multilineTextAlignment(.center).minimumScaleFactor(0.6).lineLimit(2)
            state.body(17).foregroundStyle(Style.soft).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 20)
    }

    @ViewBuilder private var state: some View {
        switch phone.call {
        case _ where phone.ringing != nil: Text(agent?.state == .asleep ? T("Waking up, that takes up to a minute") : T("Ringing…"))
        case .connected(_, let since):
            VStack(spacing: 4) {
                Text(since, style: .timer).monospacedDigit().foregroundStyle(Style.gold)
                switch phone.audio.state {
                case .starting: Text(T("The sound is starting")).body(14, 420, .footnote)
                case .stuttering: Text(T("The Mac cannot be heard for a moment. Still trying.")).body(14, 420, .footnote)
                case .off, .good: EmptyView()
                }
            }
        case .connecting: EmptyView()
        case .hangingUp: Text(T("The Mac hangs up and closes the line"))
        case .uncertain: Text(T("It is not certain that the call ended. Tap Hang up again."))
        case .none: Text(T("The call is over"))
        }
    }

    private var controls: some View {
        HStack(spacing: 44) {
            RoundButton(name: T("Mute"), symbol: "mic.slash.fill", on: phone.audio.muted) { phone.audio.muted.toggle() }
            RoundButton(name: T("Speaker"), symbol: "speaker.wave.2.fill", on: phone.audio.speaker) { phone.audio.speaker.toggle() }
        }
        .padding(.bottom, 6)
    }

    private var continueHere: some View {
        Button { Task { await phone.pickUpSound() } } label: { Label(T("Continue here"), systemImage: "waveform") }.buttonStyle(GoldButton())
    }

    @ViewBuilder private var transfer: some View {
        let others = (phone.book?.agents ?? []).filter { $0.id != agent?.id && $0.state != .waiting }
        if connected, !others.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(T("Transfer me to")).body(15, 600, .subheadline).foregroundStyle(Style.soft)
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(others) { other in
                            Button { Task { await phone.call(other) } } label: {
                                Text(other.name).body(16, 600).foregroundStyle(Style.ink).padding(.horizontal, 18).frame(minHeight: 44)
                                    .background(Style.surface, in: Capsule(style: .circular)).overlay { Capsule(style: .circular).strokeBorder(Style.edge) }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(T("Transfer me to \(other.name)"))
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()       // the row runs to the edge of the screen
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var hangUp: some View {
        Button { Task { await phone.hangUp() } } label: {
            Label(T("Hang up"), systemImage: "phone.down.fill").body(18, 720).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 58).background(Style.hangUp, in: Capsule(style: .circular))
        }
        .buttonStyle(.plain)
        .disabled(phone.call == .hangingUp)
        .opacity(phone.call == .hangingUp ? 0.5 : 1)
    }
}

/// Like the buttons in a normal phone call: white when it is on.
private struct RoundButton: View {
    let name: String, symbol: String, on: Bool
    let act: () -> Void

    var body: some View {
        Button(action: act) {
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 25, weight: .semibold)).foregroundStyle(on ? Style.night : Style.ink).frame(width: 68, height: 68)
                    .background(on ? Style.ink : Style.surface, in: Circle()).overlay { Circle().strokeBorder(on ? .clear : Style.edge) }
                Text(name).body(13, 520, .footnote).foregroundStyle(Style.soft)
            }
            .frame(minWidth: 96).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isToggle, .isSelected] : .isToggle)
    }
}

/// The waves around the portrait. They only move while it rings, and not when somebody asked for less motion.
private struct Ripples: View {
    let moving: Bool
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving || calm)) { t in
            let phase = moving && !calm ? t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) / 2 : 0
            ZStack {
                ForEach(0 ..< 3) { i in
                    let distance = (Double(i) + phase) / 3
                    Circle().strokeBorder(Style.gold.opacity(0.55 * (1 - distance)), lineWidth: 1.5).frame(width: 140 + 110 * distance)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
