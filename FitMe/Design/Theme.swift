import SwiftUI
import UIKit

/// Design tokens. Every screen reads colours, type, spacing and radii from here,
/// so the visual style from the design system (Figma) can be swapped in one place.
/// Values are taken from the clickable prototype for now.
enum Theme {
    enum Palette {
        static let background = Color(light: 0xF6F7FB, dark: 0x0E1120)
        static let card = Color(light: 0xFFFFFF, dark: 0x171B2E)
        static let ink = Color(light: 0x10131F, dark: 0xEEF0FA)
        static let mute = Color(light: 0x555C73, dark: 0xA3A9C2)
        static let line = Color(light: 0xE2E5EF, dark: 0x262B44)
        static let accent = Color(light: 0x2442D6, dark: 0x8197FF)
        static let onAccent = Color(light: 0xFFFFFF, dark: 0x0B0E1C)
        static let accentSoft = Color(light: 0xE8ECFD, dark: 0x1D2547)
        /// Highlights: other sports, below-target sets, finish.
        static let hot = Color(light: 0xE2461F, dark: 0xFF7A57)
        static let hotSoft = Color(light: 0xFFF0EB, dark: 0x3A1D16)
    }

    enum Typography {
        static let largeTitle = Font.system(size: 32, weight: .bold, design: .default)
        static let title = Font.system(size: 26, weight: .bold)
        static let heading = Font.system(size: 19, weight: .semibold)
        static let body = Font.system(size: 16)
        static let bodyStrong = Font.system(size: 16, weight: .semibold)
        static let caption = Font.system(size: 13, weight: .medium)
        static let numeric = Font.system(size: 22, weight: .bold).monospacedDigit()
    }

    enum Spacing {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 28
    }

    enum Radius {
        static let card: CGFloat = 20
        static let control: CGFloat = 14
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
    var tint: Color = Theme.Palette.accentSoft
    var foreground: Color = Theme.Palette.accent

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
