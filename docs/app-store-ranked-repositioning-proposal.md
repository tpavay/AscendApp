# App Store listing proposal: ranked repositioning

Locale: en-US.
Status: **proposal**, not applied.

This file is a proposal for issue [#439](https://github.com/tpavay/AscendApp/issues/439).
Nothing here has been written to App Store Connect.
Firstmate owns App Store Connect metadata and applies it.

Repositioned from racing to ranked on 2026-10-15 at the captain's direction.
The product is ranked stair stepper workouts: every climb lands on a leaderboard, which is what the app actually does, and "ranked" lands with more people than "racing" does (Liftoff sells "Ranked Gym Workouts" on the same understanding).
The racing listing that preceded this one is in git history.

Every claim below was re-verified against build `2026081101` (commit `650acdbc`) on 2026-08-11, after the pre-submission audit found the live description and the live App Review notes both selling manual workout entry and Apple Health workout import - two features [#437](https://github.com/tpavay/AscendApp/issues/437) deleted on 2026-08-08.
That is Guideline 2.1 and 2.3, so both are submission blockers.
The claim-by-claim evidence is in [Traceability](#traceability); the replacement review notes are in [App Review notes](#app-review-notes).

The currently-live listing copy is recorded in `data/ascend-support-page-and-product-page-package/app-store-copy.md`.
That file still describes the tracking product.
It should be updated to match whatever is actually applied to App Store Connect, and only then, so the repo keeps exactly one record of what is live.

## What this copy assumes about the app

Written against the app as it stands in 1.3.0.
[#437](https://github.com/tpavay/AscendApp/issues/437) removed Apple Health workout import and manual logging on 2026-08-08, and both returned in 1.3.0 as their own reviewed pieces: Log it (typed climbs) and Apple Health import (`docs/apple-health-import.md`).

Live headphone climbs stay the main way to climb.
A climb Ascend did not measure itself - typed in, or imported from Apple Health - ranks only if the automatic pace check passes it (`ClimbPacePolicy`), and the server derives eligibility again.
There is no report button and no review queue.
Still not in the app: any framing of Ascend as a place to log or track training in general, and Apple Health import of anything but stair stepper workouts.
Kept: live heart rate from a Bluetooth chest strap, Live Climbs, leaderboards, First Ascents, Best Efforts, guided routines, and the share sheet.

Ascend reads exactly four Apple Health types, read only: workouts, steps, heart rate and active energy.
It imports `stairClimbing` and `stairs` workouts and their own statistics, reads the step count over an imported workout's own time window when that workout carries no steps, and still reads heart rate and active energy over a climb's own time window, for a climb Ascend recorded, to attach them to it.
It never writes to Apple Health.
`HealthKitAuthorizationClient.readTypes` is the authority for that set; the legal pages, the `Info.plist` usage string, and the App Store data answers all have to match it.

The live App Review notes describe features as they stood before 1.3.0, so they are replaced wholesale by [App Review notes](#app-review-notes) below.

## App name

```text
Ascend: Ranked Stair Stepper
```

28 characters of 30.
Settled by the captain on 2026-10-15, replacing `Ascend: Stair Stepper Racing` from 2026-08-08.

## Subtitle

```text
Climb real towers from any gym
```

30 characters of 30.
The hook the captain settled on 2026-08-08 with the verb swapped: the name now says ranked, so the subtitle says what you do.

## Keywords

```text
climber,stepmill,race,steps,cardio,leaderboard,running,vertical,workout,compete,records,stairs,hiit
```

99 bytes of 100.

### How this set was derived

Apple indexes the app name and subtitle alongside the keyword field and combines tokens across all three into phrases.
The name supplies `ascend`, `ranked`, `stair`, `stepper`; the subtitle supplies `climb`, `real`, `towers`, `gym`.
None of those are repeated here, because a repeat buys nothing and costs bytes.

| Keyword | Why it earns its bytes |
|---|---|
| `climber` | Combines with the name's `stair` to cover "stair climber", the second most common name for the machine after StairMaster. |
| `stepmill` | The third common name for the machine, and a term nobody searching for a general fitness app types. |
| `race` | Discovery, not positioning. The listing no longer calls the product racing, but "stair race" and "stairmaster race" are still typed by exactly the customer, and the query keeps finding it. `climb`, the product's own verb, moved to the subtitle. |
| `steps` | Ascend's canonical metric, and the unit every climb target is expressed in. |
| `cardio` | The broadest term where a stair-stepper app has any legitimate claim, and the category a stepper user self-identifies with. |
| `leaderboard` | The differentiator. Anyone searching this is searching for competition, which is exactly the customer. |
| `running` | Only here to form "tower running" with the subtitle's `towers`, which is the name of the real sport this product is. |
| `vertical` | Forms "vertical climb" and reaches the Vertical World Circuit vocabulary that tower-running athletes already use. |
| `workout` | Discovery, not positioning. Machine queries are habitually phrased as "stairmaster workout" or "stair workout", and losing that traffic buys nothing. |
| `compete` | The intent word. Pairs with `climb`, `steps`, and the name to reach competitive rather than passive searchers. |
| `records` | Covers Best Efforts intent, "stair records" and "climb records". The weakest term in the set and the first to cut if something better appears. |
| `stairs` | Apple's plural handling is inconsistent, and `stairs` is how people actually type the query. Cheap insurance on the single most important token. |
| `hiit` | Four bytes for the routines feature and a high-volume interval-training query. Leaves the set 1 byte under the 100-byte field. |

### Deliberately excluded

**`stairmaster`.** This is the highest-volume query in the category and the single biggest judgment call in the set.
It is also a registered trademark of Core Health & Fitness, which Ascend does not own.
Third-party marks in metadata are a routine App Review rejection under Guideline 5.2.1, and a metadata rejection on a first submission costs a review cycle at exactly the wrong moment.
Recommendation: launch without it.

If the captain accepts that risk, swap it in for `leaderboard`, which is the same 11 bytes:

```text
climber,stepmill,race,steps,cardio,stairmaster,running,vertical,workout,compete,records,stairs,hiit
```

99 bytes of 100.

**`everest`, and mountain names generally.**
[#440](https://github.com/tpavay/AscendApp/issues/440) is curating unraceable mountains out of the catalogue.
Indexing on content that is being removed is a keyword spent on a promise the app will stop keeping.

**`treadmill`, `elliptical`, `peloton`.**
Adjacent-machine terms attract the wrong intent and dilute a listing whose whole strategy is being unmistakably about one machine.

**`fitness`, `training`, `gym` equivalents, `heart rate`, `intervals`, `routines`.**
Each of these is either too generic for a new app to rank on, already covered by a stronger token in the set, or a secondary feature Ascend would not win a search on.
`intervals` in particular loses to `hiit`, which is shorter and higher volume.

**Phrases with spaces.**
A space costs a byte and buys nothing, because Apple already forms phrases by combining single tokens across the name, subtitle, and keyword field.

### Dropped from the existing keyword set, and why

The live set is `workout,leaderboard,steps,cardio,gym,fitness,intervals,records,heart rate,training,routines`.
It was derived for a tracking product, and it reads like one: every term describes what the app stores rather than what the user does.

- `gym` moves into the subtitle, so it is free.
- `fitness` and `training` are generic category terms a launch app cannot rank on.
- `heart rate` spends 11 bytes including a space on a secondary feature.
- `intervals` and `routines` are replaced by the shorter, higher-volume `hiit`.

That frees the bytes for `climber`, `stepmill`, `race`, `stairs`, `running`, `vertical`, and `compete`, which are the terms that describe climbing a stair machine for rank.

## Description

```text
Every stair stepper workout, ranked.

Ascend puts a real tower on the machine in front of you. Climb its real step count, and your time lands on that tower's leaderboard beside every climber who has finished it.

Ranked stair stepper workouts, on any day, from any gym.

Pick a tower. Climb its real step count. Take your rank.

RANK ON REAL TOWERS

Choose a landmark and attack its actual step count: the Empire State Building, Taipei 101, the Eiffel Tower, Burj Khalifa, and more.
Motion sensors in compatible AirPods or Beats count your steps in real time.
Every climber who has finished that tower lines up beside you, each running their best attempt.
Watch your position move while you climb.

CLIMB THE LEADERBOARDS

Every tower keeps its own rankings.
Compare finish times, cadence, and steps against real climbers.
Reach the podium, then defend it.

CLAIM FIRST ASCENTS

Every new tower opens with one permanent prize: the First Ascent.
The first finisher claims it forever, even after someone posts a faster time.
Be ready when the next tower drops.

BREAK YOUR OWN RECORDS

Best Efforts turns the climbs you finish into a record book only you can break.
Most steps, longest climb, strongest pace, and more, each tied back to the session that set it.
See the work stack up instead of disappearing when the session ends.

TRAIN BETWEEN CLIMBS

Guided routines build structured intervals and changing intensity into a stair session.
Pair a Bluetooth chest strap for live heart rate and effort zones.
Or start a Just Climb when you only want the work, with a step goal if you want one.
Every finished session lands in the same history as your ranked climbs.

SHARE THE CLIMB

Build a share card from the tower you climbed and the rank you posted.

Ascend is built for people who take the stair stepper seriously.
It is not a generic activity tracker and it is not a social feed.
Live climbs with compatible AirPods or Beats are the main way to climb.
Already climbed? Log a climb you did without a session, or bring in a stair stepper workout a watch or another app saved to Apple Health.
A climb Ascend did not measure itself ranks only if its pace is plausible.

An auto-renewing subscription is required after onboarding.
Available plans, billing terms, and any eligible trial are shown before purchase.
Subscriptions can be managed through your Apple Account, and eligible purchases can be restored in Ascend.

Every live session in Ascend - a ranked tower climb, a Just Climb, or a guided routine - is counted by motion sensors in compatible AirPods or Beats, and needs a stair stepper to climb.
Apple Health is optional. Connect it to import stair stepper workouts and to attach heart rate and active-energy calories to your climbs. Ascend reads from Apple Health and never writes to it.
A Bluetooth heart-rate monitor is optional.
Ascend is not a medical device and does not provide medical advice.
```

2,706 characters of 4,000.

### What changed from the live description, and why

The live description opens with "Your stair-stepper work should count", which is a tracker's promise: it says the app will hold your effort for you.

This one opens by saying what the app does to a workout: it ranks it.
The first racing draft opened by naming tower running as a sport; the captain replaced that framing on 2026-10-15 because ranked is what the product really is and reads as relatable where racing reads as a sport you have to be an athlete for.
The real-tower hook stays, because "which tower" is still the answer to "ranked on what".

Three other changes carry the repositioning:

- The **KEEP YOUR HISTORY TOGETHER** section is gone. It sold logging and Apple Health import as a place to keep your training, which is the tracker framing. Since 1.3.0 the description says plainly that live climbs are the main way to climb, that a climb done without a session can be typed in or imported, and that anything Ascend did not measure itself ranks only if its pace is plausible.
- **Mt. Everest is gone** from the landmark examples, ahead of #440.
- The Apple Health footnote now says what Apple Health is for in 1.3.0: importing stair stepper workouts, and attaching heart rate and active-energy calories to a climb, from an Apple Watch or any wearable that writes to Apple Health.

Three further corrections came out of verifying every sentence against build 2026081101 on 2026-08-11:

- **"Every attempt ever posted on that tower is the field you are racing" was not true.** The replay field carries one entry per climber, their best attempt on that context's own metric, because `reconcileUserBestEntries` in `functions/src/liveReplayLeaderboard.ts` is the authority for the `bestPerUser` flag the board renders. The line now says what the climber actually sees.
- **Just Climb was missing.** It is one of the three start actions on Home (`HomeStartAction`), it produces a real recorded session, and a description that never mentions it undersells the app rather than overselling it.
- **The hardware footnote named too few sessions.** Just Climb routes into `LiveClimbSessionView` like a tower race does, so it is gated by the same `HeadphoneMotionReadinessService` check. The footnote now covers all three session types and names the stair stepper, which the old wording left implicit.

### Traceability

Every claim in the description, and where the app makes it true. Checked against build `2026081101` on 2026-08-11.

| Claim | Evidence |
|---|---|
| Climbs real towers by their actual step count | `web/public/climbs/catalog-v1.json` - 59 `available` climbs. Empire State Building, Taipei 101, Eiffel Tower and Burj Khalifa are all `available` and all carry a `realStairCount` sourced in `docs/climb-real-stair-counts.md`. |
| Steps come from AirPods / Beats motion | `HeadphoneMotionPresenceProbe` checks every start for a real headphone motion sample, and the server-set `headphone_presence_gate_mode` decides whether a start without one is blocked or only warned (`docs/headphone-motion-diagnostics.md`); the supported models are listed in `CompatibleHeadphonesHelpSheet`. |
| A field of other climbers, live | `LiveReplayLeaderboardPanel` renders the `everyone` field during the session; `functions/src/liveReplayLeaderboard.ts` derives it as each climber's best attempt. |
| Per-tower rankings on finish time, cadence, steps | `ClimbDetailView`'s All Times page; the global board's metrics are `LeaderboardMetric` - steps, workouts, duration, steps/min. |
| First Ascent is permanent | `ProfileAchievementLadder`, `TodayClimbStakeLine`, `Climb`. Locked copy lives in `ascend-brand-voice`. |
| Best Efforts record book | `BestEffortMetric` - most steps, longest climb, highest average SPM, most steps in a time window, fastest step target. |
| Guided routines with chest-strap heart rate | `AscendApp/Features/Routines/`; `HeartRateMonitorIntegrationCard` names the Bluetooth chest strap, and `LiveHeartRateSourceKind` ranks it above the watch. |
| Just Climb, open-ended with an optional goal | `HomeStartAction.justClimb` -> `LiveClimbSessionViewModel(justClimbGoal:experience:)`. |
| Share card from a ranked result | `AscendApp/Features/ShareSheet/`. |
| A climb done without a session can be typed in or imported, and ranks only on a plausible pace | `ClimbPacePolicy`; `WorkoutSource.filterOptions == [.headphoneMotion, .appleHealth, .manual]`; `AppleHealthImportService`; `AscendAppTests/AppleHealthSurfacesEvidenceTests.swift` reads the Climb sheet's Log it and Health buttons back off the rendered screen. |
| Apple Health is read only, and the read set is four types | `HealthKitAuthorizationClient.readTypes` (workouts, steps, heart rate, active energy); no share types are requested. |

Two claims the description deliberately does **not** make, because the build does not support them:

- **No landmark count.** The catalogue moves with every climb drop, and #440 already took the hard-coded count out of the onboarding paywall for the same reason.
- **No Mapbox globe.** `ClimbMapboxPrototypeSurface` and `ClimbMapboxPrototypeRenderer` are both wrapped in `#if DEBUG`, and the production `MBXAccessToken` is empty. The browse globe a customer sees is `ClimbMapKitRenderer`, which is MapKit.

## App Review notes

Locale-independent; App Store Connect keeps one set for the version.
Apple's limit on this field is 4,000 bytes.
As written below it is **3,755 bytes**, so the bracketed fields have roughly 245 bytes to grow into - enough for real addresses, eight-digit backup codes, a video URL and a contact line, but not much more.
Count it again after filling them in; a long hosting URL is the one field that can blow the budget.

This text is truthful **only** once the bracketed fields are filled and the checklist below is verified against the production-signed build being submitted.
Every unbracketed sentence in it was checked against build `2026081101` on 2026-08-11, except the 1.3.0 sentences about Log it, Apple Health import and the four-type read set, which were written against `develop` and must be re-checked on the submitted build.

```text
ASCEND - NOTES FOR APP REVIEW

Ascend ranks stair stepper workouts. You pick a real tower, such as the Empire
State Building or Burj Khalifa, and climb its real step count on a stair stepper
while motion sensors in your AirPods or Beats count your steps. Your time
ranks on that tower's leaderboard.

1. SIGNING IN

Production offers Sign in with Apple and Sign in with Google only. Please use
Google, so you never have to sign out of your own Apple ID. Google challenges a
sign-in from a new device: choose "Try another way", then "Enter one of your
8-digit backup codes". Each code works once.

Full access, no purchase needed:
  Email: [REVIEW GOOGLE ADDRESS]
  Password: [PASSWORD]
  Backup codes: [CODE] [CODE] [CODE]
This account already holds the app_access entitlement and goes straight in.

Purchase flow, for reviewing the subscription and the Lifetime purchase:
  Email: [UNENTITLED GOOGLE ADDRESS]
  Password: [PASSWORD]
  Backup codes: [CODE] [CODE] [CODE]
No entitlement. After onboarding it reaches the paywall: an annual plan with
a one-month free trial, or Lifetime, a one-time purchase with no trial and no
renewal.
Restore Purchases is on that paywall and in Settings > Purchases.

2. THE HARDWARE, AND THE DEMO VIDEO

Demo video: [STABLE HTTPS URL, NO LOGIN]

Recording a session needs two things you will not have at a desk:

- AirPods or Beats that report headphone motion through Core Motion: AirPods 3
  and later, any AirPods Pro, AirPods Max, Beats Fit Pro, Beats Studio Pro,
  Beats Solo 4. Ascend counts steps from those sensors; an Apple Watch or the
  iPhone itself cannot supply them.
- A stair stepper, stair climber or StairMaster to physically climb.

Without both, the start control refuses with "Connect compatible headphones to
start this live climb" and no session begins. That is designed behaviour, not a
failure.

The video was recorded on the submitted build and shows the headphones, the
machine, a live tower climb with splits and leaderboard movement, the finish,
and a guided routine start to finish. We will ship the hardware on request.

3. WHAT YOU CAN REVIEW WITHOUT THAT HARDWARE

On the full-access account, everything except starting a session (Log it works):

- Home: today's tower, your weekly standing, recent records.
- Globe and catalogue: open any tower for its step count, floors, overview,
  history and per-tower leaderboard.
- Leaderboard: steps, workouts, duration and steps-per-minute, over weekly,
  monthly, yearly and all-time windows. Open another climber's profile.
- Training: browse routines, open a routine's overview, history and
  leaderboard, and create, edit or delete your own.
- Profile: lifetime stats, tower collection, achievements, Best Efforts,
  activity calendar, session history.
- Settings: profile, units, notifications, integrations, Manage Subscription,
  Restore Purchases, Terms, Privacy, Contact Us, sign out, Delete Account.

4. THINGS WE WANT TO STATE PLAINLY

- Live climbs are the main way to climb. A climb done without a session can
  also be typed in (+ > Log it, no hardware) or imported from Apple Health
  (+ > Connect Health). Both pass an automatic pace check before they rank.
- Apple Health is optional and read-only: workouts, steps, heart rate
  and active energy. Only stair stepper workouts are imported.
  Ascend never writes to Health.
- Bluetooth is used for one thing: an optional heart-rate chest strap.
- Delete Account sits at the bottom of Settings and is also reachable from the
  subscription gate, so an account that never subscribed can still delete
  itself. Deleting it does not cancel an App Store subscription, and the app
  says so and points to Apple's subscription settings.

Contact: [NAME] [PHONE] [EMAIL]
```

### Before these notes are pasted into App Store Connect

Each item is a sentence in the notes that this repository cannot prove on its own.

1. **Both accounts exist and are non-expiring, and both sets of Google backup codes are fresh.** Generating a new set invalidates the previous set, and the account must not be in Google's Advanced Protection Program, which disables backup codes entirely.
2. **The full-access account really opens the app.** Sign in on a device that has never held those credentials and confirm you land on Home rather than the gate. RevenueCat's dashboard reports a grant active whether or not Ascend's own product allowlist accepted it, so the dashboard is not the check - the app is. `app-setup-runbook.md` 4h has the failure mode.
3. **The unentitled account still sees both products** and can complete an Apple test purchase and a restore.
4. **The demo video is recorded on the submitted build**, is hosted at a stable HTTPS URL with no login, expiry or geographic restriction, and actually shows every artifact paragraph 2 claims it shows.
5. **Delete Account is reachable from the subscription gate.** As audited on 2026-08-11 it was not: the gate auto-presents the Superwall paywall, which has no close control, and hides the recovery actions behind it. That is a separate submission blocker. If it is not fixed in the submitted build, delete that clause from the notes - it is the one sentence here that a reviewer can disprove in ten seconds.
6. **The attached build is 2026081101, or the notes were re-checked against a newer one.** `docs/heart-rate-zones-plan.md` owns the decision to submit 1.0 without the watch app and ship it in 1.2.
7. **The plan wording matches the live products.** The notes describe the plan structure rather than quoting prices, so a price change cannot make them false, but confirm the trial and billing terms still read as written.

## Out of scope for this proposal

- **Screenshots.** Tracked separately in [#390](https://github.com/tpavay/AscendApp/issues/390).
- **In-app copy.** Tracked in #437.
- **The Superwall onboarding paywall** (`web/public/superwall/onboarding-paywall.html`). Resolved by #440: it no longer hard-codes a landmark count, and derives it from the published catalogue instead. `docs/launch-readiness-audit.md` (Promise vs. reality, item 8) owns how that resolution works.

## App Store Connect changes needed for 1.3.0

Nothing here has been applied.
Firstmate applies App Store Connect changes by hand, and this list is what has to change.

1. **App Privacy questionnaire.** Health & Fitness data is now read as workouts, steps, heart rate and active energy (previously heart rate and active energy only). Purposes stay App Functionality and Analytics as the manifest declares, not used for tracking, linked to the user. `AscendApp/PrivacyInfo.xcprivacy`, the privacy policy at ascendstepper.com/privacy and the `Info.plist` usage string already say the same four types.
2. **HealthKit capability on the App ID.** The `com.apple.developer.healthkit.background-delivery` entitlement is already in `AscendApp/AscendApp.entitlements`. Enable the Background Delivery sub-capability under HealthKit on the App ID and regenerate the provisioning profiles (dev, staging, production; match), or the archive will not sign with it.
3. **App Review notes.** Replace them with the [App Review notes](#app-review-notes) block above. Import needs a stair workout in Health, which a reviewer's device may not hold: say that Log it needs no hardware, that Connect Health goes straight to the iOS permission sheet and then the Import automatically / Let me choose screen, and attach the demo video showing a watch workout arriving. If review needs an import without hardware, a seeded Health workout on the review device is the demo path.
4. **Description and keywords.** Apply the description above, which now says a climb done without a session can be typed in or imported from Apple Health. The keyword set is unchanged. Do not add `import` or `log` as keywords: positioning is ranked first.
5. **Screenshots and the preview video** that show the Climb sheet predate the ALREADY CLIMBED? row and should be retaken when screenshots are next refreshed (#390).
6. **Support URL and Terms.** The website pages in this repository carry the new wording and deploy with the next hosting deploy.

## App Privacy answers after the step read fix (2026-12-05)

No answer in App Store Connect changes.
An imported climb's private backup now also keeps the identifier and name of the app that wrote the Apple Health workout, which read produced its steps, and any count a one-time recalculation replaced (`docs/apple-health-import.md`, What an imported climb remembers).
That is Health and Fitness data already declared as linked to the user, used for App Functionality, and not used for tracking.
Apple's HealthKit rules ask for it to be disclosed, which the privacy policy does, and bar sharing it with third parties for advertising or data mining, which nothing does; neither asks for a separate opt-in.
