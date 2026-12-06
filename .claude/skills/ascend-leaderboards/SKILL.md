---
name: ascend-leaderboards
description: Use before touching ANY ranked surface - a live race board, a completion summary, a share card that carries a rank, Climb Detail's ALL TIMES board, the global leaderboard tab, a rank sentence, a field-size line, or any Cloud Function that derives or freezes a standing. Owns the one statement of what a rank means and which population each surface counts, plus the Monday-week rule, the server-derived document model and its plausibility envelope, tie handling, achievement tiers (Top 1/3/10/100), champions and frozen past boards, and how a standing is derived, retained, and backfilled.
---

# Leaderboards

Two distinct surfaces - the global tab (community-wide aggregate stats) and per-climb leaderboards (completion times for one specific climb). They share data-model conventions but use different layouts and emphasis.

## The rank model

This is what a rank means on every Ascend surface.
It is stated once, here.
`ascend-live-climbs` and `ascend-share-sheet` point at this section; nothing restates it.

Ascend counts different populations on different screens on purpose, and that is correct rather than a smell - a board that lists every time and a rank that counts people are answering two different questions.
What breaks is a screen that counts one population and names another.
The failures all land on the seam between two surfaces rather than inside one, so the seams are stated directly at the end instead of being left to infer from two rules sitting apart.

**Once a rule here is settled, it stays settled.** A task brief's literal acceptance criteria is a snapshot of intent written before a later captain ruling existed. When that ruling narrows or supersedes the brief and is written into this file, the ruling governs - a future lane does not re-ask the captain to reconfirm it, and a review finding that only cites the older brief text is not grounds to reopen a settled rule. Re-litigate a statement here only when new evidence contradicts what is written, never to satisfy a stale sentence a decision has already overtaken.

### 1. During a climb

On a tower (`live_climb`), a routine template (`routine_template`), an open Just Climb, and a plain routine, the board shows **one row per unique climber, at that climber's best time**.
Never one row per attempt.
You are one of those climbers, and your row is ranked like anyone else's.
This is one mechanism across all four context types since the captain's 2026-09-02 best-per-climber ruling (`isBestForUser` is written and filtered on unconditionally); only the static Climb Detail board (statement 4) still draws every completed attempt as its own row.

**Your row shows your current run** - the live time and the current steps of the climb happening right now.

**Your previous best is not a row.**
It is the `BEST` marker drawn inside your own row's progress fill, at the position that best reached.
It takes no rank cell, it is never tappable, and it is **never counted in the rank or in the field size**.
You are counted once, as yourself.

The marker's source is your **best** previous climb across all previous attempts, never your most recent.
What you are chasing is your best, which is why the word on it is `BEST`.

**On a Just Climb, "best" follows the goal you set for this session.**
Settled by the captain on 2026-09-22, after production 1.0.1 drew his 149-step Charminar climb - his shortest session, which the collapse had picked on the board's duration metric - as his marker.
With no goal, your previous best is your most steps, all time: a history of 149, 390 and 1,776 is 1,776.
With a step goal, it is your fastest time to reach that count across every previous climb, and a longer climb counts through its split at that count - a 5,000-step climb's time to 3,000 can be your fastest to 3,000.
With a duration goal, it is the most steps you had reached within that duration across every previous climb, and a climb that ended before the duration counts at its final steps.
"Previous climbs" is every climb published to the global Just Climb board, of every context type - the captain named his CN Tower live climb as his best - and a rival's single row is chosen by the same rule, so a goal session still races one row per climber, on the run that is each climber's best *for that goal*.
A step count nobody has reached has no previous best and no rival row for that climber, exactly as a tower shows only its finishers.
The three goal kinds are the whole space: the setup sheet offers no goal, a step count in hundreds from 100 to 20,000, and a duration in five-minute steps from 5 to 180 minutes, and nothing else.
The mechanism is the server's and lives with the replay machinery in `ascend-live-climbs`: `isBestForUser` carries the no-goal answer on every board, and a Just Climb entry also carries `bestForGoals`, every goal key its attempt wins, derived in `functions/src/liveReplayRaceBest.ts`, mirrored by `LiveReplayRaceGoal` on the client and by `scripts/lib/live-replay-race-best.mjs` in the seeds, all three pinned by `SharedTestVectors/live-replay-race-best-vector.json`.
This is the race best, not the ranking metric: a Just Climb's frozen and recomputed standings still count on the clock (`rankingMetric`), and moving them is a separate decision this ruling did not make.

**And it is never a row, on any board.**
A 2026-09-02 reading let the previous best keep a row of its own beneath the live one, wearing `YOU` and no rank cell; the captain saw that second row on production on 2026-09-22 and it is superseded.
The live window withdraws the climber's own earlier completion from the rows it renders (`LiveReplayLeaderboardWindow.locallyRankedRows`) on every context type; it still takes part in the arithmetic that keeps the rank exact, and the marker is its only representation.

### 2. The summary right after you finish

It shows **where you stood at that moment**.
Five of six means five of six, then.

That standing is computed on **that climb's own time**, never on your all-time best.
You finished in 9:40, so the summary ranks a 9:40 against the other climbers at their bests.
Your 8:12 has its own summary, showing 8:12 and the rank an 8:12 earned when it landed.
Until the server has ranked that attempt the summary shows a current standing recomputed on the client, which counts unique climbers on both halves too, and says which it is.

### 3. That same summary, reopened later

It **still says five of six**, because that is what you were at that time.
It never re-computes.
The share card for that climb carries the same time and the same number.

### 4. Climb detail

**This is where everything lives: all of your attempts and everybody else's.**
Every completed attempt is its own row, so one climber can hold three rows and the whole podium.
That board is titled `ALL TIMES`, not `LEADERBOARD`.

### 5. Every surface names the population it counted

So the words match the number.
A figure counted over climbers says `CLIMBERS`; a figure counted over completed attempts says `COMPLETIONS`.
The noun comes from what was counted, never from what the screen happens to be about.
A surface holding a count it cannot characterise states no field size at all.

### The seams

**Your row versus your marker.**
Both are you.
The row is ranked and counted; the marker is neither.
If a field size moves when your own previous best appears, it counted you twice.

**A rank sentence versus the rows a board draws.**
These are different questions, and the answers are allowed to differ on one screen.
Live, this seam is closed: since the captain's 2026-09-02 best-per-climber ruling, an open Just Climb and a plain routine draw one row per climber like every other board, so the rows and the rank sentence agree.
The seam persists between the static Climb Detail board (statement 4) and the finish summary for the same climb.
Climb Detail draws every completed attempt as its own row, ranks those rows as attempts, and counts completions in its field-size line (`N COMPLETIONS`); it renders no unique-climber rank sentence.
The finish summary's recomputed standing for that same climb counts **unique climbers on both halves** (`recomputedFieldPopulation`, `countFinishersBetterThan`): a tower with 41 finishes from 16 climbers, where 5 distinct climbers beat you, reads `6TH OF 16`.
Never `13TH OF 16`, and never `13TH OF 41`.
Settled by the captain on 2026-09-02.
`LiveReplayLeaderboardContextType.recomputedFieldPopulation` is `.climbers` unconditionally, on every context type, with no `collapsesRepeatFinishers` branch - folding it into that predicate would change the server's frozen-standing meaning by implication, which is why it is kept separate.

**The field-size line and the server's frozen stamp count the board's own population instead - Option A, scoped to boards that collapse repeats.** Settled by the captain on 2026-09-06, closing the `key=live-board-attempt-board-denominator` escalation for good. `LiveReplayLeaderboardContextType.fieldPopulation` is `.climbers` only where `collapsesRepeatFinishers` is true (`live_climb`, `routine_template`); on `just_climb` and `routine` it stays `.completions`. Those boards draw one row per climber like every other live board, with a climber's previous best as the `BEST` marker inside their own row; `.completions` is scoped to the frozen/stamped field-size population only - the attempt count the server freezes with a standing - and says nothing about the rows the board draws. `frozenCompletionStanding` in `functions/src/liveReplayLeaderboard.ts` mirrors this exactly: `population` is `input.completedCount` where the payload collapses repeats, else `input.reading.attemptCount`. This is the final form, not a transitional one - do not describe the attempt-counting branch as superseded.

**One card, two bases, two nouns, and that is intentional.** `LiveClimbSummaryRankHero.fieldPopulation(on:)` reads `recomputedFieldPopulation` (always climbers) for a `.current` standing and `fieldPopulation` (Option A) for `.atCompletion` / `.liveSession`. The captain's "the saved card has to match the live one" instruction (`key=climbers-noun-vs-frozen-basis`, option (a)) was scoped to the recomputed basis only - the frozen stamp keeps the board's own population. That is why a `just_climb` summary can read `CLIMBERS` while the standing is still live-recomputed, then `COMPLETIONS` once the server's frozen stamp lands - both are true statements about different moments, not drift.

The tests that pin this:

- `AscendAppTests/LiveReplayFieldPopulationTests.swift` - `justClimb.fieldPopulation == .completions`, and `recomputedFieldPopulation == .climbers` on every context.
- `AscendAppTests/LiveReplayFieldPopulationRenderEvidenceTests.swift` `theSameHeroSaysCompletionsWhereTheContextRacesAttempts` - a Just Climb hero reading "fastest of 27 completions" off the frozen/live-session basis, where the rank sentence itself still says `CLIMBERS`.
- `functions/test/liveReplayLeaderboard.test.ts` "counts every repeat attempt on a board that races attempts" and "a repeat attempt is not its own opponent where attempts race" - the frozen stamp on a `just_climb` payload counts attempts, not climbers.
- `functions/test/liveReplayLeaderboard.test.ts` "refuses to freeze an attempt rank with no attempt count" - still means something, because `attemptCount` is still the population on a non-collapsing board.

**The summary versus climb detail.**
A summary counts climbers (always on a recomputed/current standing, or on a frozen standing where the board collapses repeats); climb detail lists every time. The same tower can show two different totals and both are right, because each names what it counted. This also holds on `just_climb` / `routine`: their *recomputed* standing counts climbers while Climb Detail there still lists every completion - a divergence the original review finding never assessed, because it only measured a `live_climb` board. Explicit captain accept on 2026-09-06, no new issue filed: Climb Detail is the full history of every time, the rank card states its population noun explicitly (`CLIMBERS` or `COMPLETIONS`), and the two are already disambiguated in the UI by that noun. Superseded by the captain's 2026-08-29 rank-model ruling and the `key=finish-card-scope` (Q3) answer; the record is `key=justclimb-summary-vs-climb-detail`. Issue #561 (repeat-climb tower *presentation* - the solo-climber hero) is closed, landed separately before this lane started - this acceptance does not fold into it and does not reopen it.

**Legacy entries with no `splitBucketCount` are a closed, verified non-issue.** Measured directly against all three environments with control probes returning positive counts, so this is verified empty rather than a failed read that silently printed nothing: production, staging and dev all show zero entries missing `splitBucketCount`. Approved by the captain as latent everywhere, most recently on 2026-09-06. Do not re-measure this on a future branch without a new, specific reason to suspect drift.

**The live number versus the frozen number.**
A rank recomputed from today's rows is a *current* standing; the rank stamped when your attempt published is what you *were*.
They are supposed to differ, and each says which it is.
They never mix: a frozen position over a live denominator is a number that was never true, so a rank and its denominator always resolve together from one source.

**Solo versus a real field.**
When a real field of climbers exists, the leaderboard rank is the hero.
When you are the only finisher on the tower there is no leaderboard rank at all - the hero states your placing among your own climbs, an ordinal over `OF YOUR N CLIMBS`.
When both are true, the leaderboard rank leads and the personal placing drops to the achievement row.
`1ST OF 1 CLIMBER` never appears: a number you cannot lose is not a result, and being alone on a climb already has a permanent name, which is First Ascent.

### Anchors

Each statement has a test behind it, or a gap named here.
`scripts/test/rank-model-contract.test.mjs` keeps this section single-homed and checks that each anchor below still exists, so deleting one fails rather than ships.

1. During a climb - `AscendAppTests/LiveReplayFieldPopulationTests.onlyPerClimbAndPerTemplateContextsCollapseRepeats` for the one-row-per-climber board.
   `AscendAppTests/LiveReplayPreviousBestMarkerTests.theClimbersOwnBestIsNotCountedAsAClimberAheadOfThem` holds the half that keeps your previous best out of the rank and the field size.
   `AscendAppTests/LiveReplayPreviousBestMarkerTests.theMarkerReportsAPositionAndNothingElse` holds the rest, that the marker carries a position and no step count, time or gap sentence.
   `AscendAppTests/LiveReplayRaceGoalTests.aPreviousBestIsNeverRenderedAsARowOnAnyBoard` holds that the previous best is never a rendered row, parameterized over every context type.
   The three Just Climb rules are held on the server, where the choice is made: `functions/test/liveReplayRaceBest.test.ts` "with no goal the marker's source is the most-steps climb", "with a step goal a longer climb counts through its split" and "with a duration goal a climb that ended earlier counts at its final steps" - and `AscendAppTests/LiveReplayRaceGoalTests.everyGoalKeyIsSpelledTheWayTheServerWritesIt` holds the client to the keys the server writes.
2. The summary right after you finish - `functions/test/liveReplayLeaderboard.test.ts`, "counts a repeat rival once on a board that races climbers" and "keeps a first finisher at first of one".
3. Reopened later - `AscendAppTests/CompletedClimbRankFreezeTests.aLaterServerReadNeverMovesAnAlreadyFrozenRank`, and on the share card `AscendAppTests/SavedClimbShareRankTests.aStoredFrozenStandingReachesTheSavedClimbShareCardWithoutARequest`.
4. Climb detail - two anchors that cover different things, and neither covers the whole statement.
   The only thing holding the shipping `ClimbDetailView`'s `ALL TIMES` title is the contract test's string check against that file.
   `AscendAppTests/LiveReplayFieldPopulationRenderEvidenceTests.climbDetailsThirdTabReadsAllTimesAndCountsCompletions` covers the rendered treatment - the tab strip and its `COMPLETIONS` noun read back off pixels - but it redraws that strip and page chrome, because `ClimbDetailView` is a Firebase-auth gated screen the suite cannot host, so it is not regression cover on the shipping view.
   The unfiltered all-attempts read itself has no anchor at all: those rows come from an unfiltered Firestore query over `splitBuckets/0/entries` in `FirestoreLiveReplayLeaderboardRepository.fetchCompletionLeaderboard`, which no unit test reaches.
5. Naming the population - `AscendAppTests/LiveReplayFieldPopulationTests.fieldSizeLabelNamesThePopulationAndGroupsTheNumber`.

6. The rank sentence on an open Just Climb and a plain routine, always counting climbers - `AscendAppTests/LiveReplayRecomputedStandingTests.aRecomputedStandingAlwaysCountsClimbers` (parameterized over every context type) and `.anOpenJustClimbRecomputesAStandingOverClimbers`.
7. The field-size line and frozen stamp on those same boards, staying on attempts - `AscendAppTests/LiveReplayFieldPopulationTests.populationFollowsWhetherTheContextCollapsesRepeats`, and server-side `functions/test/liveReplayLeaderboard.test.ts` "counts every repeat attempt on a board that races attempts" plus "a repeat attempt is not its own opponent where attempts race".

What each surface counts, and why the two Just Climb / routine numbers are allowed to disagree, is stated in the field-population section above.

## Week Start + Leaderboard Windowing

### Week boundaries
- Monday is the single app-wide week start. Don't reintroduce a user-configurable week-start preference or selection UI.
- Home summaries use Monday-based weeks in the user's local timezone.
- The weekly streak (`WeeklyStreak`, on Home and Profile) is those same local Monday weeks, built from `WeekConfiguration.calendar()` and never `Calendar.current`: an en_US device starts its week on Sunday, which split a climbed Monday week in two and let a Sunday read as a new, unclimbed week.
  This week counts as soon as it holds a climb; only a week with no climb yet carries the "by Sunday" deadline.
- Competitive / global leaderboards use canonical Monday-based weeks in UTC.
- **A week is not contained by a month.** The weekly window straddles the month boundary for up to six days a month, so a populated weekly board beside an empty monthly board is arithmetic, not data loss - on 2026-08-01 the weekly window had been open since Jul 27 while the monthly window was hours old.
  Do not "fix" that by nesting the windows; it would change what the weekly board measures.
  Every board names its own window (`LeaderboardPeriod.windowLabel` / `.windowSubject`) precisely so the pair cannot read as a contradiction.
- Period keys are derived independently in three places that must agree exactly: `LeaderboardTimeFrame.currentPeriod` (client), `functions/src/leaderboardPeriod.ts` (the one Cloud Functions derivation - both the finalizer's `previousPeriod` and the standings derivation's `currentPeriod` live there), and `currentPeriod` in `scripts/lib/leaderboard-period.mjs` (the one seeding derivation - `seed-demo-user.mjs` and `seed/fixtures/profile-fixtures.mjs` both import it; don't author a fourth copy).
  Week 1 is the week containing Jan 1, so a week key can carry the *next* calendar year (`2025-12-29` is `2026-W01`). All three read `SharedTestVectors/leaderboard-period-key-vector.json` - `LeaderboardTimeFrameTests.periodKeysMatchTheServerAndSeedDerivation`, `functions/test/leaderboardAchievements.test.ts` and `functions/test/leaderboardStats.test.ts`, and `scripts/test/leaderboard-period.test.mjs`. Add a case there rather than editing one derivation in isolation: a document written under one spelling is invisible to a reader using another, and the board just looks empty.
- Per-week user-configurable numeric targets are intentionally out of scope. Don't reintroduce target cards, setup prompts, or CRUD around personal weekly goals unless product explicitly changes direction.

### Document model
- One `leaderboard_stats` document per user, per time frame (daily, weekly, monthly, yearly, all-time), per period.
  The client reads the **current** period from `leaderboard_stats`, and a closed period only from its frozen result, `leaderboard_results/{timeFrame}_{periodKey}` and its `placings` (see Champions below).
  A closed `leaderboard_stats` row is never an archive to read from; whether it is kept or pruned is the retention rule under Publication & sync, and the reason is always what still reads it.
- Each document carries metadata (schema version, time frame, period key, period start timestamp) and the aggregated metrics for the period (steps, floors, workouts, duration, pace). The exact field names live in `firestore.rules`; the Firestore schema-change rule (see `ascend-firebase-data`) governs how to extend or modify them.

### Metrics
- **Steps** is the canonical climb leaderboard metric.
- **Floors** is supporting / display data only and must never change rank order.
- **Pace** leaderboards rank by canonical steps-per-minute (SPM), not by viewer-preference floors-per-minute.

### Publication & sync
- **The client never writes a standing.** `leaderboard_stats` is `allow write: if false` in `firestore.rules`, and `functions/src/leaderboardStats.ts` is the single site that derives a row - from the canonical `users/{uid}/workouts` documents, through the Admin SDK. The device writing its own totals is issue #307: rules validated the document's shape and its identity but never its evidence, so one HTTPS request bought first place on every board and a permanent achievement to go with it. Never reintroduce a client write, and never add a "just this one field" exception - a partial write is still a client-authored number in an award-minting document every paying climber reads.
- **What triggers a rederivation is the workout backup, not a publish call.** A standing appears because `users/{uid}/workouts` changed; demographics refresh because `users/{uid}` changed. There is no publish path to gate, retry, or debounce, and no leaderboard-specific kill switch: the choke point is `workout_cloud_backup_writes_enabled`, which defers the evidence and therefore the standing.
  Both triggers gate on the fields they actually read - `leaderboardEvidenceChanged` over `startedAt` / `durationSeconds` / `steps` / `floors` / `source`, and `demographicsChanged` over the five filter fields. A photo finishing its upload, a note, a heart-rate sidecar reference or a calorie edit changes no total and must not rederive anything.
- **Ownership is a parameter, and the triggers pass the conservative one.** `reconcileLeaderboardStats` takes `{ownership}`. Both Cloud Function triggers use `openPeriodsOnly`: they may rewrite or delete only `leaderboardDocumentId(uid, timeFrame, currentPeriod(timeFrame, now).key)`. The reason is that nobody is watching a trigger - `finalizeLeaderboardAchievements` can be running concurrently, and a trigger that touched a closed window would race the job freezing permanent awards from it. Never widen the trigger's ownership.
- **Retention follows what still reads the row, not whether the period closed.** A closed *weekly / monthly / yearly* row is retained for two independent reasons: the finalizer reads the previous period's rows at 00:15 UTC, and the achievement it writes stores `leaderboardStatsId` pointing back at that row as the award's provenance, so removing it later orphans a permanent record. A closed *daily* row is not in `FINALIZED_TIME_FRAMES` and the client only ever queries the current period, so nothing reads it again and it is pruned - left immortal it adds one dead document per active climber per day to an already unpaginated per-user read. `all_time` never closes. The window comes off the row's stored `timeFrame` and `periodStartAt`, never from parsing the document id; a row that cannot say which window it belongs to is left alone.
  A retained closed row is also what `scripts/backfill-leaderboard-results.mjs` rebuilds a missing result from.
- **A row is derived, so it can be un-derived.** Delete the workouts and the open-period standings go with them; an open period the climber has no evidence in yields no row rather than a stale one. The one exemption is a seeded competitor (`isSynthetic: true`), which the derivation neither rewrites nor removes - the same exemption identity propagation already makes.
- **The server holds no evidence a determined client could not manufacture.** Every workout document is still device-authored: there is no App Check attestation and no server-side sensor ingestion. What bounds forgery today is two envelopes at two different moments, and they are deliberately not the same numbers. At *write* time `isPhysicallyPossibleClimb` in `firestore.rules` refuses only what no human could have done, because a refused write is a climb that can never back up - `ascend-firebase-data` owns those bounds and the reasoning. At *derivation* time this function filters what merely should not score: 220 steps per minute for a climb Ascend's own sensor measured (mirroring `WorkoutPlausibilityPolicy`) and the same 220 for one the climber typed in or brought in (`MAX_UNMEASURED_AVERAGE_STEPS_PER_MINUTE`, mirroring `ClimbPacePolicy`; a zero-step unmeasured climb does not count either), no unmeasured climb that started before the account was created (Firebase Auth's creation time, read by the Admin store and never from the user document: leaderboards count from the moment a climber joins, so imported and typed history fills records and never a board - `startedBeforeAccount`, held to the device by `SharedTestVectors/pre-join-unmeasured-climb-vector.json`; an account Auth cannot date ranks no unmeasured climb), no unmeasured climb of twenty minutes or more averaging over 160 steps per minute (`isOverSustainedLimit`), a session stored twice counted once (`functions/src/sessionDedupe.ts`, applied after eligibility and across the whole history), no session longer than a day, and no period whose sessions total more wall clock than the period's full length. Together they turn an unbounded forgery into a human-scale one; they do not eliminate it. Closing the rest means building the evidence path, and any claim that standings are "verified" is wrong until that lands.
- **State the derivation envelope's limit precisely: it does not cover all-time.** The wall-clock bound is real for daily, weekly, monthly and yearly, whose windows are fixed calendar spans the client cannot move. All-time has no start, so its budget is anchored at the climber's own earliest workout - and that workout is client-authored, so one backdated session moves the anchor and buys years of headroom. Anchoring at account creation would add precision the evidence does not support. The exposure is a visible all-time ranking, not a frozen award: the finalizer mints permanent achievements from weekly, monthly and yearly only (`FINALIZED_TIME_FRAMES`), never from all-time. Do not describe the envelope as bounding every board.
- **Where bounding an abuser and protecting a real climber pull apart, protect the climber.** The budget is the period's full length rather than the elapsed part of it, precisely because the elapsed form dropped an honest climber's whole daily row when two connected sources recorded the same early-morning climb. A slightly loose bound beats one that erases a real standing.
- **No row says how the climbs behind it were recorded.** The server still counts `typedWorkouts` and `importedWorkouts` from the same workouts as the totals and the row stores both, and `FirestoreLeaderboardStats.origin` still reads them, but the captain ruled on 2026-11-02 that how a climb was recorded shows only on the Imports list and as the footnote on the climb's own detail ("Imported from Apple Health" or "Logged by hand"). No leaderboard row, podium, record, history list or profile draws a source mark, and `ClimbOriginMark` is deleted; do not bring a source icon back. There is no report button and no review queue: the pace check and the join-date rule are the only gate.
- **Which origins count is one constant, and it may never exceed what the rules admit.** `COMPETITION_ELIGIBLE_SOURCES` in `functions/src/leaderboardStats.ts` currently matches `isValidWorkoutSource` in `firestore.rules`, which is what the device counted before the derivation existed. A test reads the rules text and asserts the set is a *subset* of it: a name here the rules refuse is dead text stating a second, looser policy nothing can exercise - `garmin` and `fitbit` were exactly that, and are now gone from both. Subset rather than equality on purpose, so the captain's competitive-eligibility decision of 2026-07-27 - only Ascend-controlled live sensor sessions count - can narrow this constant and its test without fighting the pin. That narrowing is a product change with visible blast radius, not a bug fix.
- Local leaderboard state (`LeaderboardStats` in SwiftData) is a **display-only optimistic cache**, never the authority. `LeaderboardCurrentUserReconciler` overlays it onto the fetched board so a climber sees their own session immediately; it can say "your numbers are here", never "you rank here". It updates incrementally for current periods only, and full-history rebuilds stay reserved for migration, repair, or schema backfill.
- `scripts/backfill-leaderboard-stats.mjs` reconciles an environment against this derivation, importing the compiled function rather than reimplementing it. Run `--dry-run` first: a row whose published total exceeded its workouts is either forged or a defect in what the device counted, and both deserve reading before they are overwritten.
  It passes `openPeriodsOnly` by default, matching the triggers. `--include-closed-periods` switches it to `openAndStoredPeriods`, which additionally owns every window a stored row names - the only way to reach a client-authored row sitting in the window the finalizer is about to freeze awards from. The flag is opt-in on purpose: that reach is a supervised, dry-run-first operation, not something that should ever fire unattended.
  The dry run prints, for every closed **award-bearing** row it would touch (weekly, monthly, yearly - a daily row can never carry an award), the window's real start and end dates, stored vs derived totals with the delta, and how many eligible workouts the derived value was built from - zero workouts behind a large stored total is the signature of forgery; a small delta with real evidence behind it is drift. It also reads `leaderboard_periods/{timeFrame}_{periodKey}` and reports each period's status, because **repairing a row does not unwind an achievement already minted from the old number**. A period reading `finalized` means the award in `users/{uid}/achievements` needs separate attention; do not describe the backfill as having fixed it.
- **The report must never state an evidence finding it did not make.** A window that was derived and came back empty and a window that was never derived produce the same empty result and mean opposite things, so the removal reason travels from the derivation to the report (`LeaderboardRemovalReason`) rather than being inferred. A pruned closed daily row is routine housekeeping and is counted and worded separately; printing "0 eligible workouts" for a window nobody derived would make yesterday's honest row read exactly like a forged one, which is the distinction the dry run exists to draw.
- **Removing a row for an already-finalized period is a second, harsher act.** The achievement survives but its `leaderboardStatsId` provenance is gone, and that is not reversible, so the backfill refuses it unless `--allow-finalized-provenance-loss` is passed on top of `--include-closed-periods`. It is never implied by the broader flag.
  The guard is an **allow-list, not a deny-list**: a removal proceeds only when `leaderboard_periods/{timeFrame}_{periodKey}` is absent, which is the one positive signal the awards job has not run. `finalizing` is refused outright even with the flag - the finalizer holds it for up to `FINALIZING_LOCK_MINUTES` while reading exactly those rows, so deleting mid-read is a race rather than a decision. Any other status, including one a later finalizer adds or a document with no status field, also refuses: an unrecognised status means the tool cannot tell whether an award is being minted, and the safe answer to "I do not know" is no. **Where the two are in tension, refuse** - a removal wrongly refused costs a second run, a removal wrongly allowed destroys a permanent award.
  The status is read through `LeaderboardStatsTransaction.readPeriodFinalization` inside the same transaction that performs the removal, during its read phase (Firestore forbids reads after writes). A pre-run snapshot cannot see a lock taken afterwards; reading it transactionally makes a concurrent finalizer abort and retry the reconciliation so the decision is re-made.
- **Legacy `{uid}_{timeFrame}` rows can never be re-derived** - their identifier encodes no period, so a removal is final. They are not inert: `leaderboardRowsForPeriod` matches on `timeFrame` + `periodStartAt` with no constraint on document id and breaks ties by newest `lastUpdated`, so one can still win a permanent award, and the client write path this change deleted took their only sweeper (`LeaderboardRepository.deleteLegacyStats`) with it. `reconcileLeaderboardStats` reports them in `unresolvableRows` on every run, the backfill lists them in their own section, and only `--include-closed-periods` removes them.
- **Publication eligibility is derived server-side, never asserted by the client.** `functions/src/liveReplayLeaderboard.ts` re-derives every condition from the backed-up workout and ignores the participation's `leaderboardEligible` boolean; `WorkoutParticipation.leaderboardEligible` is a local record of what the device concluded, not an instruction the server obeys. Any new leaderboard gate follows the same rule: check evidence fields, never a client-written verdict.

### Champions
- `docs/champion-recognition.md` owns the champion and recap contract - `leaderboard_results`, `placings`, recaps, the champion push, and the product rules around them.
  Read it there; this section does not restate it.
- The finalizer writes a period's result and placings in the same commit as its awards, from the same award query and the same ranking.
  `functions/src/leaderboardResults.ts` is the one place a closed board is read, ranked and composed, and the backfill imports its compiled module rather than reimplementing it.
- A result that exists always has its placings behind it: when a pathological tie needs more than one commit, the result and the period's `finalized` status land together in the last one.
- A past board is frozen and never re-ranks.
  Identity on a placing stays current through the `champion` kind in `functions/src/publicIdentityPropagation.ts`, and account cleanup de-identifies a placing instead of deleting it, so a champion who deletes their account stays champion as `Anonymous Climber`.
- The climber count, community totals and most-climbs leader describe every climber on the period's Steps board, not the 250 rows the award query reads, so the finalizer pages the whole period for them.
- `scripts/backfill-leaderboard-results.mjs` rebuilds results for periods finalized before results existed.
  The awards minted at finalization decide who is placed and where: a recomputed rank that disagrees with an award is replaced by the awarded rank, and a climber the recomputed board ranks 1-100 without an award is not placed.
  Dry run is the default; `--commit` writes.

## Leaderboard UX Flow

### Global leaderboard tab - aggregate stats across the community
- **The tab root is one board, not a category hub.**
  `LeaderboardView` shows a single canonical metric (climb, workouts, duration, pace per the Week Start + Leaderboard Windowing rules) and switches between them through its title menu; there is no "see all" affordance and no per-metric detail route.
  The locked-metric mode that once backed one lost its last caller and was deleted, so a metric-detail route is a product decision to rebuild rather than a parameter to pass.
- The board filters by time frame (weekly, monthly, yearly, all-time) and by the demographic filters (age group, body weight, location).
- The board composes from focused, reusable subviews - time-frame picker, podium (top 3), pinned current-user row when not in podium, rank list. Don't reimplement these patterns per metric.
- The podium always renders three slots even when sparse; empty slots use a motivational empty-slot treatment.
- The current user appears in exactly one place at a time. If they're in the podium, they're not duplicated in the rank list below.
- **A rank is earned by climbing inside the window; it is never conferred by holding an account.** A climber with nothing logged this period is *unranked* - `LeaderboardCurrentUserReconciler` drops them from the ranked entries, and their pinned row renders with no rank number (`LeaderboardUserStanding.unranked`). Never synthesise one from list position: that is what put a "rank 2, 0 steps" row directly beneath a podium whose second plinth read `OPEN`. This is the live recurring board, not a completed climb, so the frozen-rank rule does not apply.
- Rank subtitles must be chase-oriented. Show earned percentile bands only at Top 1%, Top 5%, Top 10%, Top 25%, or Top 50%; never render low-value percentiles such as Top 98% or Top 100%. Below Top 50%, show the nearest meaningful steps target instead: Top 100 when unlocked, otherwise Top 10, or Top 50% when that is the relevant next tier.
- Active rank cards use this ladder: #1 `DEFENDING GOLD · X AHEAD`, tied #1 `TIED FOR GOLD`, #2 `X STEPS FROM GOLD`, #3 `X STEPS FROM SILVER`, #4-10 `X STEPS TO BRONZE`, #11-100 after the Top 100 population threshold `TOP 100 · X TO TOP 10`, and #11+ before that threshold `X STEPS TO TOP 10`.

### Per-climb leaderboard - completion times for one climb
- Top finishers (#1, #2, #3) get medal-color emphasis (see the medal tokens in the core guide's Design System). They're the *active* prize being chased.
- The climb's First Ascent holder is surfaced as a quiet, persistent annotation - permanent prestige, but visually secondary to the active leaderboard chase. See the First Ascent principle in `ascend-live-climbs`.
- Achievement terminology is locked to **Top 1**, **Top 3**, **Top 10**, and **Top 100**. Top 1 may be swapped to a product-approved label later, but it must be centralized as a single string constant.
  That is the awarding taxonomy, not the badge set: which badges a profile shelf renders from it - and why the Top 3 band badge gave way to the exact `#2` and `#3` placements read off each record's rank - belongs to `ascend-profile`.
- Achievement counts use cumulative inclusive counting: a Top 1 finish also counts toward Top 3, Top 10, and Top 100. Do not render these as mutually exclusive medal bands.
- Achievement counts are also **time-frame agnostic**: a weekly, monthly, and yearly Top 10 finish all count toward the same Top 10 badge, because the badge shows one total per band with no period noun.
  The time frame is preserved on the individual achievement record (`weekly_top_1`, `monthly_top_1`, …), which is what the achievement history sheet reads.
  The counters live in `profile_stats` as `top_N_finishes` - they were once named `top_N_weeks`, which read like a weekly-only tally and got the frame-agnostic behavior mis-filed as a bug.
  Changing what a badge counts is a product decision, not a bug fix.
- Per-climb leaderboards rank *completed attempts on one climb*, not aggregate community totals. They don't share a layout with the global aggregate leaderboards.
- What that board shows and what it is called are statements 4 and 5 of The rank model above: every completed attempt as its own row, titled `ALL TIMES`, with the shared field-size line (`60 COMPLETIONS`) pinned beneath the rows. The mechanics of that line - which surfaces may state a field at all, and where the noun comes from - live with the replay leaderboard architecture in `ascend-live-climbs`.
- **The board states a climber's own time and rank once - on their own row, wearing the YOU pill - and carries no separate personal rank summary above it.**
  History is the home for a climber's own results, and the hero card's finisher strip already carries the standing.
  The accepted cost is that a climber ranked past the 25-row page must scroll to find themselves; reintroducing a pinned current-user row is a product decision, not a fix.
  `ClimbDetailViewModel.hasPersonalCompletionStanding` is not leftover gating from that card: rank and rows arrive from two separate fetches, and it is the only thing stopping a climber who has just finished from being told nobody has (`ClimbLeaderboardPageContent`).

### Tie handling (applies to global and per-climb)
- Ties are ranked using **standard competition ranking** ("1, 2, 2, 4"). Tied users share the same rank; the next rank is skipped by the count of tied users. This matches the sports convention and honors the honest outcome.
- `CompetitionRanking` (`AscendApp/Shared/Models/`) is the only client-side definition of rank, and it mirrors the Cloud Functions ranking. Rank every client surface through it rather than by list position - a positional rank silently disagrees with the rank the server used to award achievements. A sort tiebreak (uid, document ID) exists to make ordering stable and must never influence rank.
- Don't break ties with secondary metrics (steps tie != floors tiebreaker; time tie != cadence tiebreaker). Adding a secondary criterion quietly changes what the leaderboard measures.
- Don't break ties with submission timestamp. First-to-submit is a property of when the user happened to climb, not how well they climbed.
- Match precision to perception. Per-climb completion times rank at second granularity; sub-second tiebreakers feel arbitrary and don't reflect anything users perceived during the attempt.
- Tied ranks must be visually obvious in the UI - same rank number on each tied row, "T" prefix or equivalent treatment. Don't render ties as if they were ordered.
- Podium display must handle tied top ranks (e.g. three users tied for #1) by giving each climber their own pedestal, filled in leaderboard order. A pedestal's position drives geometry only; the climber standing on it carries their own rank, so two climbers tied for gold both read "T1" in gold even though only one pedestal stands centre. `LeaderboardPodiumLayout` owns the slot assignment and the podium/list split - never key pedestals by rank or partition on `rank <= 3`, because repeated ranks silently drop climbers off both surfaces. The podium is a *visual* surface; the ranking rule is the source of truth.
- First Ascent is exempt - it's keyed on submission timestamp and is unambiguous by design. Two users may tie on the leaderboard, but only one submission reached the backend first.
