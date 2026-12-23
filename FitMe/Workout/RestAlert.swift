import AudioToolbox
import UIKit
import UserNotifications

/// Says when rest is over. On the workout screen it is a sound and a buzz; anywhere else, with the
/// phone locked or in another app, it is a notification scheduled when the rest starts.
@MainActor
final class RestAlert: NSObject, UNUserNotificationCenterDelegate {
    static let shared = RestAlert()
    private static let id = "workout.rest"

    /// The workout screen is showing, so it alerts by itself and the banner stays away.
    var workoutOnScreen = false
    /// The rest the latest schedule was for, so a cancelled one isn't added after the permission prompt.
    private var current: UUID?

    static var isOn: Bool { UserDefaults.standard.object(forKey: WorkoutPrefs.restAlertKey) as? Bool ?? true }

    func register() { UNUserNotificationCenter.current().delegate = self }

    /// Replaces any earlier rest alert. The first one asks for permission to notify.
    func schedule(at end: Date, next: String?) {
        cancel()
        guard Self.isOn else { return }
        let token = UUID()
        current = token
        Task {
            let center = UNUserNotificationCenter.current()
            let allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            let wait = end.timeIntervalSinceNow
            guard allowed, current == token, wait > 0 else { return }
            let content = UNMutableNotificationContent()
            content.title = "Rest is over"
            if let next { content.body = next }
            content.sound = .default
            try? await center.add(UNNotificationRequest(
                identifier: Self.id, content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)))
            // Skipped while it was being added.
            if current != token && current == nil { center.removePendingNotificationRequests(withIdentifiers: [Self.id]) }
        }
    }

    func cancel() {
        current = nil
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.id])
        center.removeDeliveredNotifications(withIdentifiers: [Self.id])
    }

    /// The alert on the workout screen.
    func play() {
        guard Self.isOn else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        AudioServicesPlaySystemSound(1007)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        DispatchQueue.main.async { done(RestAlert.shared.workoutOnScreen ? [] : [.banner, .sound]) }
    }
}
