# Fit.me

An iPhone workout coach. The journal of planned and actual training lives on the phone, the coach proposes changes and the user taps to apply them. The app starts with onboarding: a typed chat with the coach (on the user's ChatGPT plan) that ends with an editable About you profile, a measurable goal and a first gym week, written to the journal when the user accepts.

Specs: journal data model and coach spec, onboarding interview spec, and the clickable prototype (links in the project).

## Run it

Requires Xcode 16 or later (the project uses folder-synced groups) and iOS 17 or later.

1. Open `FitMe.xcodeproj`.
2. Pick an iPhone simulator and press Run. The app opens on onboarding: sign in with ChatGPT and talk to the coach. To look around without signing in, tap Explore with a sample user (four weeks of history and today's upper body session). Settings has Redo onboarding.
3. To run on your own iPhone, choose your team under Signing & Capabilities for the FitMe target. HealthKit is already in the entitlements.

Tests: `Cmd-U` in Xcode, or

```
xcodebuild test -project FitMe.xcodeproj -scheme FitMe -destination 'platform=iOS Simulator,name=iPhone 16'
```

## Layout

| Folder | What's in it |
|---|---|
| `FitMe/Model` | SwiftData records: `Session`, `ExerciseEntry`, `WorkoutSet` (planned, target and actual side by side), `Exercise`, `Goal`, `Schedule`, `EquipmentProfile`, `Restriction`, `Profile`, `ChangeRecord` |
| `FitMe/Journal` | `Journal`, the only code that changes the journal. Every change appends a `ChangeRecord` (who, what, why, scope). Undo writes a new record. Apple Health import and merge by time overlap. |
| `FitMe/Metrics` | Pure functions: volume, Epley e1RM, records, goal progress, adherence, weekly load, streak, recovery flags |
| `FitMe/Health` | `HealthService`: read-only HealthKit access for workouts, sleep, resting heart rate, HRV, steps, energy, body mass, body fat, VO2 max, with 28-day baselines |
| `FitMe/Design` | `Theme`: colour, type, spacing and radius tokens. Screens read only from here, so the design system can be swapped in one place. |
| `FitMe/Views` | Today, Workout (set logging, rest timer, finish), Recap (also any past day, editable), Plan, Progress |
| `FitMe/Onboarding` | Onboarding chat, facts checklist, prompts, plan proposal and its validator, proposal screen |
| `FitMe/Sample` | Exercise catalog (seeded at launch) and the optional sample user |

## Decisions carried from the spec

- Kilograms only. Dumbbell load is the total of both dumbbells; one-arm exercises log the single dumbbell and reps per side.
- Warm-up sets (W1, W2) then working sets (1, 2, 3). Warm-ups never count toward metrics.
- Optional reps in reserve (0 to 4) on working sets.
- Planned values are frozen; targets can be revised; actuals are logged. Any past day can be edited, and every edit is kept in the change history.
- Gym sessions are coached; other sports are logged (from Apple Health) for load management only.
- Apple Health is the only health source. Fitbit users sync into it.
