import PhoneCore
import SwiftUI

/// The first time: the address of the Mac and the code it shows.
public struct PairScreen: View {
    let phone: Phone
    let device: String
    @State private var address = ""
    @State private var code = ""

    public init(_ phone: Phone, device: String = "iPhone") { (self.phone, self.device) = (phone, device) }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Logo(84, colour: Style.accent).padding(.top, 48)
                Text(T("Pair your Mac")).heading(36).foregroundStyle(Style.ink).accessibilityAddTraits(.isHeader)
                Text(T("Run ringpane pair on your Mac, in a normal terminal window. You get a code that is valid for five minutes."))
                    .body(16).foregroundStyle(Style.soft).fixedSize(horizontal: false, vertical: true)
                if let notice = phone.notice { Notice(symbol: "exclamationmark.circle", text: notice, close: phone.closeNotice) }
                Field(name: T("Address of your Mac"), example: "mac.yourname.ts.net:8443", value: $address, isCode: false)
                Field(name: T("Code"), example: "ABCD-EFGH-2345-6789", value: $code, isCode: true)
                Button { Task { await phone.pair(address: address, code: code, name: device) } } label: {
                    if phone.isPairing { ProgressView().tint(Style.night) } else { Text(T("Pair")) }
                }
                .buttonStyle(GoldButton())
                .disabled(phone.isPairing || address.isEmpty || code.count < 16)
                Text(T("The iPhone only talks to your own Mac, through Tailscale. The key stays in the keychain of this device."))
                    .body(14, 420, .footnote).foregroundStyle(Style.soft).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        .background { Backdrop() }
    }
}

private struct Field: View {
    let name: String
    let example: String
    @Binding var value: String
    let isCode: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).body(15, 600, .subheadline).foregroundStyle(Style.ink)
            TextField(name, text: $value, prompt: Text(example).foregroundStyle(Style.soft.opacity(0.6)))
                .textFieldStyle(.plain)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(Style.ink)
                .autocorrectionDisabled()
            #if os(iOS)
                .keyboardType(isCode ? .asciiCapable : .URL)
                .textInputAutocapitalization(isCode ? .characters : .never)
            #endif
                .padding(.horizontal, 16)
                .frame(minHeight: 52)
                .modifier(Card())
        }
    }
}

public struct SettingsScreen: View {
    let phone: Phone
    let version: String
    let done: () -> Void
    @Binding var theme: Theme
    @State private var sure = false

    public init(_ phone: Phone, theme: Binding<Theme>, version: String, done: @escaping () -> Void = {}) { (self.phone, _theme, self.version, self.done) = (phone, theme, version, done) }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(T("Settings")).heading(34).foregroundStyle(Style.ink).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(T("Done"), action: done).buttonStyle(.plain).body(17, 720).foregroundStyle(Style.accent).frame(minWidth: 44, minHeight: 44)
                }
                .padding(.top, 12)
                if let notice = phone.notice { Notice(symbol: "exclamationmark.circle", text: notice, close: phone.closeNotice) }
                SectionTitle(T("Appearance"))
                Picker(T("Appearance"), selection: $theme) { ForEach(Theme.allCases) { Text($0.name).tag($0) } }.pickerStyle(.segmented).labelsHidden()
                SectionTitle(T("Your Mac"))
                VStack(spacing: 0) {
                    Row(T("Address"), phone.pairing?.shown ?? T("not paired"))
                    Divider().overlay(Style.edge)
                    Row(T("Connection"), phone.trouble == nil ? T("works") : T("no connection"))
                }
                .modifier(Card())
                Button(T("Unpair this iPhone"), role: .destructive) { sure = true }
                    .buttonStyle(.plain).body(17, 600).foregroundStyle(Style.alert).frame(maxWidth: .infinity, minHeight: 50).modifier(Card())
                    .confirmationDialog(T("Unpair?"), isPresented: $sure, titleVisibility: .visible) {
                        Button(T("Unpair"), role: .destructive) { Task { await phone.unpair() } }
                    } message: { Text(T("You can no longer call until you enter a new code.")) }
                Text(T("Version \(version)")).body(14, 420, .footnote).foregroundStyle(Style.soft).frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
        }
        .background { Backdrop() }
    }
}

private struct Row: View {
    let name: String
    let value: String
    init(_ name: String, _ value: String) { (self.name, self.value) = (name, value) }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).body(16).foregroundStyle(Style.ink)
            Spacer(minLength: 16)
            Text(value).body(15).foregroundStyle(Style.soft).multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 50)
        .accessibilityElement(children: .combine)
    }
}
