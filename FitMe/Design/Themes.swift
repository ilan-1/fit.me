import SwiftUI

/// Light, dark or follow the system. Chosen in Settings → Appearance.
enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
    static let storageKey = "appearance.mode"
}

/// A colour theme. Every theme keeps the Mono Lab structure (paper, ink, one signal colour
/// for live actions); only the hues change. Chosen in Settings → Appearance.
enum AppTheme: String, CaseIterable, Identifiable {
    case monoLab, graphite, forest, ocean
    var id: String { rawValue }
    static let storageKey = "appearance.theme"

    var name: String {
        switch self {
        case .monoLab: "Mono Lab"
        case .graphite: "Graphite"
        case .forest: "Forest"
        case .ocean: "Ocean"
        }
    }

    var blurb: String {
        switch self {
        case .monoLab: "Paper, black and signal orange"
        case .graphite: "Cool grey with electric blue"
        case .forest: "Warm paper with deep green"
        case .ocean: "Sea mist with teal"
        }
    }

    /// The theme the user picked, read on every colour lookup so a change shows at the next redraw.
    static var current: AppTheme {
        UserDefaults.standard.string(forKey: storageKey).flatMap(AppTheme.init(rawValue:)) ?? .monoLab
    }

    struct Swatch {
        // Each pair is (light, dark) as 0xRRGGBB.
        var background: (UInt32, UInt32)
        var card: (UInt32, UInt32)
        var sunken: (UInt32, UInt32)
        var ink: (UInt32, UInt32)
        var mute: (UInt32, UInt32)
        var line: (UInt32, UInt32)
        var signal: (UInt32, UInt32)
        var onSignal: (UInt32, UInt32)
        var signalSoft: (UInt32, UInt32)
        var signalText: (UInt32, UInt32)
    }

    var swatch: Swatch {
        switch self {
        case .monoLab:
            Swatch(background: (0xFAFAF7, 0x0B0B0A), card: (0xFFFFFF, 0x161615), sunken: (0xECECE7, 0x242422),
                   ink: (0x0A0A0A, 0xFAFAF7), mute: (0x6B6B66, 0xA3A39D), line: (0xE5E5E0, 0x2A2A28),
                   signal: (0xFF4F00, 0xFF6A2B), onSignal: (0xFFFFFF, 0x0A0A0A),
                   signalSoft: (0xFFF0E8, 0x2A1508), signalText: (0xC73E00, 0xFF6A2B))
        case .graphite:
            Swatch(background: (0xF4F5F7, 0x0D0E11), card: (0xFFFFFF, 0x17191D), sunken: (0xE6E8EC, 0x24272D),
                   ink: (0x111318, 0xF2F4F7), mute: (0x63676F, 0x9CA1AB), line: (0xDDE0E5, 0x2A2D33),
                   signal: (0x2F6BFF, 0x5B8CFF), onSignal: (0xFFFFFF, 0x0D0E11),
                   signalSoft: (0xE8EFFF, 0x111C33), signalText: (0x1F52D6, 0x7FA4FF))
        case .forest:
            Swatch(background: (0xF6F5EF, 0x0C0F0C), card: (0xFFFFFC, 0x151A15), sunken: (0xE8E8DE, 0x222922),
                   ink: (0x14201A, 0xF1F3EC), mute: (0x5F6B62, 0x9DAA9F), line: (0xDEE0D4, 0x283028),
                   signal: (0x1E7A46, 0x3DBE74), onSignal: (0xFFFFFF, 0x0C0F0C),
                   signalSoft: (0xE5F2E9, 0x10231A), signalText: (0x17643A, 0x5BD18D))
        case .ocean:
            Swatch(background: (0xF3F7F8, 0x0A1014), card: (0xFFFFFF, 0x131B21), sunken: (0xE2EAED, 0x1F2A31),
                   ink: (0x0B1A24, 0xEEF5F8), mute: (0x5A6B75, 0x98AAB4), line: (0xD8E2E6, 0x25323A),
                   signal: (0x0A8F9C, 0x2CC4D1), onSignal: (0xFFFFFF, 0x0A1014),
                   signalSoft: (0xE0F3F4, 0x0D2629), signalText: (0x07707A, 0x4FD5E0))
        }
    }
}

extension Color {
    /// A colour that follows light and dark mode and the current theme.
    init(_ pick: @escaping (AppTheme.Swatch) -> (UInt32, UInt32)) {
        self.init(uiColor: UIColor { traits in
            let pair = pick(AppTheme.current.swatch)
            return UIColor(hex: traits.userInterfaceStyle == .dark ? pair.1 : pair.0)
        })
    }
}
