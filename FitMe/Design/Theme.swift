import CoreText
import SwiftUI
import UIKit

/// Design tokens: the "Mono Lab" style from the Fit.me Figma file
/// (https://www.figma.com/design/jQVyy5iE9TEyEo39LtwmZY). Every screen reads colours,
/// type, spacing and radii from here. Black is the primary action colour; signal
/// orange marks anything live (current set, other sports, finish, records).
enum Theme {
    enum Palette {
        // Figma: color/bg/canvas, bg/surface, text/primary, text/secondary, border/default.
        // Hues come from the theme picked in Settings (AppTheme); Mono Lab is the default.
        static var background: Color { Color { $0.background } }
        static var card: Color { Color { $0.card } }
        static var sunken: Color { Color { $0.sunken } }
        static var ink: Color { Color { $0.ink } }
        static var mute: Color { Color { $0.mute } }
        static var line: Color { Color { $0.line } }
        /// Primary actions and hero cards (Figma: bg/inverse). Ink on light, paper on dark.
        static var accent: Color { ink }
        static var onAccent: Color { Color { $0.background } }
        static var accentSoft: Color { sunken }
        /// The hero card (today's workout, a recap). Ink on light; a raised surface on dark,
        /// so dark mode never flashes a paper-white block.
        static var hero: Color { Color { ($0.ink.0, $0.sunken.1) } }
        static var onHero: Color { Color { ($0.background.0, $0.ink.1) } }
        /// Signal colour (Figma: accent/signal): live state only (start, log set, finish, records).
        static var signal: Color { Color { $0.signal } }
        static var onSignal: Color { Color { $0.onSignal } }
        static var signalSoft: Color { Color { $0.signalSoft } }
        /// Signal for small text, darker on light for contrast (Figma: text/accent).
        static var signalText: Color { Color { $0.signalText } }
        /// Highlights: other sports, below-target sets, finish. Same as signal.
        static var hot: Color { signal }
        static var hotSoft: Color { signalSoft }
        static let success = Color(light: 0x1F9D55, dark: 0x3DD68C)
        static let danger = Color(light: 0xD92D20, dark: 0xFF6B5E)
    }

    /// Space Grotesk for headlines, the system face (SF Pro) for text,
    /// JetBrains Mono for weights, reps and other numbers.
    enum Typography {
        static let largeTitle = Font.custom(FontName.display, size: 32, relativeTo: .largeTitle)
        static let title = Font.custom(FontName.display, size: 26, relativeTo: .title)
        static let heading = Font.custom(FontName.display, size: 20, relativeTo: .title3)
        static let body = Font.system(size: 16)
        static let bodyStrong = Font.system(size: 16, weight: .semibold)
        static let caption = Font.system(size: 13, weight: .medium)
        /// Uppercase label above a section: use with .textCase(.uppercase) and .tracking(1).
        static let overline = Font.system(size: 12, weight: .semibold)
        static let numeric = Font.custom(FontName.mono, size: 22, relativeTo: .title2)
        static let dataLarge = Font.custom(FontName.mono, size: 28, relativeTo: .title)
        static let dataHero = Font.custom(FontName.mono, size: 56, relativeTo: .largeTitle)
        static let data = Font.custom(FontName.mono, size: 15, relativeTo: .body)
        static let dataSmall = Font.custom(FontName.mono, size: 13, relativeTo: .footnote)
        /// Bold mono for the main number in a row, such as a set's "16 kg × 10".
        static let dataStrong = Font.custom(FontName.monoBold, size: 16, relativeTo: .body)
    }

    enum FontName {
        static let display = "SpaceGrotesk-Bold"
        static let mono = "JetBrainsMono-Medium"
        static let monoBold = "JetBrainsMono-Bold"
        static let files = ["SpaceGrotesk-Bold", "JetBrainsMono-Medium", "JetBrainsMono-Bold"]
    }

    /// Registers the bundled fonts so no Info.plist entry is needed. Call once at launch.
    static func registerFonts() {
        for name in FontName.files {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    enum Spacing {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
        static let xxxl: CGFloat = 32
    }

    enum Radius {
        static let card: CGFloat = 12
        static let control: CGFloat = 8
        static let sheet: CGFloat = 20
        static let pill: CGFloat = 999
    }

    /// Minimum hit target for anything tappable mid-workout.
    static let minTap: CGFloat = 44
}

extension Color {
    /// A colour that follows light and dark mode, from two 0xRRGGBB values.
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

// MARK: - Reusable styles

struct CardModifier: ViewModifier {
    var fill: Color = Theme.Palette.card
    var bordered = true
    var padding = Theme.Spacing.l

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay {
                if bordered {
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .strokeBorder(Theme.Palette.line)
                }
            }
    }
}

extension View {
    func card(padding: CGFloat = Theme.Spacing.l) -> some View { modifier(CardModifier(padding: padding)) }
    func heroCard() -> some View { modifier(CardModifier(fill: Theme.Palette.hero, bordered: false)) }
    func eyebrow() -> some View { font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute) }
    /// Uppercase section label, the Mono Lab overline.
    func overline() -> some View {
        font(Theme.Typography.overline).tracking(1).textCase(.uppercase).foregroundStyle(Theme.Palette.mute)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var tint: Color = Theme.Palette.accent
    var foreground: Color = Theme.Palette.onAccent

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Typography.bodyStrong)
            .frame(maxWidth: .infinity, minHeight: Theme.minTap + 6)
            .foregroundStyle(foreground)
            .background(tint, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

extension PrimaryButtonStyle {
    /// Orange button for live actions such as Start workout and Log set.
    static var signal: PrimaryButtonStyle { PrimaryButtonStyle(tint: Theme.Palette.signal, foreground: Theme.Palette.onSignal) }
}

struct GhostButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Typography.bodyStrong)
            .frame(maxWidth: .infinity, minHeight: Theme.minTap)
            .foregroundStyle(Theme.Palette.ink)
            .background(Theme.Palette.card, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).strokeBorder(Theme.Palette.line))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct Pill: View {
    let text: String
    var tint: Color = Theme.Palette.signalSoft
    var foreground: Color = Theme.Palette.signalText

    var body: some View {
        Text(text)
            .font(Theme.Typography.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .foregroundStyle(foreground)
            .background(tint, in: Capsule())
    }
}

/// Wraps a model for `sheet(item:)` and `fullScreenCover(item:)`, keyed by object identity.
struct Presented<Value: AnyObject>: Identifiable {
    let value: Value
    init(_ value: Value) { self.value = value }
    var id: ObjectIdentifier { ObjectIdentifier(value) }
}
