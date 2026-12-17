# Tonnage QA audit — Dec 15, 2026

A full pass through the app as a user, on iPhone 18 Pro Max (simulator, iOS 27, demo data via `-uitesting`).
Each finding has a severity, what happened, and its status.

Severity: **P0** crash or data loss · **P1** broken feature or wrong data · **P2** confusing UX · **P3** polish (spacing, sizing, copy).

**Summary:** 39 findings: 1 P0, 2 P1, 10 P2, 26 P3. 36 fixed; 3 needed no change (M2 demo data only, T16 icon colour by design, D5 intentional program names).

## Today tab

| # | Sev | Finding | Status |
|---|-----|---------|--------|
| T1 | P0 | Block menu → "Deload this week" crashes the app (`ExerciseLogCard.previousRPE` indexes past the end when deload trims sets while a card is open). | Fixed: bounds check |
| T2 | P3 | Block menu copy is inconsistent: "Plan block 02 (Coach)", "Re-plan This Block (Coach)" (title case). | Fixed: "Plan block 02 with Coach", "Re-plan this block with Coach" |
| T3 | P2 | When a deload is on, nothing at the top of Today says so: the header still reads "Week 4 · Peak", the hero "Week 4 of 5". The only sign is a banner below the fold. | Fixed: week line reads "Week 4 · Early deload · ~60% loads, 4–5 reps in reserve"; hero, player and finish screen read "Week 4 · Deload" |
| T4 | P3 | Deload banner is a lime-tinted outlined box, unlike the other cards (fill only, no outline). | Fixed: plain card fill; the welcome-back card got the same treatment |
| T5 | P2 | In a deload the card's meta line still shows the normal target ("3→2→2 left") while the Coach's call says "leave 4–5 in reserve". | Fixed: card and player show "4–5 left" in deload weeks |
| T6 | P1 | In a deload, logging an easy set cued "Add 5 lb · tap → 90 lb", contradicting the deload. | Fixed: deload weeks (early or W5) hold with "Deload — keep it light"; core test added |
| T7 | P1 | Edit prescription: changing sets 3 → 4 updated the text ("4 × 5–7") but today's card kept 3 rows and "1/3". | Fixed: rows are added (copying the last) or trailing unlogged sets removed to match; logged sets, warm-ups and drop sets are never removed |
| T8 | P3 | Reps-left menu has no title; "Skip" at the top reads like "skip the set". | Fixed (card and player): titled "Reps left in the tank"; "Skip" became "Don't record effort" at the bottom |
| T9 | P2 | Plate calculator opens at half height with "Use 85 lb" below the fold. | Fixed: button pinned to the bottom of the sheet |
| T10 | P3 | Plate calculator: Target and Bar fields are different widths (labels not aligned); plate labels "10 10" still monospaced; "Plate Calculator", "Per Side" in title case; "loaded · per bar" is unclear. | Fixed: fixed-width fields, proportional digits, sentence case, "total on the bar" |
| T11 | P2 | Edit prescription speaks RPE ("RPE Target 7→8→8") while the rest of the app speaks reps left ("3→2→2 left"). | Fixed: field is "Reps left per set" (e.g. 3→2→2), converted to RPE on save; an untouched field keeps the stored value exactly. Core test added |
| T12 | P3 | Edit prescription: Compound/Cardio are rounded rectangles, not pills; "Sets" label sits inline while other field labels sit above; title-case labels. | Fixed |
| T13 | P3 | Rest bar has a lime outline, unlike the other surfaces. | Fixed: soft shadow instead, so it still lifts off the cards it floats over |
| T14 | P2 | After a swap, the new lift has no history so its sets start at 0 lb with no hint to set a weight. | Fixed: card and player say "New lift: set a starting weight…" (aiming for 4–5 reps left in a deload) |
| T15 | P3 | Day-type control reads "Active Rest", "Full Rest" (title case). | Fixed |
| T16 | P3 | Recovery sheet: the Insights card had an outline and an orange icon. | Outline fixed. The orange is the design system's `warning` token, used on purpose for caution insights: no change |

Checked and working: block menu opens; early deload applies ~60% loads (145 → 85 lb) and can be ended; ticking a set starts rest and updates Sets / Reps / Volume correctly (1 · 5 · 425 lb = 85 × 5); week bars pick up today's set; plate calculator math (45 bar + 2 × 10 per side = 85) and "Use 85 lb"; Edit prescription saves; Swap (Front Squat) replaces the lift and shows the muscle comparison; the How-to sheet opens and closes; Warm-up ramp adds 3 warm-ups (45 × 10, 50 × 5, 70 × 3) ahead of the work sets; the Recovery sheet opens with all charts.

## Workout player

| # | Sev | Finding | Status |
|---|-----|---------|--------|
| P1 | P2 | A 0 lb set showed "BW" (bodyweight) even for a barbell lift (Front Squat after a swap). | Fixed: "BW" only for bodyweight moves (push-ups, pull-ups, dips, planks…), otherwise "0 lb" |
| P2 | P3 | "Up next · Front Squat, 2 more" repeated what "Set 1 of 3" above it already said. | Fixed: now names the next lift, e.g. "After this · Romanian Deadlift" |
| P3 | P2 | The elapsed clock ran from opening the player, then jumped back to 0:00 when the first set was logged. | Fixed: counts from whichever is earlier, so it never goes backwards |
| P4 | P2 | "Finish" with 1 of 19 sets done ended the workout straight away, with no way back. | Fixed: asks "Finish with 1 of 19 sets logged?" with Finish workout / Keep going |
| P5 | P3 | Finish screen said "1 sets" / "5 reps" under tiles already labelled Sets and Reps. | Fixed: unit dropped |
| P6 | P3 | Deload week: the "Last time 145 × 5" chip offers last week's full load. | Fixed: hidden in deload weeks, in the player and on the cards' "Last wk" lines |

Checked and working: Start opens on the right set at the deload load (85 lb); reps-left picks; ✓ logs and starts rest (3:00); +15 s extends to 3:15; Skip rest; Finish → summary (time, volume 425 lb, 1 set, 5 reps, 4-week streak, effort 1–5); Done returns to Today, which shows the day ✓ and "In progress · 5% done · Resume".

## Coach tab

| # | Sev | Finding | Status |
|---|-----|---------|--------|
| C1 | P2 | Quota note says "add your own key in Settings"; that tab is now "You". Same in four error messages. | Fixed: "under You" |
| C2 | P3 | Quota note ran nearly to the screen edges. | Fixed: inset |
| C3 | P3 | "1 free Coach messages left". | Fixed: plural |

Not tested: sending a message. It calls the live Anthropic API on the shared or personal key, so I left it alone.

## Move tab

| # | Sev | Finding | Status |
|---|-----|---------|--------|
| M1 | P3 | Log activity: Duration and Distance fields start at different positions because the labels differ in width. | Fixed: labels above fields, like Notes |
| M2 | P3 | Seeded activities show "at 12:00 AM". | Demo data only; real entries keep their time |

Checked and working: Quick add → Walk opens Log activity with now as the date and time; Save adds "Walk · Tue, Dec 15 at 8:56 PM · 30 min" to the top of Recent; the You tab's count went from 4 to 5 activities.

## Progress tab

| # | Sev | Finding | Status |
|---|-----|---------|--------|
| D1 | P2 | "2-day streak" here vs "4-week streak" on the finish screen: two different counts both called a streak. | Fixed: this tile now reads "2 days in a row · Training without a full rest day" |
| D2 | P3 | "1 hard sets this week". | Fixed: plural |
| D3 | P3 | Headline "Block 01:" with a trailing colon. | Fixed |
| D4 | P3 | Card titles in title case: "This Week", "PR Moments", "Weekly Volume", "Strength Standards", "Body Measurements", and others. | Fixed: sentence case |
| D5 | P3 | PR list shows names like "Front Squat / Goblet Squat". | No change: these are "do either" slots in the shipped Upper/Lower program, not demo data. Renaming them would split existing users' history for those lifts |

Checked and working: the today's logged set shows in This week (1 session, 1 set, 425 lb); block totals, adherence (13 of 20, 65%) and the PR list render.

## You tab

| # | Sev | Finding | Status |
|---|-----|---------|--------|
| Y1 | P3 | Apple Health and Feedback descriptions were large callout text; every other card uses small caption text. | Fixed |
| Y2 | P3 | Rest timer steppers labelled "time" under the value. | Fixed: "rest" (other uses say "min:sec") |
| Y3 | P3 | Connect Apple Health and Connect Oura were two lime primary buttons stacked. | Fixed: Oura is secondary; its loading spinner now shows on either style |
| Y4 | P3 | Training reminders: the description sat below the red warning, at the bottom of the card. | Fixed: under the title, as on other cards |
| Y5 | P3 | "Anthropic API Key", "Key Set", "No Key" in title case. | Fixed |

Not tested: Export, Import, CSV export and Reset all data (they open share sheets or wipe the simulator's data), Connect Apple Health and Oura (system and OAuth prompts), Send feedback (opens Mail).

## App-wide

| # | Sev | Finding | Status |
|---|-----|---------|--------|
| A1 | P3 | Cards on Progress, Move, You, Recovery, Body and the sheets had hairline outlines; Today's cards don't. | Fixed: fill only everywhere. Outlines stay only over photos in the player, where they separate glass from the image |
| A2 | P3 | Leftover title case across sheets ("How To", "Muscles Worked", "Log Activity", "Quick Add", "Use This Plan", "Session Notes", "Add Note"…). | Fixed: sentence case |

## Open

None. The P1 bodyweight check now uses the existing equipment classifier (`ExerciseLibrary.equipment(for:)`) rather than a separate keyword list.
