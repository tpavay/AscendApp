---
name: ascend-workout-model
description: Use when working on the canonical Ascend Workout model, or when wiring any new workout origin into it, which fires from integration and feature code outside the Workouts folder. Covers workout durability and cloud backup, heart-rate sidecar upload/restore and its validation contract, sync state and the sync coordinator, workout source vs participation separation, plausibility validation, workout measurement (steps, duration, SPM, StairMaster level mapping, historical percentile), the integrity gate keeping Live Climb and routine completions exclusive to their live sensor flows, the deprecated base-level/effort-score legacy, and the local-first SwiftData + Firestore contract with the workout schema open/closed rule.
---

# Workout Model

## The canonical integrity gate (referenced by climbs and routines)

Live Climb completions come only from the live headphone-motion attempt flow, and routine completions come only from the live routine flow. A routine completion cannot progress or complete a Live Climb. Live Climb eligibility is a quality gate, not a backfill.

Since 1.3.0 the live sensor flows are not the only way a `Workout` is created. A climber can type in a climb they did without a session, through `LoggedClimbService` and nowhere else; that climb is `WorkoutSource.manual` and its steps come from the climber. A climber can also bring in a stair stepper workout from Apple Health (removed by #437 on 2026-08-08, returned in 1.3.0), through `AppleHealthImportService` and nowhere else; that climb is `WorkoutSource.appleHealth`, its steps are the Health workout's own or, when it carries none, the steps Health counted while that workout ran (`HealthWorkoutStepRule`), and it is keyed by the workout's UUID in `Workout.healthKitUUID` and the `HealthWorkoutRecord` ledger (`docs/apple-health-import.md`). Neither ever becomes a Live Climb attempt, a routine completion, or anything the integrity gate above protects, and an imported workout that overlaps an Ascend live climb is not a second climb.

Passive interpretations of workout history (lifetime step milestones, climb-equivalent badges, collection counts) are *derived* readings - never participation records. They don't make a workout retroactively eligible for any leaderboard.

## Workout Source + Context Architecture

Three distinct concepts. Keep them cleanly separated - don't fold feature-specific data onto the canonical `Workout`.

**`Workout` is the canonical activity** - what the user actually did (date, duration, steps, floors, health metrics, notes, media). It carries enough to describe the session itself, but no feature-specific attribution.

**Source = how the data was captured.** In-app sensor capture (headphone motion), the Log a climb screen (`manual`) and the Apple Health import (`apple_health`) are the only sources anything writes today; the legacy `garmin`, `fitbit` and `hevy` values remain readable for old rows and are never written. `ClimbOrigin` (`live`, `healthImport`, `manual`) is the three-word reading of that raw value - a computed `Workout.origin`, never a second column - and a climber sees it in two places only: the Imports list and the footnote on a climb's own detail (`ClimbOrigin.detailFootnote`); no row, board, record or history list draws it. Provenance metadata lives on a separate provenance type, never on `Workout` itself.

**Participation = why the workout exists / what it counts toward.** Feature-specific attribution (climb attempt, routine, challenge, future contexts) lives on a separate participation type, never as nullable fields on `Workout`. New features add new participation kinds; they don't add nullable columns to the canonical type. This is the open/closed principle applied to the workout schema.

### Persisted shape and schema versioning
- Enums on `Workout` are stored as raw values, `source` included (`sourceRawValue`, with `source` as a computed accessor). A Codable enum cannot appear in a `#Predicate` - SwiftData rejects it with `unsupportedPredicate` - so a non-raw enum column is unfilterable, which is what forced source filtering to scan the whole store in ASCEND-IOS-1K.
- Everything else about changing that shape - the versioned schema and plan, what lightweight migration silently does to existing rows, and how an interrupted stage recovers - belongs to `ascend-data-migration`. Load it before editing the `@Model`.
- **`Workout.sourceMetadata` (the `HeadphoneMotionWorkoutMetadata` JSON bag) needs no migration to extend - it's a free-form string - but it is not a free budget.** `firestore.rules` rejects the whole workout write once the serialized string exceeds 4000 characters (`WorkoutRemoteSyncLimits.maximumSourceMetadataLength`). The one client-side guard is `HeadphoneMotionWorkoutMetadata.jsonString`, which sheds its least essential detail (the raw headphone names, then the oldest step corrections - the exact order is documented on `jsonString`) until the payload fits, and returns an oversized string only when nothing sheddable is left - so a new field that grows without bound still gets the workout refused. A long climb (a full 360-entry split-curve array, several tracking-gap step corrections) already sits close to that limit from the core fields alone, so a new field there is cheap only if it stays small and bounded. `TimeInterval`/`Double` fields are rounded (hundredths of a second for durations, one decimal for the step-accuracy discrepancy percent), `stepCorrections` is capped to the most recent 20 at construction, and each raw headphone name (captured at recording start and again at save) to 64 characters - reuse those before adding a genuinely new unbounded field.
  The split curve never grows past 360 entries however long the climb runs: `LiveReplaySplitSampler` doubles its interval and merges bucket pairs each time the curve fills, so every consumer reads `splitIntervalSeconds` from the metadata and never assumes 10 seconds.
  A curve written by 1.0-1.1 for a climb past the hour is the pre-fix clamp - its bucket 359 holds the finish - and is repaired on read by `LiveClimbWorkoutSummaryData.normalizedSplitSteps`, never rewritten (`ascend-live-climbs`).

### Integrity rules
- Sensor capture (headphone motion, future wearables) lives behind a shared service layer. The step / progress algorithm is pure compute - unit-testable without hardware. Sensor callbacks must run safely off the main thread; UI updates marshal back to main explicitly.
- **A climb nobody measured is held to `ClimbPacePolicy`, not the 220 sensor gate.** `WorkoutPlausibilityPolicy.hasPlausibleTotals(_ workout:)` reads `origin`: a live climb keeps 220, anything else is refused only at 300 steps/min so that every climb the Log a climb screen saves is one the cloud accepts. Between 220 and 300 the climb is saved with `leaderboardStatus == .excluded`; the check runs when the climb is saved and when its steps, time or date change (`Workout.refreshLeaderboardStatus()`, called from `EditWorkoutView` and `WorkoutHydrationService` only when those moved) and at no other time. A climb that started before the account was created is also `.excluded` whatever its pace, through the same refresh (`ClimbPacePolicy.startedBeforeAccount`, `AccountJoinDate`) - that is how the Apple Health history backfill stays off the boards. The device's verdict is a record for its own screens - `leaderboardStats.parseEligibleWorkout` derives eligibility again from the stored evidence and never reads it.
- **One silent board rule sits beside that verdict.** A session recorded twice counts once (`SessionDedupe`). It does not touch `leaderboardStatus`, records or copy; it lives in the server derivation and in the device's own totals (`LeaderboardWorkoutSnapshot`), and shared vectors hold the two together (`docs/apple-health-import.md`).
- **`steps` stays a non-optional `Int`, and zero on a non-live climb means "not recorded".** A Health workout with no step statistic imports with zero, and so does one whose Health steps fail the unsaveable test in `AppleHealthImportPolicy.importableSteps` (300 steps a minute or 120,000 steps): an import cannot be refused the way a typed save is, so the climb arrives asking for its steps. `Workout.isMissingSteps` / `recordedSteps` are the optional reading: no surface prints that zero as a count (`docs/apple-health-import.md` owns what each one says instead), `canHoldRecords` keeps the climb out of the records, and the leaderboard derivation does not count the climb until it has steps. Making `steps` a real `Int?` would be a column type change that rewrites every stored row for a number 263 call sites and the sync document read as an `Int`. Floors are always stored (`floors`, a decimal - `wholeFloors` is the pre-V8 whole-number column and `exactFloors` the decimal one, so read `floors`), derived exactly from steps unless the climber logged in floors, when they are what was typed, and the one conversion is `Workout.floorsToSteps` / `stepsToFloors` over `FloorsClimbed.stepsPerFloor`. Firestore holds a whole count as an integer and only a fractional one as a decimal (`FirestoreFloors`), so an older build reading a decimal takes its whole part and keeps the climb, and `leaderboardStats` refuses only floors that are not a finite non-negative number or exceed the climb's steps.
- Plausibility validation runs at the entry boundary, and the gate is the same for an edit and for a Live Climb completion. Be exact about what it actually checks: `WorkoutPlausibilityPolicy` refuses a non-positive duration and an average cadence above 220 steps/min for a live climb (300 for one nobody measured, above), and nothing else - it does not bound duration from above. A duration no human could have climbed is therefore caught upstream, where it is produced (`ActiveHeadphoneWorkoutDraftStore.maximumCreditableTrackingGap` clamps the one path that can invent one, a crash-recovered draft synced long after it started), and refused at the server by `isPhysicallyPossibleClimb` in `firestore.rules` - see `ascend-firebase-data`. Do not read this gate as covering more than cadence.
  Heart rate has exactly one definition of a usable reading (`WorkoutHeartRatePlausibility`), applied wherever Ascend first writes a sample into its own cache: the live sensor seam, the live capture buffer, and the HealthKit metrics reader.
  Filtering at ingress keeps the stored series, average, and maximum consistent for the life of the workout - an out-of-range summary is replaced from the retained samples instead of being reconciled downstream, and source records are never rewritten, only Ascend's derived copy.

## Workout Durability Architecture

Local-first with cloud backup. SwiftData is the editing surface and source of truth for in-flight UX; Firestore + Storage carry durable backups so a user's history survives reinstalls and crosses devices.

### Identity and storage
- Each workout has *one* durable identity - a stable UUID shared across the local `Workout`, its Firestore document at `users/{uid}/workouts/{workoutId}`, its heart-rate sidecar in Storage, and any associated media. One identity = cleanup and repair flows can act on all resources at once.
- That identity has exactly one document-id spelling: the uppercase UUID string.
  `firestore.rules` rejects any other casing on `users/{uid}/workouts/{workoutId}`, the client builds every workout document reference through `WorkoutDocumentID`, and Admin SDK scripts go through `scripts/lib/workout-document-id.mjs`.
  Mixed casing silently forks one workout into two documents, so restore-time collisions are deduplicated newest-wins and recorded as `workout_backup_case_variant_duplicate`; existing dev/staging twins are merged by `scripts/cleanup-case-variant-workout-ids.mjs` (dry-run by default, production refused).
- Firestore stores the workout's metadata and summary fields (averages, max HR, totals). Large time-series data (heart-rate samples) goes to Storage as a compressed sidecar - never embedded in Firestore documents. Firestore holds only pointers and summaries.
  The sidecar's owner-scoped path is derived in exactly one place (`WorkoutHeartRateStoragePath`) from the same canonical workout id, and a download whose stored reference points anywhere else is rejected rather than followed.
  The pointer also carries integrity metadata (object schema version, compressed byte count, sha256) so a restore can prove the object it fetched is the one the envelope promised.
- A workout is *fully synced* only when every component (Firestore document + Storage sidecar + media uploads) has succeeded. Partial success is not success.

### Sync state
- Per-workout sync *verdict* (owner, last-modified, last-synced, status, last error) lives *on the local `Workout` itself*. `Workout.remoteSyncStatus` is the single answer to "is this climb in the cloud", exposed as `Workout.isSyncedToCloud`.
- The *retry schedule* is a separate model, `WorkoutSyncOutboxEntry`, one row per not-yet-synced workout. Separate because `Workout` carries relationships: freezing its shape would force frozen copies of `WorkoutSourceLink` and `WorkoutParticipation` across two shipped schema versions, where a brand-new model keeps the stage lightweight. Schedule there, verdict on the workout - the two can never disagree.
- Pending remote deletes are tracked on a separate model for the same reason.

### The retry schedule
Seven surfaces call `WorkoutSyncCoordinator`, so three triggers can consume three attempts in the same millisecond. The rules that follow from that, all owned by `WorkoutSyncRetryPolicy` and `WorkoutSyncOutboxEntry` - read their doc comments before changing a number:

- **Eligibility is a persisted absolute date** (`nextEligibleAttemptAt`), never a bare counter, and it survives relaunch. Offsets are coarse (0s to 24h over seven attempts) because Firestore's SDK already retries the transport; this layer decides when a *logical* backup is worth re-offering. Jitter is upward-only, so the no-earlier-than guarantee holds.
- **Only a genuine remote verdict consumes an attempt.** `cancelled` and `offline` never do - charging a tab switch as evidence is how one stuck workout produced 499 events (`WorkoutSyncFailureCategory.consumesAttempt`).
- **Every stop rule is conjunctive with elapsed time.** The series ends only once the schedule is walked *and* the final offset has elapsed; refusals stop automatic attempts only after 3 of them *and* 30 minutes.
- **`permissionDenied` is `refused`, not `malformed`.** A deployable rules defect emits the identical code, so no client-only classifier can call it permanent. It stays re-openable.
- **Uploads wait for app access, so an unpaid climber records no refusals.** `WorkoutSyncCoordinator.holdsUploadsForAppAccess` holds them back unless access is known to be held, and the climbs stay pending. Only an entitlement known to be inactive writes the per-account hold marker; an unknown one is waited out, so a paying climber's ordinary launch re-opens nothing. `docs/apple-health-import.md` owns why, and `workout_sync_app_access_hold_enabled` turns the hold off.
- **A stop is re-openable without a release.** Three triggers, each keyed on a persisted marker so it fires once per change rather than once per pass, and all gated by `workout_sync_recovery_reopen_enabled`. A climber holding access with that hold marker set re-opens only `refused` series, once, because a refusal from before the purchase says nothing about a climber who has paid. The recovery basis is `buildIdentity|workout_sync_recovery_epoch`; when it moves, every stopped workout gets exactly one more automatic attempt. `firestore.rules` deploys independently of app releases, so the epoch is the only lever that unsticks a fleet after a rules fix - see `docs/remote-config-kill-switches.md`. The climber signing back in re-opens only the series whose recorded blocker is `authentication`, because an `authentication` series outlives a day before it exhausts and those climbs have scrolled into history by the time the sign-in is repaired. Screen appearances, tab switches and a cold-launch session restore deliberately do not qualify; neither does a repaired sign-in for a refused or malformed series, which is a statement about the bytes rather than the credentials.
- **A local edit is a new payload revision** and restarts the series; manual retry re-offers the same bytes and deliberately does not.

### The sync surface
- Whether a climb says it is not in the cloud is gated on `Workout.isSyncedToCloud` alone, never on retry machinery (`== .rejected`, a view-local in-flight flag). Both made the warning vanish the moment a climber tapped retry.
- `WorkoutSyncPresentation` is the only thing the row switches on, derived by the coordinator rather than in a view body. The copy is locked - see `ascend-brand-voice`.
- Manual retry is unlimited; only the *automatic* series stops.

### Orchestration
- A single sync coordinator owns all pending remote work. Mutations don't write to Firestore directly - they update local sync state and kick the coordinator.
- Backup is mutation-driven (immediate after each mutation), not deferred to next launch. The coordinator also runs on authenticated bootstrap and foreground repair to recover missed or failed work.
- Ordering: deletes before upserts; Storage sidecars before the Firestore document that references them; overlapping requests coalesced so launch / auth / lifecycle hooks don't produce duplicate remote work.
  Workout deletion is sidecar-first for the same reason - removing the heart-rate object ends active access before the envelope that points at it disappears.
  Stopping a stale client from recreating either record needs revisioned tombstones plus a grace period, which is deliberately a later durability slice, not something this ordering already solves.
- The uploaded document is always derived from the canonical envelope (`FirestoreWorkoutDocument.replacingHeartRateSeries`), never re-assembled field by field. A hand-built copy silently drops every field added since it was written - that is how participations were lost on the heart-rate upload path.
- Media uploads are part of the durability contract. When media changes after upload completion, the workout is re-marked pending and the backup is republished.

### Restore
- Restore is the other half of durability, not a bonus: a clean signed-in device re-downloads the heart-rate sidecar, so an empty local series is authoritative only when the workout's `WorkoutHeartRateRestoreStatus` says it is (`notNeeded` / `ready`).
  Every other status means "not restored yet". Detail-view rendering and the upload path must read that status instead of inferring "this workout has no heart rate" from local emptiness.
- A pending, retrying, or unavailable restore carries the last known sidecar reference forward on the next upsert, so a device that never restored the series cannot orphan it.
  The one exception is a sidecar the server reported as missing: that reference is dropped, because a dangling pointer would fail every other clean device's restore forever.
- A downloaded sidecar is validated before it is trusted - owner-scoped path, encoding, size, sha256 and byte count, schema version, workout id, sample count, per-sample plausibility, and series bounds against the reference.
  The schema version is the one exact match in that list: `WorkoutHeartRateSidecarValidator` requires the blob to carry `WorkoutHeartRateStorageBlob.currentSchemaVersion`, so bumping that constant strands every already-uploaded sidecar as `.malformed` unless the validator is taught to read the older shape at the same time.
  Every failure resolves to one case of `WorkoutHeartRateSidecarError` - missing, forbidden, and integrity/schema faults are distinct from transient ones - and is recorded as a privacy-safe diagnostic carrying the error class, not sample values.
  Only transient failures retry automatically, riding the app-wide connectivity lifecycle rather than a private retry loop; anything else waits for the explicit retry affordance on the workout.
- Hydration is idempotent and runs more than once per process. Only the first pass merges remote documents into existing local workouts - later passes retry sidecars and never re-apply a remote document over a local edit.
  A workout already queued for remote deletion is never re-inserted from its surviving remote copy.
- Schema-one references uploaded before integrity metadata existed carry none of it, so those fields stay optional on the reference and in `firestore.rules`. Absent means "unverifiable, still restorable", never "invalid" - restoring an older backup must keep working.

### Boundaries
- Private workout backups are *private*. Future public sharing, posts, comments, or likes must use *separate public data models* - they don't read private workout documents directly. The privacy boundary is data-model separation, not just security rules.
- Multi-account-on-same-device is not yet supported. Local workout history assumes one user per install; shared local history across accounts is out of scope until intentionally designed.

## Workout Measurement

Workouts are described by **absolute, measured signals** - steps, duration, cadence (steps per minute), and optional supporting data (heart rate, calories, RPE, added weight). There is no user-calibrated effort score, no base level, no relative-to-fitness intensity calculation. We trust what was measured.

**Why no base level:** the personalization it enables - adjusting workout effort relative to a personal baseline - isn't load-bearing. Live Climbs are target-step-count challenges (same target for everyone). Routines expose their own absolute difficulty (level + duration sequences) for self-selection. Leaderboards rank by absolute metrics. Best Efforts compares the user to their own past. None of these need a fitness baseline, and asking for one at onboarding adds friction before the user has felt any value.

**What stays:**
- The canonical mapping between StairMaster levels (1-25) and steps-per-minute is preserved as a **display utility**. Surfaces that want to show "you stepped at the equivalent of level 8" alongside a workout's cadence read from this shared mapping - don't duplicate the math.
- Historical percentile remains as a ranking layer over absolute metrics, computed against the user's own workout history ("harder than 85% of your past sessions"). It's a personal benchmark, not a calibrated effort definition.
- Every workout mutation (create, edit, delete) still triggers a recompute of derived data - Best Effort inputs, percentile snapshots, local leaderboard aggregates. Surfaces reading derived values trust them to be current.

**What's deprecated (don't extend):** base level state (seed value, auto-calculated estimate, manual override); "fitness level" terminology and migration code; user-calibrated effort score; base-level seeding UI in onboarding; manual base level override in settings.

Existing code for these can stay until the cleanup task lands, but treat it as legacy - don't add features through it, don't introduce new dependencies on it, and prefer absolute metrics in new code.

## Reference
- Changing what `Workout` persists - adding, removing, renaming or retyping a stored property - is a schema migration; see `ascend-data-migration` before editing the `@Model`.
- `docs/heart-rate-zones-plan.md` - heart rate zones (marked POST-LAUNCH parked).
