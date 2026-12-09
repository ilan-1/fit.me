import SwiftUI

/// Last night's sleep, resting heart rate and HRV against the user's own baseline.
struct RecoveryCard: View {
    @Environment(HealthService.self) private var health

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("Recovery").font(Theme.Typography.bodyStrong)
            switch health.state {
            case .unavailable:
                Text("Apple Health isn't available on this device.").eyebrow()
            case .notAsked:
                Text("Connect Apple Health so the coach can see your sleep, heart rate and other workouts. It stays on your iPhone.")
                    .foregroundStyle(Theme.Palette.mute)
                Button("Connect Apple Health") { Task { await health.requestAccess() } }
                    .buttonStyle(PrimaryButtonStyle())
            case .failed(let message):
                Text("Couldn't read Apple Health: \(message)").eyebrow()
            case .asked:
                signals
            }
        }
        .card()
    }

    @ViewBuilder
    private var signals: some View {
        let r = health.recovery
        if r.isEmpty {
            Text("No recent data in Apple Health yet, or access wasn't granted. You can change access in the Health app.")
                .eyebrow()
        } else {
            HStack(alignment: .top) {
                metric("Sleep", r.sleepHours.map { String(format: "%.1f h", $0) })
                metric("Resting HR", r.restingHR.map { "\(Int($0.rounded())) bpm" },
                       delta: delta(r.restingHR, r.restingHRBaseline, unit: "bpm"))
                metric("HRV", r.hrv.map { "\(Int($0.rounded())) ms" },
                       delta: delta(r.hrv, r.hrvBaseline, unit: "ms"))
            }
            ForEach(r.flags, id: \.self) { flag in
                Label(flag.label, systemImage: "exclamationmark.circle")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.hot)
            }
        }
    }

    private func metric(_ title: String, _ value: String?, delta: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).eyebrow()
            // Missing signals are unknown, never normal.
            Text(value ?? "–").font(Theme.Typography.bodyStrong)
            if let delta { Text(delta).eyebrow() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func delta(_ value: Double?, _ baseline: Double?, unit: String) -> String? {
        guard let value, let baseline else { return nil }
        let d = Int((value - baseline).rounded())
        return d == 0 ? "at your normal" : "\(d > 0 ? "+" : "")\(d) \(unit) vs normal"
    }
}
