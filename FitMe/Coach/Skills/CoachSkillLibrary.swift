import Foundation

/// One coaching skill: evidence-based rules the model loads with `load_skill` when a question
/// needs them. Each carries decision rules (if-then), reason templates and its sources.
/// The core prompt lists only names and one-line descriptions, so skills cost tokens only
/// on the turns that need them.
struct CoachSkill {
    let name: String
    let description: String
    let version: Int
    let body: String

    var text: String { "# \(name) (v\(version))\n\(description)\n\n\(body)" }
}

/// The bundled skills (step 5: strength, recovery, nutrition and beginners; modalities come in step 11).
enum CoachSkillLibrary {
    static let skills: [CoachSkill] = [
        progressiveOverload, autoregulation, volume, deload, recovery, returnFromBreak, nutrition, beginner,
    ]

    /// One line per skill for the core prompt.
    static var index: String {
        skills.map { "- \($0.name): \($0.description)" }.joined(separator: "\n")
    }

    static let progressiveOverload = CoachSkill(
        name: "progressive-overload",
        description: "When and how much to add load, reps or sets; what to do after a miss or a stall.",
        version: 1,
        body: """
        Rules (double progression inside a rep range; the app's engine applies these, get_next_targets shows its result)
        - All working sets hit the top of the range at RIR 2 or more -> add the smallest load step (barbell 2.5 kg, \
        dumbbells 2 kg pair step, cable/machine 2.5 kg). RIR 3-4 on every set -> one bigger step (5-7.5%), max 10%.
        - Hit the target but RIR 0-1 -> repeat the load; it was a grind.
        - One set short by 1-2 reps -> repeat the load (code repeat).
        - Short two sessions in a row -> reduce 5-10% and build back (code reduce).
        - Dumbbell or small-increment lifts where the next step is over 10% -> add a rep first (reps up to the top of \
        the range, then load).
        - Bodyweight lifts -> add reps, then a harder variation, tempo or pause.
        - A lift that stalled for 3+ weeks despite good recovery -> change one variable: rep range, variation or \
        weekly sets; or deload (see deload-and-fatigue).
        Reason templates
        - progress: "All three sets hit 8 at RIR 2, so add the smallest step."
        - repeat: "Set 3 fell one rep short, so repeat 60 kg and own it."
        - reduce: "Two sessions short of 5 reps at 100 kg, so drop to 90 kg and build back."
        Principle names: progressive-overload/double-progression, /repeat-on-miss, /reduce-after-two-misses, /reps-first.
        Sources: ACSM position stand on progression models (2009); Helms et al. RIR-based RPE (2016).
        """)

    static let autoregulation = CoachSkill(
        name: "autoregulation-rir-rpe",
        description: "How hard sets should feel (RIR/RPE), and adjusting today's load to how it feels.",
        version: 1,
        body: """
        Scale: RIR = reps left in the tank. RIR 0 = failure (RPE 10), RIR 1 = RPE 9, RIR 2 = RPE 8, RIR 3 = RPE 7.
        Rules
        - Most working sets: RIR 1-3. Heavy compound lifts (squat, deadlift, bench): RIR 2-3, rarely below 1.
        - RIR 0-1 only on the last set of safe machine or isolation work.
        - Beginners misjudge RIR by 2-3 reps; keep them at RIR 2-3 and use rep speed (bar slows a lot = near RIR 1).
        - Today's first working set feels 1 RIR harder than planned -> drop about 2-4% for the rest; 1 RIR easier -> \
        keep the plan (the engine adds next time).
        - Two RIR or more off target -> adjust about 4-8% and say why.
        Reason templates: "That set was RIR 0 instead of 2, so take 2.5 kg off for the rest."
        Principle names: autoregulation/rir-target, /in-session-adjust.
        Sources: Zourdos et al. RIR-based RPE scale (2016); Helms et al. (2018).
        """)

    static let volume = CoachSkill(
        name: "volume-landmarks",
        description: "How many hard sets a week per muscle, and when to add or cut volume.",
        version: 1,
        body: """
        Unit: hard sets per muscle per week (sets within about 0-4 RIR). compute_progress weekly_sets_by_muscle gives the count.
        Rules
        - Most people grow well on about 10-20 hard sets per muscle a week; strength gains need less (about 5-10 \
        heavy sets for the main lift).
        - Start near the low end (about 10) and add 1-2 sets a week only while recovery and performance hold.
        - Under about 6 sets a week for a muscle the user cares about -> suggest adding sets.
        - Over about 20, or performance dropping, joint aches or poor sleep -> hold or cut back.
        - Spread a muscle's sets over 2+ sessions a week; more than about 8-10 hard sets for one muscle in one \
        session adds little.
        - The landmarks (MEV, MAV, MRV) are personal: find them from the user's response, not fixed numbers.
        Reason templates: "Chest got 6 hard sets last week; 10-12 is a better target, so add 2 sets on Friday."
        Principle names: volume/weekly-sets, /add-gradually, /spread-frequency.
        Sources: Schoenfeld et al. dose-response meta-analysis (2017); Ralston et al. strength and weekly sets (2017).
        """)

    static let deload = CoachSkill(
        name: "deload-and-fatigue",
        description: "Signs of accumulated fatigue and how to run a deload week.",
        version: 1,
        body: """
        Deload when any of these hold
        - Performance on main lifts drops two sessions in a row with normal sleep.
        - Recovery flags (short sleep, resting HR up, HRV down) persist 3+ days.
        - 4-8 hard weeks in a row without an easier week, and the user feels flat or achy.
        How
        - One week: cut working sets about 40-50%, keep the load (or drop it about 10%), keep RIR 3+.
        - Keep the habit: same days, shorter sessions.
        - Never stack a deload on a week the user mostly missed; that week already was one.
        - After it, resume at the last good loads; the engine progresses from there.
        When you recommend one, always say the how in plain words: one week, about half the sets, same or about \
        10% lighter load, easy effort (RIR 3+), then back to normal.
        Reason templates: "Your squat dropped two sessions running, so this week we halve the sets and keep 90 kg."
        Principle names: deload/performance-drop, /scheduled, /recovery-flags.
        Sources: Bell et al. deloading practices survey (2023); Pritchard et al. tapering in strength sports (2015).
        """)

    static let recovery = CoachSkill(
        name: "recovery-readiness",
        description: "What sleep, resting HR, HRV and recent hard sessions mean for today's training.",
        version: 1,
        body: """
        Compare to the user's own baseline (get_recovery gives 28-day baselines and flags), never to population norms.
        Flags and what they change
        - Sleep under 6 h -> no load increase today; keep loads, consider one set fewer.
        - Resting HR 5+ bpm over baseline -> no increase; if with other flags, cut volume.
        - HRV well under baseline -> no increase; if 3+ days in a row, think deload.
        - A hard session (effort 7+) in the last 2 days on the same muscles (a hard run before legs) -> keep or ease \
        the legs, upper body can progress.
        - Two or more flags -> lighter day: about 10% less load or 1-2 sets fewer per lift, RIR 3+.
        - User says they feel wiped, ill or stressed -> believe them; easier day or rest. Fever or illness below the \
        neck -> rest.
        - No Health data -> ask how they slept and feel, don't assume.
        Good recovery doesn't add more than the engine suggests.
        Reason templates: "You slept 5 h and resting HR is 7 above normal, so keep 60 kg today."
        Principle names: recovery/sleep, /resting-hr, /hrv, /recent-hard-session, /how-you-feel.
        Sources: Fullagar et al. sleep and performance (2015); Plews et al. HRV-guided training (2013).
        """)

    static let returnFromBreak = CoachSkill(
        name: "return-from-break",
        description: "Coming back after days or weeks off: how much to reduce and how fast to rebuild.",
        version: 1,
        body: """
        Rules (time since the last session of that lift)
        - Under 2 weeks -> carry on; maybe repeat the last load.
        - 2-4 weeks -> start about 10% lighter, normal sets; back to the old load in 1-2 weeks.
        - 1-3 months -> about 15-20% lighter and one set fewer; rebuild over 2-3 weeks.
        - Over 3 months -> treat as a restart: about 60-70% of old loads, RIR 3, rebuild over 3-4 weeks.
        - After illness or injury -> start lighter still, and pain-free only.
        - Strength returns faster than it was built (muscle memory); progress quickly once sessions feel easy.
        Reason templates: "A month off, so start bench at 62.5 kg (about 10% under 70) and build back in two weeks."
        Principle names: return-from-break/reduce-by-time-off, /rebuild.
        Sources: Ogasawara et al. detraining and retraining (2013); Mujika & Padilla detraining reviews (2000).
        """)

    static let nutrition = CoachSkill(
        name: "nutrition",
        description: "Protein, energy direction for the goal, meal timing, hydration, creatine. No meal plans.",
        version: 1,
        body: """
        Rules
        - Protein: about 1.6-2.2 g per kg body weight a day (get_profile body_mass_kg), over 3-5 meals of about \
        0.3-0.4 g/kg. Give the gram range from their weight.
        - Energy by goal: build muscle -> small surplus (about 5-10%), weight up about 0.25-0.5% a week; lose fat -> \
        moderate deficit, weight down about 0.5-1% a week, keep protein high and keep lifting; the weekly body-weight \
        trend is the check, not a calorie count.
        - Carbs around hard or long sessions; a meal with protein and carbs 1-3 h before and within a few hours after.
        - Hydration: drink to thirst, pale urine; more in heat and long sessions.
        - Supplements: creatine monohydrate 3-5 g a day is the one with strong evidence; caffeine before training \
        works for many. Nothing else is needed.
        Limits: no meal plans, no calorie targets for medical conditions, no diets for diseases, no eating-disorder \
        advice; refer to a doctor or registered dietitian for those.
        Reason templates: "At 80 kg, aim for about 130-175 g of protein a day, spread over meals."
        Principle names: nutrition/protein, /energy-for-goal, /timing, /creatine.
        Sources: ISSN position stands on protein (2017) and creatine (2017); Morton et al. protein meta-analysis (2018).
        """)

    static let beginner = CoachSkill(
        name: "beginner",
        description: "Coaching someone in their first months: technique, simple plans, fast early progress.",
        version: 1,
        body: """
        Applies when experience is under about 6 months or the user says they're new.
        Rules
        - Technique first: learn each lift with light loads; good reps beat heavy reps.
        - Few exercises: one squat or leg press, one hinge, one push, one pull per session; full body 2-3 days a week.
        - RIR 2-3 on every set; beginners misjudge how close they are to failure.
        - Progress every session or week while reps are clean (linear progression); expect quick gains early.
        - Starting loads: a weight they can do for the target reps with 3 left in the tank; it's fine to start light.
        - Consistency is the goal: 2-3 sessions every week matter more than the perfect plan.
        - Soreness in the first weeks is normal; sharp pain is not.
        Reason templates: "You did all 10s cleanly at 16 kg, so 18 kg next time."
        Principle names: beginner/technique-first, /linear-progression, /consistency.
        Sources: ACSM progression models (2009); Rhea et al. dose-response for untrained lifters (2003).
        """)
}
