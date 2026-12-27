import PhoneCore
import SwiftUI

/// The first screen: who waits for you, and who you can call.
public struct PhoneBookScreen: View {
    let phone: Phone
    let toSettings: () -> Void
    let toCall: () -> Void

    public init(_ phone: Phone, toSettings: @escaping () -> Void = {}, toCall: @escaping () -> Void = {}) { (self.phone, self.toSettings, self.toCall) = (phone, toSettings, toCall) }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { time in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    top
                    if let trouble = phone.trouble, phone.notice?.contains(trouble.text) != true { Notice(symbol: "wifi.slash", text: trouble.text) }
                    if let notice = phone.notice { Notice(symbol: "exclamationmark.circle", text: notice, close: phone.closeNotice) }
                    if let book = phone.book { list(book, time.date) } else if phone.trouble == nil { loading }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .refreshable { await phone.refresh() }
        }
        .background { Backdrop() }
        .safeAreaInset(edge: .bottom) { if phone.call != .none { CallBar(phone: phone, open: toCall) } }
    }

    private var top: some View {
        HStack(spacing: 12) {
            Logo(34, colour: Style.accent)
            Text(T("Call")).heading(34).foregroundStyle(Style.ink).accessibilityAddTraits(.isHeader)
            Spacer()
            Button(T("Settings"), systemImage: "gearshape", action: toSettings)
                .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 20)).foregroundStyle(Style.soft).frame(width: 44, height: 44).contentShape(.rect)
        }
        .padding(.top, 8)
    }

    private var loading: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(T("Looking who is running on your Mac")).body(15).foregroundStyle(Style.soft)
        }
        .frame(maxWidth: .infinity, minHeight: 160)
    }

    @ViewBuilder private func list(_ book: PhoneBook, _ now: Date) -> some View {
        let closed = phone.trouble != nil || phone.call != .none
        if !book.waiting.isEmpty {
            SectionTitle(T("Waiting for you"))
            ForEach(book.waiting) { WaitingCard(agent: $0, now: now) }
        }
        if !book.others.isEmpty {
            SectionTitle(T("Phone book"))
            VStack(spacing: 0) {
                ForEach(book.others) { agent in
                    if agent != book.others.first { Divider().overlay(Style.edge).padding(.leading, 74) }
                    AgentRow(agent: agent, now: now, closed: closed) { a in Task { await phone.call(a) } }
                }
            }
            .modifier(Card())
        }
        if book.agents.isEmpty { Notice(symbol: "person.crop.circle.badge.questionmark", text: T("There is nobody in the phone book of your Mac yet."), colour: Style.soft) }
    }
}

private struct WaitingCard: View {
    let agent: Agent
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Portrait(agent: agent, size: 54)
                VStack(alignment: .leading, spacing: 2) {
                    Text(agent.name).heading(23, .title2).foregroundStyle(Style.ink)
                    Text(agent.words(at: now)).body(15, 600).foregroundStyle(Style.alert)
                }
            }
            // An agent with an open question does not pick up: typing at that moment could answer the question without you seeing it.
            Text(T("There is an open question. Answer it on your Mac or in the Claude app, then you can call."))
                .body(14, 420, .footnote).foregroundStyle(Style.soft).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(Card(edge: Style.accent.opacity(0.6)))
    }
}

private struct AgentRow: View {
    let agent: Agent
    let now: Date
    let closed: Bool
    let call: (Agent) -> Void

    var body: some View {
        Button { call(agent) } label: {
            HStack(spacing: 14) {
                Portrait(agent: agent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.name).body(18, 600).foregroundStyle(Style.ink)
                    Text(agent.words(at: now)).body(14, 420, .footnote).foregroundStyle(Style.soft)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "phone.fill").font(.system(size: 18)).foregroundStyle(closed ? Style.soft.opacity(0.5) : Style.accent).frame(width: 44, height: 44)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(closed)
        .accessibilityLabel(T("Call \(agent.name), \(agent.words(at: now))"))
    }
}

/// As long as there is a call, it is at the bottom of the phone book.
private struct CallBar: View {
    let phone: Phone
    let open: () -> Void

    private var text: String {
        if let who = phone.ringing { return T("Calling \(who.name)…") }
        return switch phone.call {
        case .connected(let agent, _): T("On a call with \(agent.name)")
        case .hangingUp: T("Hanging up…")
        case .uncertain: T("Not certain it hung up")
        case .none, .connecting: ""
        }
    }

    var body: some View {
        Button(action: open) {
            HStack {
                Image(systemName: "phone.connection.fill")
                Text(text).body(16, 600)
                Spacer()
                Text(T("Show")).body(16, 720)
            }
            .foregroundStyle(Style.night)
            .padding(.horizontal, 20)
            .frame(minHeight: 54)
            .background(Style.gold, in: Capsule(style: .circular))
            .padding(.horizontal, 16)
        }
        .buttonStyle(.plain)
    }
}
