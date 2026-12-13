import Foundation

/// The app's "now". In debug builds Settings > Developer can move it forward by whole days, to
/// see a week end, the weekly review and next week's plan without waiting.
enum AppClock {
    static let offsetKey = "debug.dayOffset"

    /// Days added to the real time (debug builds only; always 0 in release).
    static var offsetDays: Int {
        #if DEBUG
        UserDefaults.standard.integer(forKey: offsetKey)
        #else
        0
        #endif
    }

    static var now: Date {
        let real = Date()
        let days = offsetDays
        return days == 0 ? real : real.addingTimeInterval(Double(days) * 86_400)
    }
}
