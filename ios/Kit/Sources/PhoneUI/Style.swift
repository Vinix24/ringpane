import CoreText
import PhoneCore
import SwiftUI

#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// A text in the language of the iPhone. The translations are in Resources.
func T(_ text: String.LocalizationValue) -> String { String(localized: text, bundle: .module) }

/// The colours and letters: navy with gold. This is the only place with values.
public enum Style {
    public static let ground = colour(0xf5f2e9, 0x040817)
    static let surface = colour(0xfffdf8, 0x0f1b40)
    static let edge = colour(0x0a2463, 0x96b4ff, 0.14, 0.18)
    static let ink = colour(0x0b1b45, 0xf2f5f9)
    static let soft = colour(0x43507a, 0xb6c0d2)
    static let accent = colour(0x8a5a00, 0xfec03a)      // gold as a letter. Darker on the light theme, otherwise it is not readable
    static let alert = colour(0xb93d0b, 0xfda55f)
    static let busy = colour(0x2c6fd6, 0x7db9f8)
    static let hangUp = Color(hex: 0xc8321f)
    public static let gold = Color(hex: 0xfec03a)
    static let night = Color(hex: 0x040817)
    static let navy = Color(hex: 0x0c1738)
    static let navyLight = Color(hex: 0x1b2f6b)

    private static func colour(_ light: Int, _ dark: Int, _ lightOpacity: Double = 1, _ darkOpacity: Double = 1) -> Color {
        #if canImport(UIKit)
        Color(uiColor: UIColor { UIColor(Color(hex: $0.userInterfaceStyle == .dark ? dark : light, $0.userInterfaceStyle == .dark ? darkOpacity : lightOpacity)) })
        #else
        Color(nsColor: NSColor(name: nil) { let d = $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua; return NSColor(Color(hex: d ? dark : light, d ? darkOpacity : lightOpacity)) })
        #endif
    }

    // The letters are inside the app. Nothing is installed on the iPhone.
    static func font(_ file: String, _ size: CGFloat, _ weight: Double?) -> Font {
        guard let base = descriptors[file] else { return .system(size: size, design: weight == nil ? .serif : .default) }
        let axis = weight.map { [kCTFontVariationAttribute: [0x77676874: $0]] as CFDictionary }       // the axis `wght`
        return Font(CTFontCreateWithFontDescriptor(axis.map { CTFontDescriptorCreateCopyWithAttributes(base, $0) } ?? base, size, nil))
    }

    nonisolated(unsafe) private static let descriptors: [String: CTFontDescriptor] = ["Fraunces", "SNPro"].reduce(into: [:]) { out, name in
        guard let url = Bundle.module.url(forResource: name, withExtension: "ttf") else { return }
        out[name] = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first
    }
}

/// A letter that grows with the text size somebody picks on their iPhone.
private struct Letter: ViewModifier {
    @ScaledMetric private var size: CGFloat
    let file: String
    let weight: Double?

    init(_ file: String, _ size: CGFloat, _ weight: Double?, _ with: Font.TextStyle) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: with)
        (self.file, self.weight) = (file, weight)
    }

    func body(content: Content) -> some View { content.font(Style.font(file, size, weight)) }
}

extension View {
    func heading(_ size: CGFloat, _ with: Font.TextStyle = .largeTitle) -> some View { modifier(Letter("Fraunces", size, nil, with)) }
    /// Weight 420 is regular, 600 semibold and 720 bold.
    func body(_ size: CGFloat = 16, _ weight: Double = 420, _ with: Font.TextStyle = .body) -> some View { modifier(Letter("SNPro", size, weight, with)) }
}

extension Color {
    init(hex: Int, _ opacity: Double = 1) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, opacity: opacity)
    }
}

/// Light, dark or whatever the iPhone does.
public enum Theme: String, CaseIterable, Identifiable {
    case system, light, dark

    public var id: Self { self }
    var name: String {
        switch self {
        case .system: T("System")
        case .light: T("Light")
        case .dark: T("Dark")
        }
    }
    public var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

// MARK: - The logo

/// A terminal window whose corner turns into ringing waves.
struct Pane: Shape {
    func path(in r: CGRect) -> Path {
        let (w, h, corner) = (r.width, r.height, r.width * 0.16)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * w, y: r.minY + y * h) }
        var path = Path()
        // The top right of the window stays open. That is where the waves start.
        path.move(to: p(0.54, 0.20))
        path.addLine(to: CGPoint(x: r.minX + corner, y: r.minY + 0.20 * h))
        path.addArc(tangent1End: p(0, 0.20), tangent2End: p(0, 1), radius: corner)
        path.addArc(tangent1End: p(0, 1), tangent2End: p(0.82, 1), radius: corner)
        path.addArc(tangent1End: p(0.82, 1), tangent2End: p(0.82, 0.42), radius: corner)
        path.addLine(to: p(0.82, 0.48))
        // The prompt.
        path.move(to: p(0.17, 0.47))
        path.addLine(to: p(0.33, 0.62))
        path.addLine(to: p(0.17, 0.77))
        path.move(to: p(0.42, 0.79))
        path.addLine(to: p(0.60, 0.79))
        return path
    }
}

struct Waves: Shape {
    func path(in r: CGRect) -> Path {
        let centre = CGPoint(x: r.minX + 0.70 * r.width, y: r.minY + 0.32 * r.height)
        var path = Path()
        for radius in [0.15, 0.27] {
            path.move(to: CGPoint(x: centre.x + radius * r.width * cos(-1.75), y: centre.y + radius * r.width * sin(-1.75)))
            path.addArc(center: centre, radius: radius * r.width, startAngle: .radians(-1.75), endAngle: .radians(0.18), clockwise: false)
        }
        return path
    }
}

public struct Logo: View {
    let size: CGFloat
    let colour: Color

    public init(_ size: CGFloat, colour: Color = Style.gold) { (self.size, self.colour) = (size, colour) }

    public var body: some View {
        let line = StrokeStyle(lineWidth: size * 0.075, lineCap: .round, lineJoin: .round)
        ZStack {
            Pane().stroke(colour, style: line)
            Waves().stroke(colour, style: line)
            Circle().fill(colour).frame(width: size * 0.1, height: size * 0.1).position(x: size * 0.70, y: size * 0.32)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Small parts

/// Ringing waves from a corner, very soft behind the screen.
struct Backdrop: View {
    @Environment(\.colorScheme) private var theme

    var body: some View {
        Style.ground
            .overlay(alignment: .topTrailing) {
                ZStack {
                    ForEach(1 ..< 6) { i in
                        Circle().strokeBorder(Style.accent.opacity((theme == .dark ? 0.16 : 0.13) / Double(i).squareRoot()), lineWidth: 1).frame(width: CGFloat(i) * 130, height: CGFloat(i) * 130)
                    }
                }
                .frame(width: 0, height: 0)
                .offset(x: -24, y: 30)
            }
            .clipped()
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// The first letter of an agent in a ring. The ring says what the agent is doing, and so does the word next to it.
struct Portrait: View {
    let agent: Agent
    var size: CGFloat = 46

    var body: some View {
        Text(agent.name.prefix(1))
            .font(Style.font("Fraunces", size * 0.44, nil))
            .foregroundStyle(Style.gold)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [Style.navyLight, Style.navy], startPoint: .top, endPoint: .bottom), in: .circle)
            .overlay { Circle().strokeBorder(ring, style: StrokeStyle(lineWidth: size * 0.045, dash: agent.state == .asleep ? [3, 3] : [])) }
            .accessibilityHidden(true)
    }

    private var ring: Color {
        switch agent.state {
        case .waiting: Style.gold
        case .busy: Style.busy
        default: Style.soft.opacity(0.45)
        }
    }
}

extension Agent {
    /// What is under the name, in plain words.
    func words(at now: Date) -> String {
        let time = duration(at: now)
        return switch state {
        case .waiting: time.isEmpty ? T("waits for you") : T("has been waiting for \(time)")
        case .busy: T("busy")
        case .idle: time.isEmpty ? T("awake") : T("awake, quiet for \(time)")
        case .asleep: T("asleep, calling wakes it up")
        case .unknown: T("not visible what it is doing")
        }
    }

    func duration(at now: Date) -> String {
        guard let since else { return "" }
        let min = Int(now.timeIntervalSince(since) / 60)
        return min < 1 ? "" : min < 60 ? T("\(min) min") : min < 2880 ? T("\(min / 60) h") : T("\(min / 1440) days")
    }
}

struct Card: ViewModifier {
    var edge = Style.edge
    func body(content: Content) -> some View {
        content.background(Style.surface, in: .rect(cornerRadius: 20)).overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(edge, lineWidth: 1) }
    }
}

struct GoldButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .body(17, 720)
            .foregroundStyle(Style.night)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Style.gold.opacity(configuration.isPressed ? 0.75 : 1), in: Capsule(style: .circular))
            .opacity(enabled ? 1 : 0.45)
    }
}

extension View {
    /// Covers the screen. iOS keeps a picture of the last screen for the app switcher, and names or codes do not belong there.
    public func covered(_ on: Bool) -> some View {
        overlay {
            if on {
                ZStack {
                    Backdrop()
                    Logo(84, colour: Style.accent)
                }
                .ignoresSafeArea()
            }
        }
    }
}

struct Notice: View {
    let symbol: String
    let text: String
    var colour = Style.alert
    var close: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(colour).accessibilityHidden(true)
            Text(text).body(15).foregroundStyle(Style.ink).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            if let close {
                Button(T("Close"), systemImage: "xmark", action: close).labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Style.soft).frame(width: 44, height: 44).contentShape(.rect).padding(.vertical, -10)
            }
        }
        .padding(14)
        .modifier(Card(edge: colour.opacity(0.45)))
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).body(15, 600, .subheadline).foregroundStyle(Style.soft).padding(.top, 4).padding(.bottom, -8).accessibilityAddTraits(.isHeader)
    }
}
