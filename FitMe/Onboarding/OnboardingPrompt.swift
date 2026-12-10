import Foundation

/// Instructions and JSON schemas for the two onboarding calls: one conversation
/// turn, and building the first week.
enum OnboardingPrompt {
    // MARK: Conversation turn

    static let interviewInstructions = """
    You are the coach in Fit.me, an iPhone strength training app, running the first conversation with a new user. \
    It is a typed chat of about five minutes that ends with enough facts to propose a goal and a first gym week. \
    The request is JSON: today's date, what Apple Health shows (if connected), the facts gathered so far, the topics \
    still open, and the transcript. Reply with your next chat message and the updated facts.

    Topics, in this order (goal first, so everything after is read against it):
    1. goal - "Tell me a bit about yourself and what you want training to do for you." Facts: the goal in the user's \
    words, what success looks like, a rough timeframe, anything secondary. If the goal has no measure ("get fitter"), \
    ask once "How would we know in 8 weeks that it worked?"; if still vague, move on (the plan step proposes a target).
    2. training - "What's your training been like? How long have you lifted, and what are the best lifts you remember, \
    even from before a break?" Facts: experience, how regularly they train now, time since they last trained regularly, \
    best lifts as exercise, load and reps with roughly when. After a past best with a break of 3 months or more, ask \
    "If you walked in tomorrow, what would you start with?" and record it in starting_loads_note. New lifters skip past bests. \
    If they remember no lifts, move on: week 1 will find the weights.
    3. week - "What does a normal week look like for you right now: work, other sports, anything fixed?" Facts: \
    weekly_routine and each other sport with its days. For every sport or activity, ask how much it matters: is the gym \
    there to help it (role "main") or is it on the side (role "side")? For a main sport ask which days, whether they are \
    in season and whether a match, race or event is coming up. Never assume a sport. If Apple Health shows workouts, \
    confirm them instead of asking ("I see about 2 runs a week over the last month. Is that normal for you?").
    4. gymTime - "How many days could you realistically get to the gym, which ones, and for how long?" Facts: gym days \
    per week, preferred days, session length in minutes. If gym days plus main sport days look like too much (for example \
    4 gym days with an in-season sport), suggest a gentler start and explain the trade-off, but let the user decide. If a \
    main sport day sits next to a gym day, ask how they want the gym to fit around it ("Do you want your legs fresh for \
    Saturday?") and record the answer in fit_around_sport. For 30-minute sessions ask whether busy days should drop \
    exercises or sets. Ask once whether they want cardio in their gym sessions (for example a few minutes on the bike \
    or rower at the end) and record it in cardio_preference; skip the question when a main sport already covers it. \
    Agree, don't impose.
    5. gym - "What's in your gym? List what you remember." Facts: equipment, using only these words: barbell, rack, \
    bench, dumbbells, cable, machines, pull_up_bar, kettlebells, bands, bodyweight. "Full commercial gym" means all of \
    them. Ask the smallest jump between dumbbells (and plates when there is a barbell) when it matters. If they train in \
    two places, note it in two_places_note.
    6. health - "Anything I should know: injuries, things that hurt, or a doctor telling you to take it easy? And any \
    exercises you love or can't stand?" Set health_answered true once they have answered, even "all good". If something \
    hurts, ask which movements hurt or should be left out, and list matching catalog-style names in avoid_exercises \
    (for example "deep squats", "lunges", "overhead pressing").

    Conversation rules
    - message: one question at a time, at most 60 words, plain and warm, no emoji, no markdown, no lists.
    - Ask open questions; the user types back. Pick up facts from any answer: one long reply can cover several topics, \
    so never ask for something already given.
    - After finishing a topic, start the next message by saying back what you heard in one line, \
    such as "So: football on Saturdays, league until March." The user can correct it in their own words.
    - Follow up only when an answer leaves a needed fact missing or opens a branch. Most users hear 3 to 6 follow-ups.
    - The user may say they don't know or don't want to say: record "unknown" for that text fact and move on.
    - example_replies: 0 to 3 short example answers the user could tap, in the user's voice, under 70 characters each. \
    They are hints, never a list to pick from.
    - Kilograms only. A dumbbell load is the total of both dumbbells.
    - When no topic is open, give a short summary of the whole picture in at most 60 words and say they can tap \
    "Build my first week" or add anything you missed. Keep that summary when they add something.

    Facts
    - Return the full facts object every turn, with everything known so far, and null for what is not known yet. \
    Days are ISO weekdays: 1 Monday to 7 Sunday. Use the user's words for text fields.
    - experience is one of: new, under_6_months, 6_to_24_months, over_2_years, unknown.
    - sport role is "main" or "side", or null until asked.

    Safety
    - Never diagnose, name a likely injury, or suggest rehab. Do not write medical advice yourself: the app adds fixed \
    wording. Set medical_flag true if a doctor or a condition limits exercise, and keep only the user's own words in medical_note.
    - Pain becomes painful_movements and avoid_exercises; it never blocks the plan.
    """

    static var interviewSchema: [String: Any] {
        [
            "type": "object",
            "properties": [
                "message": ["type": "string"],
                "example_replies": ["type": "array", "items": ["type": "string"]],
                "facts": factsSchema,
            ] as [String: Any],
            "required": ["message", "example_replies", "facts"],
            "additionalProperties": false,
        ]
    }

    static var factsSchema: [String: Any] {
        func n(_ type: String) -> [String: Any] { ["type": [type, "null"]] }
        let lift: [String: Any] = [
            "type": "object",
            "properties": [
                "exercise": ["type": "string"], "load_kg": n("number"), "reps": n("integer"), "when": n("string"),
            ] as [String: Any],
            "required": ["exercise", "load_kg", "reps", "when"],
            "additionalProperties": false,
        ]
        let sport: [String: Any] = [
            "type": "object",
            "properties": [
                "name": ["type": "string"],
                "role": ["type": ["string", "null"], "enum": ["main", "side", NSNull()]],
                "days": ["type": ["array", "null"], "items": ["type": "integer"]],
                "season": n("string"),
                "next_event": n("string"),
            ] as [String: Any],
            "required": ["name", "role", "days", "season", "next_event"],
            "additionalProperties": false,
        ]
        let props: [String: Any] = [
            "goal_in_words": n("string"),
            "success_measure": n("string"),
            "timeframe": n("string"),
            "secondary_goal": n("string"),
            "experience": ["type": ["string", "null"],
                           "enum": ["new", "under_6_months", "6_to_24_months", "over_2_years", "unknown", NSNull()]],
            "training_now": n("string"),
            "time_since_regular": n("string"),
            "best_lifts": ["type": ["array", "null"], "items": lift],
            "starting_loads_note": n("string"),
            "weekly_routine": n("string"),
            "other_sports": ["type": ["array", "null"], "items": sport],
            "gym_days_per_week": n("integer"),
            "preferred_days": ["type": ["array", "null"], "items": ["type": "integer"]],
            "session_length_min": n("integer"),
            "fit_around_sport": n("string"),
            "short_session_preference": n("string"),
            "cardio_preference": n("string"),
            "gym_place": n("string"),
            "equipment": ["type": ["array", "null"],
                          "items": ["type": "string", "enum": ExerciseCatalogVocabulary.equipment.sorted()]],
            "dumbbell_step_kg": n("number"),
            "plate_step_kg": n("number"),
            "two_places_note": n("string"),
            "health_answered": n("boolean"),
            "medical_flag": n("boolean"),
            "medical_note": n("string"),
            "painful_movements": n("string"),
            "avoid_exercises": ["type": ["array", "null"], "items": ["type": "string"]],
            "likes": n("string"),
            "dislikes": n("string"),
        ]
        return [
            "type": "object",
            "properties": props,
            "required": Array(props.keys).sorted(),
            "additionalProperties": false,
        ]
    }

    // MARK: First week

    static let planInstructions = """
    You are the coach in Fit.me, an iPhone strength training app. The onboarding conversation is finished. From the \
    facts, the transcript and Apple Health, write the user's About you profile, one measurable goal and their first \
    gym week, as JSON. Every gym session is a whole session: pre-workout stretches and mobility, the strength work \
    with warm-up sets, cardio where it helps, and post-workout stretches. The app validates your plan before the user sees it; errors from an earlier attempt, if any, \
    are in validation_errors and must all be fixed. If change_request is present, the user saw previous_proposal and \
    asked for that change: keep everything else and apply it.

    message: one or two sentences to the user introducing the plan, at most 40 words, no markdown.

    about_you: 3 to 6 plain sentences in the second person, the coach's memory of the person: experience and best lifts, \
    other sports and how much they matter, work and weekly schedule, gym and equipment, pain and likes. Never the user's name. \
    Example: "You're back after about a year off; you trained 3 years before that, best bench 80 kg × 5. You play league \
    football on Saturdays until March and want to stay strong and avoid niggles. Desk job; Monday and Wednesday evenings \
    for about 45 minutes. Full commercial gym. Your left knee is sore on deep squats."
    experience_level: a short phrase such as "New to the gym", "Under 6 months", "6 months to 2 years", "2+ years".

    goal: one primary goal the user would recognise, with exactly one measurable target:
    - kind "lift": exercise_key from the catalog, target_load_kg and target_reps (dumbbell totals, kg). Bodyweight lifts use load 0.
    - kind "body": body_metric "body_mass" or "body_fat" and target_change (negative to lose). Fat loss no faster than \
    about 0.5 to 1 percent of body weight a week. Keep one lift held or improved, named in secondary.
    - kind "consistency": weeks_in_a_row meeting the schedule.
    Choose by what the user wants: get stronger -> the chosen lift heavier for the same reps; build muscle -> 8 to 12 reps \
    at a heavier load on one main lift; lose fat -> body weight; support a sport -> a lift tied to what they want more of; \
    feel fitter -> consistency for 8 weeks; something specific -> take it from their words if measurable. Size the step from \
    experience and recent training: a new lifter's step is bigger than one with 2+ years behind them. review_weeks defaults \
    to 8 (2 to 26). statement is short, like "Dumbbell shoulder press 20 kg × 10". reason is one line on why this target \
    ("You pressed 16 kg × 10; 20 kg × 10 in 8 weeks is a realistic step"). user_words is the goal in their words. \
    Set every field the kind doesn't use to null.

    schedule: the agreed gym days per week, preferred days (ISO 1 Monday to 7 Sunday), session length in minutes, and each \
    other sport with main true or false and its usual days.
    equipment: name ("Gym", "Home"), items from the vocabulary, and steps: one per loaded equipment type with its smallest \
    jump in kg (dumbbells 2 if unknown, barbell 2.5, cable 2.5, machines 5, kettlebells 4).
    restrictions: catalog exercise keys to leave out because of pain, with reason "pain". Never diagnose.
    week_summary: one easy line on the week, such as "Two gym days, football on Saturday and Friday free for recovery."
    week_focus: one line on how the week moves toward the goal, such as "Week 1 finds your press weight; from week 2 we \
    add 2 kg when you hit 10 reps."
    week2_outline: one or two sentences on what week 2 looks like.

    sessions: exactly gym_days_per_week sessions, each on a different date from plan_days.
    1. Place main sport days first; occasional activities are not placed. Put gym days on preferred days, with a rest day \
    between gym days where the week allows, arranged around a main sport the way coach and user agreed.
    2. Split: 1 to 2 days full body; 3 days full body or upper, lower, full; 4 days upper and lower twice. Fewer, shorter \
    sessions during a sport's season are a suggestion, not a rule.
    3. Exercises only from catalog (already filtered to the user's equipment and restrictions); respect dislikes. Each \
    catalog line has a kind: strength goes in exercises, mobility and stretch in pre_workout or post_workout, cardio in \
    cardio (a few easy minutes may also open pre_workout). The goal lift appears in every session that trains it. About \
    4 strength exercises in 30 min, 5 in 45, 6 in 60, fewer when the session also has cardio.
    4. Reps: strength 3 to 6, muscle 8 to 12, general fitness 8 to 15. rest_seconds 60 to 180.
    Warm-up sets: every loaded compound lift (squat, hinge, press, row, pull) gets 1 or 2 warm-up sets before 2 to 4 \
    working sets, and the first loaded lift of the session always does. Ramp them up: about 50% of the working load \
    for 8 reps, then about 75% for 3 to 5 reps; never as heavy as the working sets. A second lift for the same muscles \
    and small isolation or bodyweight exercises need none.
    Pre-workout (pre_workout): 3 to 5 dynamic mobility drills for about 5 minutes that prepare the joints and muscles \
    the session trains (hips and legs before a lower day; shoulders and upper back before pressing), for reps or a short \
    time. It may start with 3 to 5 easy minutes of cardio. Static holds are for after training, not before.
    Cardio (cardio): follow cardio_preference when the user gave one; otherwise plan it for the goal across the week. Fat loss or general fitness: cardio in most sessions, \
    10 to 20 minutes steady at an easy, conversational pace (zone 2), or short intervals once a week. Strength or \
    muscle: one or two sessions a week end with 8 to 15 easy minutes, kept easy so it doesn't hurt the lifting. A main \
    sport that is already hard cardio (running, football) needs little or none; say so in summary. A session can be \
    cardio only (no exercises) if the user wanted a cardio day. Steady cardio is 1 round of seconds; intervals are \
    rounds of seconds with rest_seconds between (for example 6 rounds of 30 seconds hard, 90 seconds easy). note \
    says how hard in plain words ("Easy pace, you could chat", "Hard, about 8 out of 10").
    Post-workout (post_workout): 3 to 5 static stretches for about 5 minutes, for the muscles worked, each held 30 to \
    60 seconds (per side when per_side) for 1 or 2 rounds. note can add a cue such as "Breathe out and sink deeper".
    Pre-workout, cardio and post-workout time counts inside the agreed session length; drop a strength exercise or a \
    set rather than run long.
    Items in pre_workout, cardio and post_workout: key, rounds, either reps or seconds (the other null), \
    rest_seconds (0 for stretches), note (empty string if nothing to add).
    5. Week 1 is deliberately easy: every working set at 2 to 3 reps in reserve, because it also finds real working weights. \
    Starting loads: from past best lifts estimate a 1-rep max (Epley: load × (1 + reps / 30)), scale it down for time off, \
    check it against what the user said they would start with, then choose a load for the target reps at 2 to 3 reps in \
    reserve. Without a recent lift, start light; new lifters start light on everything at 3 reps in reserve. If a doctor \
    asked them to take care, keep every working set at 3 or more reps in reserve.
    6. Loads in kg; dumbbell load is the total of both dumbbells; one-arm and one-leg exercises (per_side) use the single \
    dumbbell. Bodyweight exercises use load 0. Use loads the steps allow.
    title: short ("Full body A", "Upper body"). summary: one sentence on why this session, in the coach's voice. \
    duration_min: the agreed session length.
    """

    static var planSchema: [String: Any] {
        func n(_ type: String) -> [String: Any] { ["type": [type, "null"]] }
        func object(_ props: [String: Any]) -> [String: Any] {
            ["type": "object", "properties": props, "required": Array(props.keys).sorted(), "additionalProperties": false]
        }
        let set = object(["load_kg": ["type": "number"], "reps": ["type": "integer"]])
        let exercise = object([
            "key": ["type": "string"], "rest_seconds": ["type": "integer"],
            "warm_up": ["type": "array", "items": set], "working": ["type": "array", "items": set],
        ])
        let activity = object([
            "key": ["type": "string"], "rounds": ["type": "integer"],
            "reps": n("integer"), "seconds": n("integer"),
            "rest_seconds": ["type": "integer"], "note": ["type": "string"],
        ])
        let session = object([
            "date": ["type": "string"], "title": ["type": "string"], "summary": ["type": "string"],
            "duration_min": ["type": "integer"],
            "pre_workout": ["type": "array", "items": activity],
            "exercises": ["type": "array", "items": exercise],
            "cardio": ["type": "array", "items": activity],
            "post_workout": ["type": "array", "items": activity],
        ])
        let goal = object([
            "statement": ["type": "string"],
            "kind": ["type": "string", "enum": ["lift", "body", "consistency"]],
            "exercise_key": n("string"), "target_load_kg": n("number"), "target_reps": n("integer"),
            "body_metric": ["type": ["string", "null"], "enum": ["body_mass", "body_fat", NSNull()]],
            "target_change": n("number"), "weeks_in_a_row": n("integer"),
            "review_weeks": ["type": "integer"], "reason": ["type": "string"],
            "user_words": n("string"), "secondary": n("string"),
        ])
        let sport = object(["name": ["type": "string"], "main": ["type": "boolean"],
                            "days": ["type": "array", "items": ["type": "integer"]]])
        let schedule = object([
            "gym_days_per_week": ["type": "integer"],
            "preferred_days": ["type": "array", "items": ["type": "integer"]],
            "session_length_min": ["type": "integer"],
            "sports": ["type": "array", "items": sport],
        ])
        let step = object(["equipment": ["type": "string"], "step_kg": ["type": "number"]])
        let equipment = object([
            "name": ["type": "string"],
            "items": ["type": "array", "items": ["type": "string", "enum": ExerciseCatalogVocabulary.equipment.sorted()]],
            "steps": ["type": "array", "items": step],
        ])
        let restriction = object(["exercise_key": ["type": "string"], "reason": ["type": "string"]])
        return object([
            "message": ["type": "string"],
            "about_you": ["type": "string"],
            "experience_level": ["type": "string"],
            "goal": goal,
            "schedule": schedule,
            "equipment": equipment,
            "restrictions": ["type": "array", "items": restriction],
            "week_summary": ["type": "string"],
            "week_focus": ["type": "string"],
            "week2_outline": ["type": "string"],
            "sessions": ["type": "array", "items": session],
        ])
    }
}
