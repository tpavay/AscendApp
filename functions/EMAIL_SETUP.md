# Transactional Email Setup

Ascend's Cloud Functions use the `TRANSACTIONAL_EMAIL_CONFIG` JSON secret for background transactional email delivery.

## Secret shape

```json
{
  "provider": "resend",
  "apiKey": "re_xxxxxxxxx",
  "enabledEmailTypes": "all",
  "environmentLabel": "STAGING",
  "feedbackNotificationEmail": "tyler@ascendstepper.com",
  "fromEmail": "hello@updates.ascendstepper.com",
  "fromName": "Ascend",
  "replyTo": "support@ascendstepper.com",
  "unsubscribeSigningKey": "a-long-random-secret-of-at-least-32-chars",
  "websiteUrl": "https://ascendstepper.com"
}
```

## Resend prerequisites

- Verify the sending domain in Resend before deploying.
- Use a sender address from that verified domain for `fromEmail`.
- Keep the API key only in Secret Manager or local emulator secret overrides.
- `feedbackNotificationEmail` is optional. Admin email for feedback notifications. Falls back to `replyTo`, then `fromEmail`.
- Unknown keys are ignored, so a deployed secret still carrying the retired `betaInviteUrl` is harmless and can be dropped on the next rotation.

### Required fields

`provider`, `apiKey`, `fromEmail`, and `fromName` are required, plus the three below, and `environmentLabel` everywhere except production.
`getTransactionalEmailConfig()` throws when any is missing or invalid, which fails every transactional send, so set them in each environment's secret *before* deploying functions.
See CLAUDE.md, Firebase Hosting, for why these two fail loudly rather than defaulting.

- `unsubscribeSigningKey` is **required** and must be at least 32 characters. It signs the HMAC unsubscribe tokens in outgoing email. Rotating it invalidates the unsubscribe links in already-delivered mail, so treat it as long-lived.
- `websiteUrl` is **required** and must be an https URL. It is the host the unsubscribe link points at, and the trailing slash and fragment are normalized away.
- `enabledEmailTypes` is **required**: `"all"`, or a list of email types such as `["drop_announcement"]`.
  It decides which queued email this environment delivers.
  `processEmailJobs` marks a job of any other type `skipped` and never sends it, even after the type is enabled later.
  The setting is read when the worker handles a job, so a job still waiting in the queue at the moment of a change follows the new setting.
  An unknown or misspelt type name fails the config check.
  An empty list delivers nothing.
  Admin feedback notifications are not gated by it.
  `functions/enabled-email-types.json` records each project's value, and the secret checks refuse a secret that disagrees with it (`docs/functions-secret-versions.md`, Enabled email types).
- `environmentLabel` is **required unless `websiteUrl` is the production site** (`https://ascendstepper.com`), and production leaves it out.
  It is 2 to 12 upper case letters or digits: `DEV`, `STAGING`.
  Every message that environment sends is marked in three places: the sender name (`Ascend STAGING`), the subject (`[STAGING] ...`), and a banner at the top of the body and of the plain-text part.
  Test accounts carry real addresses, and without the marks a recap from dev or staging cannot be told from a production one.

## Local emulator

Firebase's Cloud Functions emulator can override secret values with `functions/.secret.local`.

```dotenv
TRANSACTIONAL_EMAIL_CONFIG={"provider":"resend","apiKey":"re_xxxxxxxxx","enabledEmailTypes":"all","environmentLabel":"LOCAL","fromEmail":"hello@updates.ascendstepper.com","fromName":"Ascend","replyTo":"support@ascendstepper.com","unsubscribeSigningKey":"a-long-random-secret-of-at-least-32-chars","websiteUrl":"https://ascendstepper.com"}
```

## Deploying the secret

This creates the secret in a project that has none.
To change a secret that already exists in staging or production, never start from a local file: follow `docs/functions-secret-versions.md`, which builds the new version from the one the deployed functions are bound to and pins it.

Create a local JSON file with the secret payload above, then load it into Secret Manager.
The CLI version is pinned repo-wide; see `docs/dependency-security.md` before changing it.

```bash
npx -y firebase-tools@15.22.1 functions:secrets:set TRANSACTIONAL_EMAIL_CONFIG --data-file /absolute/path/to/transactional-email-config.json --format=json
```

Deploy the Firestore rules, indexes, and Cloud Functions after setting or rotating the secret:

```bash
npx -y firebase-tools@15.22.1 deploy --only firestore:rules,firestore:indexes,functions
```

## Current behavior

- The scheduled `processEmailJobs` worker sends queued transactional app emails. It asserts the secret config once per invocation before claiming any job, so a mis-ordered deploy fails the whole run loudly instead of per message.
- `email_jobs` stores queue state, attempts, retry timing, and provider metadata.
- Retryable provider failures are requeued automatically; permanent failures are marked on the job.

## Unsubscribe

- Every email addressed to a user carries RFC 8058 one-click `List-Unsubscribe` headers and a footer unsubscribe link, both derived from the job's `recipientUid`.
- Admin feedback notifications carry neither. They have no `recipientUid`, so there is no per-recipient preference an unsubscribe could flip.
- Links point at `/api/unsubscribe`, a Hosting rewrite to the `unsubscribeFromEmails` function, and carry an HMAC token signed with `unsubscribeSigningKey`. Tokens do not expire, so links outlive the message.
- `GET` renders a confirmation page and does not act; `POST` performs the opt-out and sets `lifecycleEmailsEnabled: false`. See CLAUDE.md, Firebase Hosting, for why that split is load-bearing.
- The write merges into `users/{uid}/communication_preferences/current`, so the push notification preference survives.
- The app writes the same preference through `recordLifecycleEvent` from two places: the switch on the Email screen, reached from Settings, Notifications, and the opt-in checkbox on the onboarding notifications step.
- Every write of `lifecycleEmailsEnabled` carries `lifecycleEmailsSource` and is stamped with a server-derived `lifecycleEmailsDecidedAt`. That trio is the consent record beehiiv can ask to see: the answer, where it was given, and when. A write that carries the flag without a source is rejected, so a decision can never inherit the source of the one before it. The app may only claim `onboarding` or `settings`; `email_link` is written server-side by the unsubscribe endpoint and no client can claim it.

## Lifecycle email automation

- `recordLifecycleEvent` writes validated app lifecycle events under `users/{uid}/lifecycle_events`.
- A malformed OPTIONAL field never rejects the call. The server normalizes what it can into the lifecycle key shape, falls back the way an absent value already does when it cannot, and records the repair in the event document's `fieldNotes` array plus a `logger.warn`. Required keys and enums stay loud, because those name the event and a repaired one would be an invented claim.
- That split exists because the opposite cost a live release. The paywall sends `String(describing: paywallInfo.closeReason)`, which prints a Swift enum as `manualClose`, and for two months every production paywall dismissal was rejected outright with `reason must be a lifecycle key.` (Sentry ASCEND-IOS-1). An optional field the server is happy to do without may not decide whether the surrounding event survives, and a value it had to repair may not vanish silently. Repairing the value is the server's safety net, not the contract: #527 tracks giving the client an owned key so nothing needs repairing. `functions/test/lifecycle.test.ts` holds the regression tests for both halves of the split.
- `onLifecycleEventEmailAutomation` listens for `rating_prompt_answered_v1`.
- If the user answered `yes`, it queues `rating_positive_followup`.
- If the user answered `no`, it queues `rating_negative_feedback`.
- The job ID is deterministic from `rating-prompt-answer-email:{uid}`, so the prompt can only enqueue one follow-up email per user.
- The automation queues only when `users/{uid}/communication_preferences/current.lifecycleEmailsEnabled` is explicitly `true`. An absent preference is not consent: nobody answered, so nothing is sent, and the gate must never be softened back to `!== false`.
- The scheduled `processEmailJobs` worker re-reads that same preference right before it sends, and sends the queued email through Resend only if it still passes. Both gates are required: a retrying job can be hours old, so the user may have unsubscribed since it was queued.
- A job suppressed at send time gets the terminal `skipped` status, never `failed`. Nothing went wrong and there is nothing to retry.
- The gate applies only to jobs carrying a `recipientUid`.

## Feedback notifications

- `onFeedbackCreated` fires on `feedback/{feedbackId}` document creation.
- Sends an admin notification email directly via Resend (not queued).
- Recipient is `feedbackNotificationEmail` from the secret (falls back to `replyTo`, then `fromEmail`).
- `replyTo` on the notification email is set to the submitting user's email when present and valid, so replying goes directly to the user.
- Notification delivery metadata is written back onto the feedback document:
  - `adminNotificationStatus`: `"sent"` or `"failed"`
  - `adminNotificationSentAt`: timestamp (on success)
  - `adminNotificationLastAttemptAt`: timestamp
  - `adminNotificationErrorCode`: error code string or `null`
- Delivery failures are logged but do not throw — the feedback data is already persisted in Firestore.
