import AudioToolbox
import AVFoundation
import Observation
import UIKit
import UserNotifications

/// Says when rest is over. With the app open it is a chime and three strong buzzes, plus a banner
/// when notifications are allowed. With the phone locked or in another app it is the notification
/// alone, scheduled when the rest starts.
@MainActor
@Observable
final class RestAlert: NSObject, UNUserNotificationCenterDelegate {
    static let shared = RestAlert()
    private static let id = "workout.rest"
    private static let chime = "RestOver"

    /// The user said no to notifications, so a locked phone stays silent. Shown where rest is.
    private(set) var isBlocked = false

    /// The workout screen is showing and sounds the alert itself, so the banner comes without sound.
    @ObservationIgnored var workoutOnScreen = false
    /// The rest the latest schedule was for, so a cancelled one isn't added after the permission prompt.
    @ObservationIgnored private var current: UUID?
    @ObservationIgnored private var player: AVAudioPlayer?

    static var isOn: Bool { UserDefaults.standard.object(forKey: WorkoutPrefs.restAlertKey) as? Bool ?? true }

    func register() { UNUserNotificationCenter.current().delegate = self }

    func refreshPermission() async {
        isBlocked = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    /// Schedules the notification for this rest. It replaces an earlier one with the same id, so
    /// nothing is removed first: a late removal could take the new one with it. The first rest asks
    /// for permission to notify.
    func schedule(at end: Date, next: String?) {
        guard Self.isOn else { return cancel() }
        let token = UUID()
        current = token
        Task {
            let center = UNUserNotificationCenter.current()
            let allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            await refreshPermission()
            let wait = end.timeIntervalSinceNow
            guard allowed, current == token, wait > 0 else { return }
            let content = UNMutableNotificationContent()
            content.title = "Rest is over"
            if let next { content.body = next }
            content.sound = UNNotificationSound(named: UNNotificationSoundName(Self.chime + ".wav"))
            try? await center.add(UNNotificationRequest(
                identifier: Self.id, content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)))
            // Skipped while it was being added.
            if current == nil { center.removePendingNotificationRequests(withIdentifiers: [Self.id]) }
        }
    }

    func cancel() {
        current = nil
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.id])
        center.removeDeliveredNotifications(withIdentifiers: [Self.id])
    }

    /// The alert with the app open. The buzz is the phone's full vibration: the light tap used
    /// before is easy to miss with the phone on a bench.
    func play() {
        guard Self.isOn else { return }
        playChime()
        Task {
            for _ in 0..<3 {
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
                try? await Task.sleep(for: .milliseconds(700))
            }
        }
    }

    /// Plays at media volume over the user's music. In headphones it plays even with the phone on
    /// silent; from the speaker it respects silent mode.
    private func playChime() {
        guard let url = Bundle.main.url(forResource: Self.chime, withExtension: "wav") else { return }
        let session = AVAudioSession.sharedInstance()
        let headphones: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP]
        if session.currentRoute.outputs.contains(where: { headphones.contains($0.portType) }) {
            try? session.setCategory(.playback, options: [.mixWithOthers, .duckOthers])
        } else {
            try? session.setCategory(.ambient)
        }
        try? session.setActive(true)
        player = try? AVAudioPlayer(contentsOf: url)
        player?.play()
        let playing = player
        Task {
            try? await Task.sleep(for: .seconds((playing?.duration ?? 1) + 0.3))
            // Brings the user's music back up, unless another alert has started.
            guard player === playing else { return }
            player = nil
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        DispatchQueue.main.async { done(RestAlert.shared.workoutOnScreen ? [.banner] : [.banner, .sound]) }
    }
}

/// Opens Fit.me's page in the Settings app, where notifications are allowed.
@MainActor
func openNotificationSettings() {
    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
}
