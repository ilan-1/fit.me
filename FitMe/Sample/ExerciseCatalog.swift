import Foundation
import SwiftData

/// The exercises the coach can plan from. Seeded into the journal at launch;
/// new keys are added on update and existing rows are left alone, so history keeps its links.
///
/// Equipment words are a fixed vocabulary (`ExerciseCatalogVocabulary`) shared with onboarding
/// and the equipment profile. An exercise is available only when the profile has all of its equipment.
@MainActor
enum ExerciseCatalog {
    /// Inserts any catalog exercise the journal does not have yet. Returns every catalog exercise by key.
    @discardableResult
    static func ensure(in context: ModelContext) -> [String: Exercise] {
        let existing = (try? context.fetch(FetchDescriptor<Exercise>())) ?? []
        var byKey = Dictionary(existing.map { ($0.key, $0) }) { a, _ in a }
        for exercise in entries() {
            if let old = byKey[exercise.key] {
                // Rows saved before the library have no muscle yet.
                if old.muscleRaw.isEmpty { old.muscleRaw = exercise.muscleRaw }
                continue
            }
            context.insert(exercise)
            byKey[exercise.key] = exercise
        }
        return byKey
    }

    /// A fresh, unsaved copy of the catalog.
    static func make() -> [String: Exercise] {
        Dictionary(uniqueKeysWithValues: entries().map { ($0.key, $0) })
    }

    // swiftlint:disable function_body_length
    static func entries() -> [Exercise] {
        let all = core() + ExerciseLibrary.entries() + ExerciseCalisthenics.entries() + ExerciseExtras.entries()
        for e in all where e.muscleRaw.isEmpty {
            e.muscleRaw = (muscleOverrides[e.key] ?? MuscleGroup.from(pattern: e.movementPattern)).rawValue
        }
        return all
    }

    /// Core exercises whose pattern alone would give the wrong muscle.
    private static let muscleOverrides: [String: MuscleGroup] = [
        "glute_bridge": .glutes, "barbell_hip_thrust": .glutes, "kb_swing": .glutes,
        "barbell_deadlift": .back, "cable_face_pull": .shoulders,
    ]

    private static func core() -> [Exercise] {
        [
            // The first eleven are the original sample catalog; keep their alternatives as they are.
            Exercise(key: "db_shoulder_press", name: "Dumbbell shoulder press", movementPattern: "vertical_push",
                     equipment: ["dumbbells", "bench"], cue: "Ribs down, press up and slightly back.",
                     alternativeKeys: ["half_kneeling_press"]),
            Exercise(key: "half_kneeling_press", name: "Half-kneeling one-arm press", movementPattern: "vertical_push",
                     equipment: ["dumbbells"], isPerSide: true, cue: "Per arm. Squeeze the glute of the down knee.",
                     alternativeKeys: ["db_shoulder_press"]),
            Exercise(key: "seated_cable_row", name: "Seated cable row", movementPattern: "horizontal_pull",
                     equipment: ["cable"], cue: "Pull to the belly button, pause one second.",
                     alternativeKeys: ["one_arm_db_row"]),
            Exercise(key: "one_arm_db_row", name: "One-arm dumbbell row", movementPattern: "horizontal_pull",
                     equipment: ["dumbbells", "bench"], isPerSide: true, cue: "Per arm. Hand and knee on the bench.",
                     alternativeKeys: ["seated_cable_row"]),
            Exercise(key: "db_bench_press", name: "Dumbbell bench press", movementPattern: "horizontal_push",
                     equipment: ["dumbbells", "bench"], cue: "Shoulder blades pinned, elbows at 45 degrees.",
                     alternativeKeys: ["incline_push_up"]),
            Exercise(key: "incline_push_up", name: "Incline push-up", movementPattern: "horizontal_push",
                     equipment: ["bench", "bodyweight"], isBodyweight: true, cue: "Hands on the bench, body in one straight line.",
                     alternativeKeys: ["knee_push_up"]),
            Exercise(key: "knee_push_up", name: "Knee push-up", movementPattern: "horizontal_push",
                     equipment: ["bodyweight"], isBodyweight: true, cue: "Knees on a mat, one straight line from knees to head.",
                     alternativeKeys: ["incline_push_up"]),
            Exercise(key: "goblet_squat", name: "Goblet squat", movementPattern: "squat",
                     equipment: ["dumbbells"], cue: "Elbows inside knees, chest tall.",
                     alternativeKeys: ["db_split_squat"]),
            Exercise(key: "db_split_squat", name: "Dumbbell split squat", movementPattern: "squat",
                     equipment: ["dumbbells"], isPerSide: true, cue: "Per leg. Back knee drops straight down.",
                     alternativeKeys: ["goblet_squat"]),
            Exercise(key: "db_romanian_deadlift", name: "Dumbbell Romanian deadlift", movementPattern: "hinge",
                     equipment: ["dumbbells"], cue: "Soft knees, push the hips back, long spine.",
                     alternativeKeys: ["glute_bridge"]),
            Exercise(key: "glute_bridge", name: "Glute bridge", movementPattern: "hinge",
                     equipment: ["bodyweight"], isBodyweight: true, cue: "Drive through the heels, squeeze at the top.",
                     alternativeKeys: ["db_romanian_deadlift"]),

            // Barbell
            Exercise(key: "barbell_back_squat", name: "Barbell back squat", movementPattern: "squat",
                     equipment: ["barbell", "rack"], cue: "Brace, sit between the hips, knees follow the toes.",
                     alternativeKeys: ["goblet_squat", "leg_press"]),
            Exercise(key: "barbell_bench_press", name: "Barbell bench press", movementPattern: "horizontal_push",
                     equipment: ["barbell", "rack", "bench"], cue: "Feet down, shoulder blades back, bar to the lower chest.",
                     alternativeKeys: ["db_bench_press", "machine_chest_press"]),
            Exercise(key: "barbell_deadlift", name: "Barbell deadlift", movementPattern: "hinge",
                     equipment: ["barbell"], cue: "Bar over mid-foot, push the floor away, lock out tall.",
                     alternativeKeys: ["barbell_rdl", "db_romanian_deadlift"]),
            Exercise(key: "barbell_rdl", name: "Barbell Romanian deadlift", movementPattern: "hinge",
                     equipment: ["barbell"], cue: "Bar close to the legs, hips back until the hamstrings stretch.",
                     alternativeKeys: ["db_romanian_deadlift"]),
            Exercise(key: "barbell_overhead_press", name: "Barbell overhead press", movementPattern: "vertical_push",
                     equipment: ["barbell", "rack"], cue: "Squeeze glutes, press the bar in a straight line over mid-foot.",
                     alternativeKeys: ["db_shoulder_press"]),
            Exercise(key: "barbell_row", name: "Barbell row", movementPattern: "horizontal_pull",
                     equipment: ["barbell"], cue: "Hinge to 45 degrees, pull to the lower ribs.",
                     alternativeKeys: ["one_arm_db_row", "seated_cable_row"]),
            Exercise(key: "barbell_hip_thrust", name: "Barbell hip thrust", movementPattern: "hinge",
                     equipment: ["barbell", "bench"], cue: "Shoulders on the bench, chin tucked, lock the hips out.",
                     alternativeKeys: ["glute_bridge"]),

            // Dumbbell
            Exercise(key: "incline_db_press", name: "Incline dumbbell press", movementPattern: "horizontal_push",
                     equipment: ["dumbbells", "bench"], cue: "Bench at 30 degrees, press up over the upper chest.",
                     alternativeKeys: ["db_bench_press"]),
            Exercise(key: "db_floor_press", name: "Dumbbell floor press", movementPattern: "horizontal_push",
                     equipment: ["dumbbells"], cue: "Upper arms touch the floor, then press.",
                     alternativeKeys: ["push_up"]),
            Exercise(key: "db_reverse_lunge", name: "Dumbbell reverse lunge", movementPattern: "lunge",
                     equipment: ["dumbbells"], isPerSide: true, cue: "Per leg. Step back, front shin stays upright.",
                     alternativeKeys: ["db_split_squat", "db_step_up"]),
            Exercise(key: "db_step_up", name: "Dumbbell step-up", movementPattern: "lunge",
                     equipment: ["dumbbells", "bench"], isPerSide: true, cue: "Per leg. Drive through the top foot only.",
                     alternativeKeys: ["db_reverse_lunge"]),
            Exercise(key: "db_lateral_raise", name: "Dumbbell lateral raise", movementPattern: "shoulder_raise",
                     equipment: ["dumbbells"], cue: "Lead with the elbows, stop at shoulder height.",
                     alternativeKeys: ["cable_lateral_raise"]),
            Exercise(key: "db_curl", name: "Dumbbell curl", movementPattern: "elbow_flexion",
                     equipment: ["dumbbells"], cue: "Elbows still, no swing.",
                     alternativeKeys: ["cable_curl"]),
            Exercise(key: "db_calf_raise", name: "Dumbbell calf raise", movementPattern: "calf",
                     equipment: ["dumbbells"], cue: "Full stretch at the bottom, pause at the top.",
                     alternativeKeys: ["bodyweight_calf_raise"]),

            // Cable and machines
            Exercise(key: "lat_pulldown", name: "Lat pulldown", movementPattern: "vertical_pull",
                     equipment: ["cable"], cue: "Chest up, pull the bar to the top of the chest.",
                     alternativeKeys: ["pull_up", "one_arm_db_row"]),
            Exercise(key: "cable_face_pull", name: "Cable face pull", movementPattern: "rear_delt",
                     equipment: ["cable"], cue: "Rope to the eyes, elbows high, squeeze the shoulder blades.",
                     alternativeKeys: ["band_pull_apart"]),
            Exercise(key: "cable_lateral_raise", name: "Cable lateral raise", movementPattern: "shoulder_raise",
                     equipment: ["cable"], isPerSide: true, cue: "Per arm. Slow on the way down.",
                     alternativeKeys: ["db_lateral_raise"]),
            Exercise(key: "cable_triceps_pushdown", name: "Cable triceps pushdown", movementPattern: "elbow_extension",
                     equipment: ["cable"], cue: "Elbows pinned to the sides, lock out.",
                     alternativeKeys: ["bench_dip"]),
            Exercise(key: "cable_curl", name: "Cable curl", movementPattern: "elbow_flexion",
                     equipment: ["cable"], cue: "Elbows still, squeeze at the top.",
                     alternativeKeys: ["db_curl"]),
            Exercise(key: "pallof_press", name: "Pallof press", movementPattern: "core",
                     equipment: ["cable"], isPerSide: true, cue: "Per side. Press out and don't let the cable turn you.",
                     alternativeKeys: ["dead_bug"]),
            Exercise(key: "leg_press", name: "Leg press", movementPattern: "squat",
                     equipment: ["machines"], cue: "Lower back stays on the pad, knees follow the toes.",
                     alternativeKeys: ["goblet_squat", "barbell_back_squat"]),
            Exercise(key: "leg_curl", name: "Leg curl", movementPattern: "knee_flexion",
                     equipment: ["machines"], cue: "Hips down, slow on the way back.",
                     alternativeKeys: ["db_romanian_deadlift"]),
            Exercise(key: "leg_extension", name: "Leg extension", movementPattern: "knee_extension",
                     equipment: ["machines"], cue: "Pause at the top, control the lowering.",
                     alternativeKeys: ["db_split_squat"]),
            Exercise(key: "machine_chest_press", name: "Machine chest press", movementPattern: "horizontal_push",
                     equipment: ["machines"], cue: "Handles at mid-chest, press without locking hard.",
                     alternativeKeys: ["db_bench_press"]),

            // Kettlebells and bands
            Exercise(key: "kb_swing", name: "Kettlebell swing", movementPattern: "hinge",
                     equipment: ["kettlebells"], cue: "Snap the hips, the arms just guide the bell.",
                     alternativeKeys: ["db_romanian_deadlift", "glute_bridge"]),
            Exercise(key: "kb_goblet_squat", name: "Kettlebell goblet squat", movementPattern: "squat",
                     equipment: ["kettlebells"], cue: "Bell at the chest, sit down between the heels.",
                     alternativeKeys: ["goblet_squat", "bodyweight_squat"]),
            Exercise(key: "band_pull_apart", name: "Band pull-apart", movementPattern: "rear_delt",
                     equipment: ["bands"], isBodyweight: true, cue: "Straight arms, pull the band to the chest.",
                     alternativeKeys: ["cable_face_pull"]),

            // Body weight and bars
            Exercise(key: "pull_up", name: "Pull-up", movementPattern: "vertical_pull",
                     equipment: ["pull_up_bar"], isBodyweight: true, cue: "Full hang, chest to the bar.",
                     alternativeKeys: ["lat_pulldown", "chin_up"]),
            Exercise(key: "chin_up", name: "Chin-up", movementPattern: "vertical_pull",
                     equipment: ["pull_up_bar"], isBodyweight: true, cue: "Palms facing you, chin over the bar.",
                     alternativeKeys: ["pull_up", "lat_pulldown"]),
            Exercise(key: "hanging_knee_raise", name: "Hanging knee raise", movementPattern: "core",
                     equipment: ["pull_up_bar"], isBodyweight: true, cue: "No swing, curl the pelvis up.",
                     alternativeKeys: ["dead_bug"]),
            Exercise(key: "push_up", name: "Push-up", movementPattern: "horizontal_push",
                     equipment: ["bodyweight"], isBodyweight: true, cue: "One straight line, chest to a fist from the floor.",
                     alternativeKeys: ["incline_push_up", "knee_push_up"]),
            Exercise(key: "bench_dip", name: "Bench dip", movementPattern: "elbow_extension",
                     equipment: ["bench"], isBodyweight: true, cue: "Shoulders down, elbows point back.",
                     alternativeKeys: ["cable_triceps_pushdown"]),
            Exercise(key: "bodyweight_squat", name: "Bodyweight squat", movementPattern: "squat",
                     equipment: ["bodyweight"], isBodyweight: true, cue: "Arms forward, sit down between the heels.",
                     alternativeKeys: ["goblet_squat"]),
            Exercise(key: "dead_bug", name: "Dead bug", movementPattern: "core",
                     equipment: ["bodyweight"], isPerSide: true, isBodyweight: true, cue: "Per side. Lower back pressed into the floor.",
                     alternativeKeys: ["pallof_press"]),
            Exercise(key: "bodyweight_calf_raise", name: "Calf raise", movementPattern: "calf",
                     equipment: ["bodyweight"], isBodyweight: true, cue: "On a step, full stretch and pause at the top.",
                     alternativeKeys: ["db_calf_raise"]),
        ]
    }
    // swiftlint:enable function_body_length
}
