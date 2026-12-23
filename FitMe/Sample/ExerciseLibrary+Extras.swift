import Foundation

/// Pre-workout mobility, post-workout stretches and cardio, so the coach can plan a whole
/// session and not only the lifting. All are logged in reps or time, never load.
/// Keys are stable like the rest of the library.
///
/// Cardio machines (treadmill, bike, rower…) use the "machines" equipment word, so any gym
/// with machines has them without asking onboarding again.
@MainActor
enum ExerciseExtras {
    private static func m(
        _ key: String, _ name: String, _ muscle: MuscleGroup, eq equipment: [String] = ["bodyweight"],
        side: Bool = false, _ cue: String, alt: [String]
    ) -> Exercise {
        Exercise(key: key, name: name, movementPattern: "dynamic_mobility", equipment: equipment, isPerSide: side,
                 isBodyweight: true, cue: cue, alternativeKeys: alt, muscle: muscle, kind: .mobility)
    }

    private static func s(
        _ key: String, _ name: String, _ muscle: MuscleGroup, eq equipment: [String] = ["bodyweight"],
        side: Bool = false, _ cue: String, alt: [String]
    ) -> Exercise {
        Exercise(key: key, name: name, movementPattern: "static_stretch", equipment: equipment, isPerSide: side,
                 isBodyweight: true, cue: cue, alternativeKeys: alt, muscle: muscle, kind: .stretch)
    }

    private static func c(
        _ key: String, _ name: String, _ equipment: [String], _ cue: String, alt: [String]
    ) -> Exercise {
        Exercise(key: key, name: name, movementPattern: "cardio", equipment: equipment, isBodyweight: true,
                 cue: cue, alternativeKeys: alt, muscle: .fullBody, kind: .cardio)
    }

    // swiftlint:disable function_body_length
    static func entries() -> [Exercise] {
        [
            // Pre-workout: dynamic mobility, done for reps or a short time.
            m("leg_swing_front", "Front-to-back leg swing", .hamstrings, side: true,
              "Per leg. Hold something, swing loose and a little higher each time.", alt: ["leg_swing_side"]),
            m("leg_swing_side", "Side-to-side leg swing", .glutes, side: true,
              "Per leg. Swing across the body and out, hips square.", alt: ["leg_swing_front"]),
            m("hip_circle", "Standing hip circle", .glutes, side: true,
              "Per leg. Knee up, open it out in a big slow circle.", alt: ["hip_90_90_switch"]),
            m("hip_90_90_switch", "90/90 hip switch", .glutes,
              "Sit tall, both knees bent at 90, rotate the knees side to side.", alt: ["hip_circle"]),
            m("worlds_greatest_stretch", "World's greatest stretch", .fullBody, side: true,
              "Per side. Lunge, elbow to the instep, then rotate the arm to the sky.", alt: ["walking_lunge_twist"]),
            m("walking_lunge_twist", "Walking lunge with twist", .quads,
              "Step into a lunge, turn the chest over the front knee.", alt: ["worlds_greatest_stretch"]),
            m("inchworm", "Inchworm", .hamstrings,
              "Walk the hands out to a plank and back, legs as straight as is easy.", alt: ["walking_toe_touch"]),
            m("walking_toe_touch", "Walking toe touch", .hamstrings,
              "Kick a straight leg up, reach the opposite hand toward it.", alt: ["inchworm"]),
            m("cat_cow", "Cat-cow", .back,
              "On hands and knees, round the back up, then let it sag. Slow.", alt: ["thoracic_rotation"]),
            m("thoracic_rotation", "Open book rotation", .back, side: true,
              "Per side. Lie on your side, knees bent, open the top arm across.", alt: ["cat_cow"]),
            m("band_external_rotation", "Band external rotation", .shoulders, eq: ["bands"], side: true,
              "Per side. Elbow tucked at the side, rotate the hand out slowly.", alt: ["band_pull_apart", "arm_circle"]),
            m("arm_circle", "Arm circles", .shoulders,
              "Small to big circles, forwards then backwards.", alt: ["band_dislocate"]),
            m("band_dislocate", "Band pass-through", .shoulders, eq: ["bands"],
              "Wide grip, straight arms over the head and behind, then back.", alt: ["arm_circle"]),
            m("scap_push_up", "Scapula push-up", .shoulders,
              "Plank on the hands, arms straight, let the chest sink then push it away.", alt: ["arm_circle"]),
            m("bodyweight_good_morning", "Bodyweight good morning", .hamstrings,
              "Hands on the hips, push the hips back with a flat back.", alt: ["inchworm"]),
            m("ankle_rock", "Knee-to-wall ankle rock", .calves, side: true,
              "Per leg. Foot a hand's length from the wall, knee to the wall, heel down.", alt: ["leg_swing_front"]),
            m("glute_bridge_march", "Glute bridge march", .glutes,
              "Hold a bridge, lift one foot at a time without the hips dropping.", alt: ["hip_90_90_switch"]),
            m("prisoner_squat", "Prisoner squat", .quads,
              "Hands behind the head, slow squat to a comfortable depth.", alt: ["walking_lunge_twist"]),
            m("lateral_shuffle", "Lateral shuffle", .fullBody,
              "Low and light on the feet, a few steps each way.", alt: ["jumping_jack"]),
            m("jumping_jack", "Jumping jacks", .fullBody,
              "Easy rhythm, just enough to get warm.", alt: ["lateral_shuffle"]),

            // Post-workout: static holds, done for time.
            s("standing_quad_stretch", "Standing quad stretch", .quads, side: true,
              "Per leg. Heel to the glute, knees together, hips forward.", alt: ["couch_stretch"]),
            s("couch_stretch", "Couch stretch", .quads, eq: ["bench", "bodyweight"], side: true,
              "Per leg. Back knee by the bench, foot up on it, squeeze the glute.", alt: ["standing_quad_stretch"]),
            s("kneeling_hip_flexor_stretch", "Kneeling hip flexor stretch", .glutes, side: true,
              "Per side. Tuck the pelvis under, shift forward a little.", alt: ["couch_stretch"]),
            s("seated_hamstring_stretch", "Seated hamstring stretch", .hamstrings, side: true,
              "Per leg. One leg long, fold forward from the hips with a long back.", alt: ["supine_hamstring_stretch"]),
            s("supine_hamstring_stretch", "Lying hamstring stretch", .hamstrings, eq: ["bands", "bodyweight"], side: true,
              "Per leg. Band around the foot, raise the straight leg until it pulls.", alt: ["seated_hamstring_stretch"]),
            s("figure_four_stretch", "Figure-four glute stretch", .glutes, side: true,
              "Per side. On your back, ankle over the knee, pull the thigh in.", alt: ["pigeon_stretch"]),
            s("pigeon_stretch", "Pigeon stretch", .glutes, side: true,
              "Per side. Front shin across, back leg long, sink the hips.", alt: ["figure_four_stretch"]),
            s("butterfly_stretch", "Butterfly stretch", .glutes,
              "Soles together, sit tall, let the knees drop.", alt: ["frog_stretch"]),
            s("frog_stretch", "Frog stretch", .glutes,
              "Knees wide on the floor, rock the hips gently back.", alt: ["butterfly_stretch"]),
            s("calf_wall_stretch", "Wall calf stretch", .calves, side: true,
              "Per leg. Back leg straight, heel down, lean into the wall.", alt: ["ankle_rock"]),
            s("childs_pose", "Child's pose", .back,
              "Knees wide, sit back on the heels, arms long.", alt: ["lat_stretch"]),
            s("lat_stretch", "Kneeling lat stretch", .back, eq: ["bench", "bodyweight"],
              "Elbows on the bench, sit the hips back, head between the arms.", alt: ["childs_pose"]),
            s("doorway_chest_stretch", "Doorway chest stretch", .chest, side: true,
              "Per side. Forearm on the frame at shoulder height, step through.", alt: ["floor_chest_opener"]),
            s("floor_chest_opener", "Lying chest opener", .chest,
              "Lie on a rolled towel along the spine, arms out wide.", alt: ["doorway_chest_stretch"]),
            s("cross_body_shoulder_stretch", "Cross-body shoulder stretch", .shoulders, side: true,
              "Per arm. Pull the straight arm across the chest, shoulder down.", alt: ["sleeper_stretch"]),
            s("sleeper_stretch", "Sleeper stretch", .shoulders, side: true,
              "Per arm. Lie on the side, gently press the forearm toward the floor.", alt: ["cross_body_shoulder_stretch"]),
            s("overhead_triceps_stretch", "Overhead triceps stretch", .triceps, side: true,
              "Per arm. Hand down the back, ease the elbow back with the other hand.", alt: ["cross_body_shoulder_stretch"]),
            s("wrist_flexor_stretch", "Wrist flexor stretch", .biceps, side: true,
              "Per arm. Arm straight, palm up, gently pull the fingers down and back.", alt: ["wrist_extensor_stretch"]),
            s("wrist_extensor_stretch", "Wrist extensor stretch", .biceps, side: true,
              "Per arm. Arm straight, palm down, gently pull the back of the hand toward you.", alt: ["wrist_flexor_stretch"]),
            s("biceps_wall_stretch", "Wall biceps stretch", .biceps, side: true,
              "Per arm. Palm on the wall behind you, turn the body away.", alt: ["doorway_chest_stretch"]),
            s("cobra_stretch", "Cobra stretch", .core,
              "Lie face down, press the chest up, hips stay down.", alt: ["childs_pose"]),
            s("supine_twist", "Lying spinal twist", .back, side: true,
              "Per side. Knees fall to one side, shoulders stay down.", alt: ["childs_pose"]),
            s("neck_side_stretch", "Neck side stretch", .shoulders, side: true,
              "Per side. Ear toward the shoulder, the other shoulder stays down.", alt: ["cross_body_shoulder_stretch"]),

            // Cardio: steady minutes or intervals.
            c("treadmill_walk", "Incline treadmill walk", ["machines"],
              "Brisk walk on an incline, hands off the rails.", alt: ["treadmill_run", "stair_climber"]),
            c("treadmill_run", "Treadmill run", ["machines"],
              "Relaxed shoulders, short quick steps.", alt: ["treadmill_walk", "outdoor_run"]),
            c("stationary_bike", "Stationary bike", ["machines"],
              "Seat at hip height, a smooth steady cadence.", alt: ["air_bike", "elliptical"]),
            c("air_bike", "Air bike", ["machines"],
              "Push and pull with arms and legs together.", alt: ["stationary_bike", "rowing_machine"]),
            c("rowing_machine", "Rowing machine", ["machines"],
              "Legs, then lean back, then arms; reverse on the way in.", alt: ["stationary_bike", "ski_erg"]),
            c("ski_erg", "Ski erg", ["machines"],
              "Hinge and pull the handles down past the thighs.", alt: ["rowing_machine"]),
            c("elliptical", "Elliptical", ["machines"],
              "Stand tall, push through the whole foot.", alt: ["stationary_bike", "treadmill_walk"]),
            c("stair_climber", "Stair climber", ["machines"],
              "Whole foot on the step, light hands on the rail.", alt: ["treadmill_walk"]),
            c("jump_rope", "Jump rope", ["bodyweight"],
              "Small bounces on the balls of the feet, wrists turn the rope.", alt: ["jumping_jack"]),
            c("brisk_walk", "Brisk walk", ["bodyweight"],
              "Fast enough that talking takes a little effort.", alt: ["outdoor_run"]),
            c("outdoor_run", "Easy run", ["bodyweight"],
              "Easy pace you could hold a conversation at.", alt: ["brisk_walk", "treadmill_run"]),
            c("shadow_boxing", "Shadow boxing", ["bodyweight"],
              "Light on the feet, hands up, steady punches.", alt: ["jump_rope"]),
        ]
    }
    // swiftlint:enable function_body_length
}
