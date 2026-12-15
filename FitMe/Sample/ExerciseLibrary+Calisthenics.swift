import Foundation

/// Calisthenics: harder body weight moves for home, travel or a park, and the weighted versions
/// of pull-ups, chin-ups and dips. Body weight moves log reps and take an optional load: for the
/// weighted ones the load is the weight added on a belt or vest. Keys are stable like the rest.
///
/// Dips use the "pull_up_bar" equipment word: dip bars almost always come with a pull-up station.
@MainActor
enum ExerciseCalisthenics {
    private static func x(
        _ key: String, _ name: String, _ pattern: String, _ muscle: MuscleGroup, _ equipment: [String],
        side: Bool = false, _ cue: String, alt: [String]
    ) -> Exercise {
        Exercise(key: key, name: name, movementPattern: pattern, equipment: equipment, isPerSide: side,
                 isBodyweight: true, cue: cue, alternativeKeys: alt, muscle: muscle)
    }

    // swiftlint:disable function_body_length
    static func entries() -> [Exercise] {
        [
            // Pull
            x("weighted_pull_up", "Weighted pull-up", "vertical_pull", .back, ["pull_up_bar"],
              "Belt or vest. Log the added weight as the load.", alt: ["pull_up", "lat_pulldown"]),
            x("weighted_chin_up", "Weighted chin-up", "vertical_pull", .back, ["pull_up_bar"],
              "Palms facing you, belt or vest. Log the added weight.", alt: ["chin_up", "weighted_pull_up"]),
            x("muscle_up", "Muscle-up", "vertical_pull", .back, ["pull_up_bar"],
              "Pull hard to the chest, lean over the bar, press out.", alt: ["pull_up", "parallel_bar_dip"]),
            x("archer_pull_up", "Archer pull-up", "vertical_pull", .back, ["pull_up_bar"], side: true,
              "Per side. Pull toward one hand, the other arm stays long.", alt: ["pull_up"]),
            x("scapular_pull_up", "Scapular pull-up", "vertical_pull", .back, ["pull_up_bar"],
              "Arms straight, pull the shoulder blades down and back.", alt: ["negative_pull_up"]),
            x("towel_row", "Towel door row", "horizontal_pull", .back, ["bodyweight"],
              "Towel round a door handle, lean back, row to the ribs.", alt: ["inverted_row", "band_row"]),

            // Dips
            x("parallel_bar_dip", "Parallel-bar dip", "elbow_extension", .triceps, ["pull_up_bar"],
              "Lean slightly forward, lower until the shoulders pass the elbows.", alt: ["bench_dip", "machine_dip"]),
            x("weighted_dip", "Weighted dip", "elbow_extension", .triceps, ["pull_up_bar"],
              "Belt or vest. Log the added weight as the load.", alt: ["parallel_bar_dip", "machine_dip"]),

            // Push
            x("archer_push_up", "Archer push-up", "horizontal_push", .chest, ["bodyweight"], side: true,
              "Per side. Lower toward one hand, the other arm stays straight.", alt: ["wide_push_up", "push_up"]),
            x("pseudo_planche_push_up", "Pseudo planche push-up", "horizontal_push", .chest, ["bodyweight"],
              "Hands by the hips, lean forward over the wrists.", alt: ["push_up"]),
            x("clap_push_up", "Clap push-up", "horizontal_push", .chest, ["bodyweight"],
              "Push hard enough to leave the floor, land soft.", alt: ["push_up"]),
            x("one_arm_push_up", "One-arm push-up", "horizontal_push", .chest, ["bodyweight"], side: true,
              "Per arm. Feet wide, hips square to the floor.", alt: ["archer_push_up"]),
            x("elevated_pike_push_up", "Feet-elevated pike push-up", "vertical_push", .shoulders, ["bench", "bodyweight"],
              "Feet on a bench, hips high, head to the floor between the hands.", alt: ["pike_push_up"]),
            x("wall_handstand_push_up", "Wall handstand push-up", "vertical_push", .shoulders, ["bodyweight"],
              "Kick up to the wall, lower the head to a cushion, press.", alt: ["elevated_pike_push_up"]),
            x("wall_handstand_hold", "Wall handstand hold", "vertical_push", .shoulders, ["bodyweight"],
              "Chest to the wall, arms locked, push the floor away.", alt: ["pike_push_up"]),

            // Legs
            x("pistol_squat", "Pistol squat", "squat", .quads, ["bodyweight"], side: true,
              "Per leg. Free leg out front, sit all the way down.", alt: ["box_single_leg_squat"]),
            x("box_single_leg_squat", "Single-leg squat to box", "squat", .quads, ["bench", "bodyweight"], side: true,
              "Per leg. Sit back to the bench on one leg, stand without rocking.", alt: ["bodyweight_split_squat"]),
            x("shrimp_squat", "Shrimp squat", "lunge", .quads, ["bodyweight"], side: true,
              "Per leg. Hold the back foot, knee down to the floor.", alt: ["pistol_squat"]),
            x("skater_squat", "Skater squat", "lunge", .quads, ["bodyweight"], side: true,
              "Per leg. Back knee to the floor behind you, chest forward.", alt: ["bodyweight_split_squat"]),
            x("sissy_squat", "Sissy squat", "squat", .quads, ["bodyweight"],
              "Hold a support, knees forward, lean back in one line.", alt: ["wall_sit"]),
            x("jumping_lunge", "Jumping lunge", "power", .fullBody, ["bodyweight"],
              "Switch legs in the air, land soft with the knee over the foot.", alt: ["jump_squat"]),
            x("single_leg_hip_thrust", "Single-leg hip thrust", "hip_extension", .glutes, ["bench", "bodyweight"], side: true,
              "Per leg. Shoulders on the bench, drive through the heel.", alt: ["single_leg_glute_bridge"]),

            // Core
            x("l_sit", "L-sit", "core", .core, ["bodyweight"],
              "Hands on the floor or bars, legs straight out, shoulders down. Hold.", alt: ["hollow_hold"]),
            x("toes_to_bar", "Toes-to-bar", "core", .core, ["pull_up_bar"],
              "Hang, lats tight, bring the toes to the bar without swinging.", alt: ["hanging_leg_raise"]),
            x("dragon_flag", "Dragon flag", "core", .core, ["bench"],
              "Hold the bench behind the head, lower the straight body slowly.", alt: ["hollow_hold", "reverse_crunch"]),
        ]
    }
}
