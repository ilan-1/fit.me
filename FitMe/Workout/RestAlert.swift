import AudioToolbox
import AVFoundation
import Observation
import UIKit
import UserNotifications

/// Says when rest is over, with the app open or closed. A notification is scheduled when the rest
/// starts, and shows and sounds everywhere, the workout screen included. With the app open a
/// countdown of its own adds three strong buzzes, and the chime if the notification didn't come.
@MainActor
@Observable
final class RestAlert: NSObject, UNUserNotificationCenterDelegate {
    static let shared = RestAlert()
    private static let id = "workout.rest"
    private static let chime = "RestOver"

    /// The user said no to notifications, so a locked phone stays silent. Shown where rest is.
    private(set) var isBlocked = false

    /// The rest the latest schedule was for, so a cancelled one isn't added after the permission prompt.
    @ObservationIgnored private var current: UUID?
    @ObservationIgnored private var player: AVAudioPlayer?
    /// The end of the rest being counted down with the app open.
    @ObservationIgnored private(set) var countingTo: Date?
    @ObservationIgnored private var countdown: Task<Void, Never>?
    /// When the notification last came up with the app open; it brings its own sound.
    @ObservationIgnored private var presentedAt: Date?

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
        countDown(to: end)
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
        countdown?.cancel()
        countingTo = nil
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.id])
        center.removeDeliveredNotifications(withIdentifiers: [Self.id])
    }

    /// Counts down to the end of a rest and alerts, on whichever screen of the app is open. Also
    /// picks up a rest still running after iOS closed the app.
    func countDown(to end: Date) {
        guard Self.isOn, end > .now, countingTo != end else { return }
        countdown?.cancel()
        countingTo = end
        countdown = Task {
            // Short steps with a tight tolerance: one long sleep may be woken seconds late to save power.
            while end.timeIntervalSinceNow > 0 {
                try? await Task.sleep(for: .seconds(min(1, max(0.01, end.timeIntervalSinceNow))), tolerance: .milliseconds(50))
                if Task.isCancelled { return }
            }
            countingTo = nil
            guard Self.alertsInApp(late: -end.timeIntervalSinceNow, inBackground: UIApplication.shared.applicationState == .background)
            else { return }
            buzz()
            // The first sound after launch can hold the main thread for seconds, and the notification
            // with it, so it gets several chances to come before the chime stands in for it.
            for _ in 0..<(isBlocked ? 1 : 6) {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
                if let presentedAt, presentedAt > end.addingTimeInterval(-2) { return }
            }
            playChime()
        }
    }

    /// A step that wakes much later than asked means the app was suspended when the rest ended, so
    /// the notification has already said it.
    nonisolated static func alertsInApp(late: TimeInterval, inBackground: Bool) -> Bool { !inBackground && late < 5 }

    /// The buzz and the chime at once, for trying them in Settings.
    func play() {
        buzz()
        playChime()
    }

    /// The phone's full vibration, three times: a light tap is easy to miss with the phone on a bench.
    private func buzz() {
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
        DispatchQueue.main.async {
            RestAlert.shared.presentedAt = .now
            done([.banner, .list, .sound])
        }
    }
}

/// Opens Fit.me's page in the Settings app, where notifications are allowed.
@MainActor
func openNotificationSettings() {
    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
}
