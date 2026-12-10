import XCTest
@testable import FitMe

/// Every colour theme must stay readable in light and dark mode (WCAG contrast ratios).
final class ThemeTests: XCTestCase {
    private func luminance(_ hex: UInt32) -> Double {
        func channel(_ v: UInt32) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel((hex >> 16) & 0xFF) + 0.7152 * channel((hex >> 8) & 0xFF) + 0.0722 * channel(hex & 0xFF)
    }

    private func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let (l1, l2) = (luminance(a), luminance(b))
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    func testBodyTextIsReadableInEveryTheme() {
        for theme in AppTheme.allCases {
            let s = theme.swatch
            for (fg, bg, mode) in [(s.ink.0, s.background.0, "light"), (s.ink.1, s.background.1, "dark")] {
                XCTAssertGreaterThanOrEqual(contrast(fg, bg), 7, "\(theme.name) ink, \(mode)")
            }
            for (fg, bg, mode) in [(s.mute.0, s.card.0, "light"), (s.mute.1, s.card.1, "dark")] {
                XCTAssertGreaterThanOrEqual(contrast(fg, bg), 4.5, "\(theme.name) secondary text, \(mode)")
            }
        }
    }

    func testSignalButtonsAndTextAreReadable() {
        for theme in AppTheme.allCases {
            let s = theme.swatch
            for (fg, bg, mode) in [(s.onSignal.0, s.signal.0, "light"), (s.onSignal.1, s.signal.1, "dark")] {
                XCTAssertGreaterThanOrEqual(contrast(fg, bg), 3, "\(theme.name) signal button label, \(mode)")
            }
            for (fg, bg, mode) in [(s.signalText.0, s.signalSoft.0, "light"), (s.signalText.1, s.signalSoft.1, "dark")] {
                XCTAssertGreaterThanOrEqual(contrast(fg, bg), 4.5, "\(theme.name) signal text, \(mode)")
            }
        }
    }
}
