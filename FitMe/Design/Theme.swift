import CoreText
import SwiftUI
import UIKit

/// Design tokens: the "Mono Lab" style from the Fit.me Figma file
/// (https://www.figma.com/design/jQVyy5iE9TEyEo39LtwmZY). Every screen reads colours,
/// type, spacing and radii from here. Black is the primary action colour; signal
/// orange marks anything live (current set, other sports, finish, records).
enum Theme {
    enum Palette {
        // Figma: color/bg/canvas, bg/surface, text/primary, text/secondary, border/default
        static let background = Color(light: 0xFAFAF7, dark: 0x0B0B0A)
        static let card = Color(light: 0xFFFFFF, dark: 0x161615)
        static let sunken = Color(light: 0xECECE7, dark: 0x242422)
        static let ink = Color(light: 0x0A0A0A, dark: 0xFAFAF7)
        static let mute = Color(light: 0x6B6B66, dark: 0xA3A39D)
        static let line = Color(light: 0xE5E5E0, dark: 0x242422)
        /// Primary actions and hero cards (Figma: bg/inverse). Black on light, paper on dark.
        static let accent = Color(light: 0x0A0A0A, dark: 0xFAFAF7)
        static let onAccent = Color(light: 0xFAFAF7, dark: 0x0A0A0A)
        static let accentSoft = Color(light: 0xECECE7, dark: 0x242422)
        /// Signal orange (Figma: accent/signal): live state, current set, coach.
        static let signal = Color(light: 0xFF4F00, dark: 0xFF6A2B)
        static let onSignal = Color(light: 0xFFFFFF, dark: 0x0A0A0A)
        static let signalSoft = Color(light: 0xFFF0E8, dark: 0x2A1508)
        /// Orange for small text, darker on light for contrast (Figma: text/accent).
        static let signalText = Color(light: 0xC73E00, dark: 0xFF6A2B)
        /// Highlights: other sports, below-target sets, finish. Same as signal in Mono Lab.
        static let hot = signal
        static let hotSoft = signalSoft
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
        static let card: CGFloat = 20
        static let control: CGFloat = 12
        static let sheet: CGFloat = 28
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

    func body(content: Content) -> some View {
        content
            .padding(Theme.Spacing.l)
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
    func card() -> some View { modifier(CardModifier()) }
    func heroCard() -> some View { modifier(CardModifier(fill: Theme.Palette.accent, bordered: false)) }
    func eyebrow() -> some View { font(Theme.Typography.caption).foregroundStyle(Theme.Palette.mute) }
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
