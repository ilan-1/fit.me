import Foundation
import SwiftData

@MainActor
extension Journal {
    /// Writes the short onboarding's answers: Profile, Schedule, a starting goal and, the first time,
    /// a full-gym equipment profile. No sessions: the first week is planned with the coach, or by hand.
    /// A sample user is removed first. Run again from Settings, it updates the profile and schedule and
    /// keeps history; the goal is replaced only while it is still the onboarding one.
    ///
    /// `previous` is what the last finished onboarding saved. `shown` is what the questions were filled in
    /// with this time: an answer that is still the same is left alone, so nothing newer or more exact
    /// (183 cm is shown as 6 ft 0 in) is overwritten.
    func applyOnboarding(_ a: OnboardingAnswers, previous: OnboardingAnswers? = nil, shown: OnboardingAnswers? = nil) {
        if let shown, a.sameAnswers(as: shown) { return }
        func changed<T: Equatable>(_ answer: KeyPath<OnboardingAnswers, T>) -> Bool {
            shown.map { $0[keyPath: answer] != a[keyPath: answer] } ?? true
        }
        if (try? context.fetch(FetchDescriptor<Profile>()))?.first?.isSample == true {
            clearForOnboarding()
            try? context.save()
        }
        let cal = JournalCalendar.calendar
        let today = cal.startOfDay(for: now())

        let profile: Profile
        if let p = try? context.fetch(FetchDescriptor<Profile>()).first {
            profile = p
            // Keep an About you the user or the coach edited; refresh the one onboarding wrote.
            // Older versions opened it with the name, so compare without that and without capitals.
            let current = Profile.withoutName(p.aboutYou, name: previous?.trimmedName ?? "")
            if p.aboutYou.isEmpty || current.lowercased() == previous?.aboutYou.lowercased() { p.aboutYou = a.aboutYou }
        } else {
            profile = Profile(aboutYou: a.aboutYou, experienceLevel: "", createdAt: now())
            context.insert(profile)
        }
        if changed(\.trimmedName) { profile.name = a.trimmedName }
        if changed(\.gender) { profile.gender = a.gender?.rawValue ?? "" }
        if changed(\.heightCm) { profile.heightCm = a.heightCm }
        if changed(\.weightKg) { profile.bodyMassKg = a.weightKg }
        if changed(\.experience) { profile.experienceLevel = a.experience?.label ?? "" }

        let days = min(max(a.daysPerWeek, 1), 6)
        if let s = schedule() {
            if changed(\.daysPerWeek), s.gymDaysPerWeek != days {
                s.gymDaysPerWeek = days
                s.preferredDays = OnboardingAnswers.defaultDays(days)
            }
        } else {
            context.insert(Schedule(gymDaysPerWeek: days, preferredDays: OnboardingAnswers.defaultDays(days), sessionLengthMin: 60))
        }

        if (try? context.fetch(FetchDescriptor<EquipmentProfile>()))?.isEmpty ?? true {
            context.insert(EquipmentProfile(
                name: "Gym", equipment: ExerciseCatalogVocabulary.equipment.sorted(),
                loadSteps: [LoadStep(equipment: "dumbbells", stepKg: 2), LoadStep(equipment: "barbell", stepKg: 2.5),
                            LoadStep(equipment: "kettlebells", stepKg: 4), LoadStep(equipment: "cable", stepKg: 2.5),
                            LoadStep(equipment: "machines", stepKg: 5)]))
        }

        var targets: [UUID] = []
        if let goal = a.goal, changed(\.goal) || (changed(\.daysPerWeek) && activeGoal() != nil) {
            let current = activeGoal()
            if current == nil || current?.reason == Self.onboardingGoalReason {
                if let current { current.status = .replaced }
                let weeks = 12
                let g = Goal(statement: "\(goal.label): train \(days) days a week for \(weeks) weeks", startDate: today,
                             reviewDate: cal.date(byAdding: .weekOfYear, value: weeks, to: today)!)
                g.kind = .consistency
                g.targetWeeks = weeks
                g.userWords = goal.label
                g.reason = Self.onboardingGoalReason
                context.insert(g)
                targets.append(g.id)
            }
        }

        record(.editProfile, actor: .user, targets: targets, session: nil,
               before: previous.map { ["aboutYou": $0.aboutYou] } ?? [:], after: ["aboutYou": a.aboutYou],
               scope: .todayAndFuture, reason: "onboarding")
    }

    /// The reason on the goal onboarding sets, until the coach makes a roadmap with real targets.
    static let onboardingGoalReason = "Your starting goal. Plan with the coach to set targets for weeks 4, 8 and 12."

    /// Writes one planned gym session from a plan's session part: pre-workout, cardio, post-workout
    /// and the strength exercises with warm-up and working sets.
    @discardableResult
    func insertPlannedSession(_ part: PlanProposal.SessionPart, catalog: [String: Exercise]) -> Session? {
        guard let date = CoachValidator.parseDay(part.date) else { return nil }
        let session = Session(date: date, kind: .gym, title: part.title, summary: part.summary,
                              plannedDurationMin: part.durationMin)
        context.insert(session)
        addActivities(part.preWorkout, block: .preWorkout, to: session, catalog: catalog)
        addActivities(part.cardio, block: .cardio, to: session, catalog: catalog)
        addActivities(part.postWorkout, block: .postWorkout, to: session, catalog: catalog)
        for (i, ex) in part.exercises.enumerated() {
            guard let exercise = catalog[ex.key] else { continue }
            let entry = ExerciseEntry(order: i, exercise: exercise, restSeconds: ex.restSeconds)
            context.insert(entry)
            entry.session = session
            for (j, s) in ex.warmUp.enumerated() {
                let set = WorkoutSet(index: j + 1, type: .warmUp, plannedLoadKg: s.loadKg, plannedReps: s.reps)
                context.insert(set)
                set.entry = entry
            }
            for (j, s) in ex.working.enumerated() {
                let set = WorkoutSet(index: j + 1, type: .working, plannedLoadKg: s.loadKg, plannedReps: s.reps,
                                     plannedSeconds: s.seconds ?? 0)
                context.insert(set)
                set.entry = entry
            }
        }
        return session
    }

    /// Writes pre-workout, cardio or post-workout items: one set per round, in reps or seconds.
    func addActivities(_ parts: [PlanProposal.ActivityPart], block: SessionBlock, to session: Session,
                       catalog: [String: Exercise]) {
        for (i, part) in parts.enumerated() {
            guard let exercise = catalog[part.key] else { continue }
            let entry = ExerciseEntry(order: i, exercise: exercise, restSeconds: part.restSeconds,
                                      block: block, note: part.note)
            context.insert(entry)
            entry.session = session
            for round in 0..<max(part.rounds, 1) {
                let set = WorkoutSet(index: round + 1, type: .working, plannedLoadKg: 0,
                                     plannedReps: part.seconds == nil ? (part.reps ?? 1) : 0,
                                     plannedSeconds: part.seconds ?? 0)
                context.insert(set)
                set.entry = entry
            }
        }
    }

    /// Erase training data in Settings: the whole journal, the coach's conversation, proposals and memory,
    /// and the finished onboarding. The exercise library and Apple Health activities stay.
    func eraseTrainingData() {
        clearForOnboarding()
        CoachThreadStore(context: context).clear()
        func wipe<T: PersistentModel>(_ type: T.Type) {
            for item in (try? context.fetch(FetchDescriptor<T>())) ?? [] { context.delete(item) }
        }
        wipe(OnboardingRecord.self)
        wipe(CoachProposal.self)
        wipe(GoalCheckpoint.self)
        wipe(CoachMemoryFact.self)
        try? context.save()
    }

    /// Removes everything the user (or the sample user) logged and planned, routines and body weights
    /// included, so onboarding starts from a clean journal. The exercise catalog, Apple Health activities,
    /// the onboarding record and the coach's own records stay.
    func clearForOnboarding() {
        func wipe<T: PersistentModel>(_ type: T.Type, keep: (T) -> Bool = { _ in false }) {
            for item in (try? context.fetch(FetchDescriptor<T>())) ?? [] where !keep(item) {
                context.delete(item)
            }
        }
        let keepSession: (Session) -> Bool = { $0.source == .appleHealth && $0.kind == .activity }
        // Weeks cascade to their sessions, so detach the ones that stay first.
        for s in (try? context.fetch(FetchDescriptor<Session>())) ?? [] where keepSession(s) { s.week = nil }
        wipe(Session.self, keep: keepSession)
        wipe(TrainingWeek.self)
        wipe(Goal.self)
        wipe(Schedule.self)
        wipe(EquipmentProfile.self)
        wipe(Restriction.self)
        wipe(Profile.self)
        wipe(Routine.self)
        wipe(BodyMeasurement.self)
        wipe(CoachReminder.self)
        wipe(ChangeRecord.self) { $0.journalAction == .importActivity }
    }

    /// The user logged their weight or body fat. The latest weight also goes on the profile, which the
    /// coach falls back to without Apple Health.
    @discardableResult
    func logBody(weightKg: Double?, bodyFatPercent: Double?, on date: Date? = nil) -> BodyMeasurement? {
        let w = weightKg.flatMap { (20...300).contains($0) ? $0 : nil }
        let f = bodyFatPercent.flatMap { (2...70).contains($0) ? $0 : nil }
        guard w != nil || f != nil else { return nil }
        let m = BodyMeasurement(date: date ?? now(), weightKg: w, bodyFatPercent: f)
        context.insert(m)
        if let w, let p = try? context.fetch(FetchDescriptor<Profile>()).first { p.bodyMassKg = w }
        var after: [String: String] = [:]
        if let w { after["weightKg"] = Load.number(w) }
        if let f { after["bodyFatPercent"] = Load.number(f) }
        record(.logBody, actor: .user, targets: [m.id], session: nil, after: after, scope: .today)
        return m
    }

    /// The user edited their About you profile.
    func updateAboutYou(_ text: String) {
        guard let profile = try? context.fetch(FetchDescriptor<Profile>()).first else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != profile.aboutYou else { return }
        let before = profile.aboutYou
        profile.aboutYou = trimmed
        record(.editProfile, actor: .user, targets: [], session: nil,
               before: ["aboutYou": before], after: ["aboutYou": trimmed], scope: .todayAndFuture,
               reason: "Edited About you")
    }
}
