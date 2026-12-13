import Foundation
import SwiftData

@MainActor
extension Journal {
    /// Writes an accepted onboarding plan: Profile, Goal, Schedule, Equipment profile,
    /// Restrictions, the first week's sessions and an outline of week 2, plus one change
    /// record (actor plan, action create_plan, reason onboarding). Any sample user is
    /// removed first; workouts imported from Apple Health are kept.
    @discardableResult
    func applyOnboarding(_ p: PlanProposal, facts: OnboardingFacts) -> [Session] {
        clearForOnboarding()
        let cal = JournalCalendar.calendar
        let today = cal.startOfDay(for: now())
        let catalog = ExerciseCatalog.ensure(in: context)

        let profile = Profile(aboutYou: p.aboutYou, experienceLevel: p.experienceLevel, createdAt: now())
        profile.medicalFlag = facts.medicalFlag ?? false
        profile.medicalNote = facts.medicalNote ?? ""
        profile.preferences = [facts.likes.map { "Likes: \($0)" }, facts.dislikes.map { "Dislikes: \($0)" },
                               facts.cardioPreference.map { "Cardio: \($0)" }]
            .compactMap { $0 }.joined(separator: ". ")
        profile.pastBests = (facts.bestLifts ?? []).map { l in
            var s = l.exercise
            if let kg = l.loadKg, let reps = l.reps { s += " \(Load.set(kg, reps))" }
            if let when = l.when, !when.isEmpty { s += ", \(when)" }
            return s
        }.joined(separator: "; ")
        context.insert(profile)

        context.insert(Schedule(
            gymDaysPerWeek: p.schedule.gymDaysPerWeek,
            preferredDays: p.schedule.preferredDays,
            sessionLengthMin: p.schedule.sessionLengthMin,
            otherSports: p.schedule.sports.map { SportHabit(name: $0.name, usualDays: $0.days, isMain: $0.main) }
        ))
        context.insert(EquipmentProfile(
            name: p.equipment.name,
            equipment: p.equipment.items,
            loadSteps: p.equipment.steps.map { LoadStep(equipment: $0.equipment, stepKg: $0.stepKg) }
        ))
        for r in p.restrictions {
            context.insert(Restriction(exerciseKey: r.exerciseKey, reason: r.reason.isEmpty ? "pain" : r.reason, startDate: now()))
        }

        let g = p.goal
        let goal = Goal(
            statement: g.statement, exerciseKey: g.exerciseKey, targetLoadKg: g.targetLoadKg, targetReps: g.targetReps,
            startDate: today, reviewDate: cal.date(byAdding: .weekOfYear, value: g.reviewWeeks, to: today)!
        )
        goal.kind = GoalKind(rawValue: g.kind) ?? .lift
        goal.bodyMetric = g.bodyMetric
        goal.targetChange = g.targetChange
        goal.targetWeeks = g.weeksInARow
        goal.reason = g.reason
        goal.userWords = g.userWords ?? facts.goalInWords ?? ""
        goal.secondary = g.secondary ?? facts.secondaryGoal ?? ""
        context.insert(goal)

        // Week 1, attached to the calendar week each day falls in.
        var weeks: [Date: TrainingWeek] = [:]
        func week(for date: Date) -> TrainingWeek {
            let start = JournalCalendar.weekStart(for: date)
            if let w = weeks[start] { return w }
            let w = TrainingWeek(startDate: start, focus: p.weekFocus)
            context.insert(w)
            weeks[start] = w
            return w
        }
        var sessions: [Session] = []
        for part in p.sessions {
            guard let session = insertPlannedSession(part, catalog: catalog) else { continue }
            session.week = week(for: session.date)
            sessions.append(session)
        }
        // Week 2 outline lives on the next calendar week until that week is planned.
        let last = sessions.map(\.date).max() ?? today
        if let next = cal.date(byAdding: .weekOfYear, value: 1, to: JournalCalendar.weekStart(for: last)),
           weeks[next] == nil {
            context.insert(TrainingWeek(startDate: next, focus: p.week2Outline))
        }

        record(.createPlan, actor: .plan, targets: [goal.id] + sessions.map(\.id), session: nil,
               after: ["goal": g.statement, "sessions": String(sessions.count), "weekSummary": p.weekSummary],
               scope: .todayAndFuture, reason: "onboarding")
        return sessions
    }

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
                let set = WorkoutSet(index: j + 1, type: .working, plannedLoadKg: s.loadKg, plannedReps: s.reps)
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

    /// Removes everything but the exercise catalog, Apple Health activities and the
    /// onboarding record, so onboarding starts from a clean journal.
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
        wipe(CoachReminder.self)
        wipe(ChangeRecord.self) { $0.journalAction == .importActivity }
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
