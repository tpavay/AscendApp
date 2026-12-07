# Email schedule

Every email the backend can send, when it fires, who gets it, and what stops one climber from getting two on the same day.
Code: the producers named below, the worker `functions/src/email/processor.ts`, and the one-email-a-day rule `functions/src/email/dailyEmailCap.ts`.
The queue, consent and type gates are owned by `.claude/skills/ascend-web-email`, and the drip emails by `docs/lifecycle-drip-emails.md`.

Whether an email reaches anyone in an environment is still `TRANSACTIONAL_EMAIL_CONFIG.enabledEmailTypes`, which this schedule does not change.
Production delivers only `drop_announcement` today (`functions/enabled-email-types.json`).

## Every email type

| Email type | When it fires | Who gets it | What stops a duplicate or a collision |
|---|---|---|---|
| `monthly_recap_active`, `monthly_recap_inactive` | The 1st, 9:00 on the climber's own clock; the 2nd where that 9:00 falls before the month has closed plus one hour (UTC+9 and east) | Climbers who climbed last month, or who have climbed before and are 1, 2 or 3 months away | Dedupe key `monthly-recap:{periodKey}:{uid}`. Reserves the climber's day before their morning. Daily cap, priority 50 (highest), deferred on a collision |
| `weekly_recap_active`, `weekly_recap_inactive` | Monday, 9:00 on the climber's own clock; Tuesday for UTC+9 and east | Climbers who climbed last week, or who have climbed before and are 1, 2 or 4 weeks away | Dedupe key `weekly-recap:{periodKey}:{uid}`. On a Monday that is the 1st, the weekly is not sent to anyone the monthly goes to (`monthlyEmailGoesInstead`). Reserves the day. Daily cap, priority 40, deferred |
| `first_ascent_claimed`, `first_climb_completed`, `leaderboard_first_place` | No producer yet | - | Daily cap, priority 30, deferred |
| `drip_paywall_abandoned` | Sweep every 15 minutes, 2 to 8 hours after the first paywall was shown | Saw the first paywall and never closed it | Dedupe per climber. Re-checked at send (`dripEligibility.ts`). Daily cap, priority 25, deferred |
| `drip_free_week_unused` | Sweep every 15 minutes, 24 to 30 hours after the free week started | On the free week with no climb yet | As above |
| `onboarding_abandoned_before_paywall`, `onboarding_abandoned_after_paywall` | No producer yet | - | Daily cap, priority 25, deferred |
| `birthday` | Hourly, the first run between 9:00 and 21:00 on the climber's birthday, on their own clock | Climbers with a birth date who opted in | Dedupe key per climber and year. Daily cap, priority 20, **skipped** on a collision: a birthday email the next day is wrong |
| `drop_announcement` | When the operator runs `scripts/send-drop-email.mjs` | Every opted-in climber, for one climb drop | Dedupe key per drop and climber. Daily cap, priority 10 (lowest), deferred |
| `drip_trial_reminder` | Sweep every 15 minutes, 24 to 2 hours before the welcome trial ends | On the welcome product's 7-day trial, not cancelled | Dedupe per trial. **Not capped**: a charge warning a day late lands after the charge |
| `rating_positive_followup`, `rating_negative_feedback` | Within a minute of the in-app rating answer | The climber who answered | Dedupe per climber. **Not capped**: it answers something the climber just did |

Admin feedback notifications go to the team, not to a climber, and are not queued.

## One email a day

A climber gets at most one capped email per day on their own clock.
The day is the date at the moment the worker sends, in the zone below, and it is held in `users/{uid}/email_days/{YYYY-MM-DD}`.

- **Recaps reserve their morning.** A recap sweep that runs before a climber's 9:00 writes the day as `reserved` for that recap, so an announcement processed earlier that day is pushed to the next day rather than taking the recap's slot.
  A later sweep that finds the recap will not go out after all (the climber came back, unsubscribed, or its window was missed) gives the reservation back.
- **The worker claims the day** before it renders a capped email, in a transaction.
  It may take a day nobody holds, a day its own email already holds, or a day reserved (not yet claimed) by a lower-priority email.
  A sent or claimed day is never taken over.
- **A loser is deferred or skipped.** A deferred job is requeued for 9:00 the next local day, at most 7 times, then skipped. A birthday is skipped at once.
- **The day is given back** if the email cannot be sent (an invalid payload, or a failure that will not retry), and marked `sent` once it is.
- The cap is a no-op for a type an environment does not deliver, because the worker skips that job before it reaches the cap.

Two capped emails queued for the same day therefore end as one sent and one moved or dropped, whichever reaches the worker first, and a recap always wins its own morning.

In production, where only `drop_announcement` is delivered, the one collision the cap can cause today is two drops announced on the same local day: the second waits for 9:00 the next morning, and `scripts/send-drop-email.mjs --status` counts it as `queued` until then.

## The climber's time zone

Resolved in this order (`functions/src/email/climberTimeZone.ts`):

1. The zone the app reported, `users/{uid}/lifecycle/state.device.timeZone`.
   The app sends it on every launch and foreground where it changed (`ClimberTimeZoneReporter`, the `time_zone_observed` lifecycle event), for every signed-in climber.
2. The newest of the climber's push devices that carries one (`notification_devices`), written only when notifications are allowed.
3. The zone the profile's region, city or country implies (`functions/src/email/locationTimeZone.ts`).
4. `America/Chicago`.

Recap periods stay UTC windows, the same as the leaderboards they describe; only the send moment is local.
The recap send functions run every 15 minutes from one hour after the close through the next day, and a recap whose morning passed without a sweep is made up until 21:00 local, then not sent (`recapEmails.sendWindowMissed`, at error level).
Daylight saving needs no special case: the send moment is computed from the zone database for that date, so 9:00 is 9:00 on the day the clocks change.
