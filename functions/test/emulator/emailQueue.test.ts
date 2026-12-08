/**
 * The email queue's surviving producer, against a real Firestore.
 *
 * The unit suite proves the render map and the retry table in isolation. It
 * cannot prove the thing the waitlist removal actually has to survive: a
 * queued job written by an older build, sitting in Firestore next to live
 * work, when the worker picks the batch up. This suite runs the real
 * rating-prompt producer and the real scheduled worker against the Firestore
 * emulator, with only the Resend HTTP call stubbed.
 *
 * Lives under test/emulator/ so `npm test` (glob: lib/test/*.test.js) does not
 * pick it up without a Firestore behind it. `npm run test:emulator` runs it,
 * one file at a time: every suite in this directory shares the one emulator
 * database and wipes it between tests, so running two of them concurrently
 * would clear one suite's seed data mid-test.
 */

import test, {before, beforeEach} from "node:test";
import assert from "node:assert/strict";
import * as admin from "firebase-admin";
import {
  buildRatingPromptEmailDedupeKey,
  onLifecycleEventEmailAutomation,
} from "../../src/email/automation.js";
import {processEmailJobs} from "../../src/email/processor.js";
import {
  buildEmailJobId,
  enqueueLifecycleEmailIfAllowed,
} from "../../src/email/queue.js";
import type {
  EmailJobDocument,
  EmailJobPayload,
  EmailType,
} from "../../src/email/types.js";
import {
  dailyEmailDayKey,
  dailyEmailDayRef,
  dailyEmailRuleFor,
  reserveDailyEmailDay,
} from "../../src/email/dailyEmailCap.js";
import {nextLocalDayAtHour} from "../../src/email/localSendTime.js";
import {
  buildActiveRecapEmailPayload,
  buildRecapDedupeKey,
} from "../../src/recapEmails.js";

const EMAIL_JOBS = "email_jobs";
const RATING_PROMPT_EVENT_ID = "rating_prompt_answered_v1";
const uid = "climber-1";
const recipientEmail = "climber@example.com";
// What the deleted producer wrote: a dedupe key namespaced to the waitlist.
const RETIRED_JOB_ID = buildEmailJobId("waitlist-welcome:abc123");

interface StubbedSend {
  from: string;
  headers: Record<string, string>;
  html: string;
  subject: string;
  text: string;
  to: string[];
}

let db: admin.firestore.Firestore;
let sends: StubbedSend[] = [];

before(() => {
  // Never let this suite pass by quietly doing nothing. Without an emulator
  // the Admin SDK would reach for real credentials, and a skip here would read
  // as a green queue check that never ran.
  assert.ok(
    process.env.FIRESTORE_EMULATOR_HOST,
    "FIRESTORE_EMULATOR_HOST is unset - run this through npm run test:emulator"
  );

  resetEmailConfig();

  // The only stubbed edge. Everything between the lifecycle event and this
  // call is the shipped code path.
  globalThis.fetch = (async (url: string, init: RequestInit) => {
    assert.equal(url, "https://api.resend.com/emails");
    const body = JSON.parse(String(init.body)) as StubbedSend;
    sends.push(body);
    return new Response(JSON.stringify({id: `resend-${sends.length}`}), {
      headers: {"Content-Type": "application/json"},
      status: 200,
    });
  }) as unknown as typeof fetch;

  admin.initializeApp({projectId: "demo-ascend-leaderboard-derivation"});
  db = admin.firestore();
});

beforeEach(async () => {
  sends = [];
  resetEmailConfig();
  await clearEmailJobs();
});

test("a climber answering the rating prompt still gets their email",
  async () => {
    await seedUser();
    const eventRef = await seedRatingPromptAnswer("yes");

    await runProducerFor(eventRef);
    await processEmailJobs.run({} as never);

    const job = await readJob(
      buildEmailJobId(buildRatingPromptEmailDedupeKey(uid))
    );

    assert.equal(job.type, "rating_positive_followup");
    assert.equal(job.status, "sent");
    assert.equal(job.provider, "resend");
    assert.equal(job.providerMessageId, "resend-1");
    assert.equal(job.lastErrorCode, null);
    assert.equal(sends.length, 1);
    assert.deepEqual(sends[0].to, [recipientEmail]);
    // Production: no environment label, so nothing marks the message.
    assert.equal(sends[0].from, "Ascend <hello@updates.ascendstepper.com>");
    assert.doesNotMatch(sends[0].subject, /^\[/);
    assert.doesNotMatch(sends[0].html, /test email/i);
    assert.match(sends[0].html, /\/api\/unsubscribe\?token=/);
    assert.match(
      sends[0].headers["List-Unsubscribe"],
      /^<https:\/\/ascendstepper\.com\/api\/unsubscribe\?token=/
    );
  });

test("a queued waitlist job left over from an older build fails by name",
  async () => {
    await seedUser();
    await seedRetiredWaitlistJob();

    await processEmailJobs.run({} as never);

    const job = await readJob(RETIRED_JOB_ID);

    assert.equal(job.status, "failed");
    assert.equal(job.lastErrorCode, "invalid_payload");
    assert.equal(
      job.lastErrorMessage,
      "unsupported_email_type:waitlist_welcome"
    );
    assert.equal(job.attemptCount, 1);
    assert.equal(job.sentAt, null);
    // The retired job is retired, not retried: nothing was handed to Resend.
    assert.equal(sends.length, 0);
  });

test("a retired job in the batch does not stop the live one beside it",
  async () => {
    await seedUser();
    await seedRetiredWaitlistJob();
    const eventRef = await seedRatingPromptAnswer("no");
    await runProducerFor(eventRef);

    await processEmailJobs.run({} as never);

    const retiredJob = await readJob(RETIRED_JOB_ID);
    const liveJob = await readJob(
      buildEmailJobId(buildRatingPromptEmailDedupeKey(uid))
    );

    assert.equal(retiredJob.status, "failed");
    assert.equal(liveJob.type, "rating_negative_feedback");
    assert.equal(liveJob.status, "sent");
    assert.equal(sends.length, 1);

    console.log("email_jobs after the batch: " + JSON.stringify([
      summarize(RETIRED_JOB_ID, retiredJob),
      summarize(
        buildEmailJobId(buildRatingPromptEmailDedupeKey(uid)),
        liveJob
      ),
    ], null, 2));
  });

test("mail from a test environment says so in three places",
  async () => {
    // Dev and staging send to test accounts that carry real addresses. What
    // the provider is handed must be unmistakable: the sender, the subject
    // and a banner ahead of everything else in the body.
    process.env.TRANSACTIONAL_EMAIL_CONFIG = JSON.stringify({
      ...JSON.parse(String(process.env.TRANSACTIONAL_EMAIL_CONFIG)),
      environmentLabel: "STAGING",
      websiteUrl: "https://ascend-staging-fa7d5.web.app",
    });
    await seedUser();
    await runProducerFor(await seedRatingPromptAnswer("yes"));

    await processEmailJobs.run({} as never);

    assert.equal(sends.length, 1);
    assert.equal(
      sends[0].from,
      "Ascend STAGING <hello@updates.ascendstepper.com>"
    );
    assert.match(sends[0].subject, /^\[STAGING\] /);
    assert.match(sends[0].html, /<body\b[^>]*><table[^>]*bgcolor="#F5A623"/);
    assert.match(sends[0].html, /STAGING test email/);
    assert.match(sends[0].text, /^\[STAGING TEST EMAIL\]/);
    // The unsubscribe link still goes to this environment's own endpoint.
    assert.match(
      sends[0].headers["List-Unsubscribe"],
      /^<https:\/\/ascend-staging-fa7d5\.web\.app\/api\/unsubscribe/
    );
  });

test("a type switched on later delivers only mail queued after the switch",
  async () => {
    // Production holds recaps and rating follow-ups back while their
    // producers keep running. The day a type is switched on, nothing it
    // produced while it was off may arrive.
    const lateUid = "climber-2";
    const lateEmail = "late@example.com";
    const earlyJobId = buildEmailJobId(buildRatingPromptEmailDedupeKey(uid));
    const recapJobId = buildEmailJobId(`weekly-recap:2026-W40:${uid}`);
    await seedUser();
    await seedUser(lateUid, lateEmail);

    setEnabledEmailTypes(["drop_announcement"]);
    const earlyEvent = await seedRatingPromptAnswer("yes");
    await runProducerFor(earlyEvent);
    const recap = {
      dedupeKey: `weekly-recap:2026-W40:${uid}`,
      emailType: "weekly_recap_active" as const,
      payload: {},
      recipientEmail,
      sourceRef: null,
      uid,
    };
    assert.equal(await enqueueLifecycleEmailIfAllowed(db, recap), "queued");
    await processEmailJobs.run({} as never);

    assert.equal((await readJob(earlyJobId)).status, "skipped");
    assert.equal((await readJob(recapJobId)).status, "skipped");
    assert.equal(sends.length, 0);

    setEnabledEmailTypes("all");
    await processEmailJobs.run({} as never);

    // The worker only ever picks up queued jobs, and nothing requeues a
    // skipped one.
    assert.equal(sends.length, 0);

    // A producer firing again for the same climber or the same period finds
    // its dedupe key already taken, so the held-back mail is not requeued.
    await runProducerFor(earlyEvent);
    assert.equal(
      await enqueueLifecycleEmailIfAllowed(db, recap),
      "already_queued"
    );
    await processEmailJobs.run({} as never);

    for (const jobId of [earlyJobId, recapJobId]) {
      const held = await readJob(jobId);
      assert.equal(held.status, "skipped", jobId);
      assert.equal(held.attemptCount, 0, jobId);
      assert.equal(held.sentAt, null, jobId);
    }
    assert.equal(sends.length, 0);

    // Mail queued after the switch is delivered as usual.
    const lateEvent = await seedRatingPromptAnswer("yes", lateUid);
    await runProducerFor(lateEvent, lateUid);
    await processEmailJobs.run({} as never);

    const late = await readJob(
      buildEmailJobId(buildRatingPromptEmailDedupeKey(lateUid))
    );
    assert.equal(late.status, "sent");
    assert.equal(sends.length, 1);
    assert.deepEqual(sends[0].to, [lateEmail]);
  });

test("a job still waiting when its type is switched on is delivered",
  async () => {
    // The setting is read when the worker handles a job, not when the job is
    // queued. The worker runs every minute, so only a job queued in the
    // minute before the switch - or a backlog left by a worker that was not
    // running - is still waiting, and it goes out under the new setting.
    await seedUser();
    setEnabledEmailTypes(["drop_announcement"]);
    await runProducerFor(await seedRatingPromptAnswer("yes"));

    setEnabledEmailTypes("all");
    await processEmailJobs.run({} as never);

    const job = await readJob(
      buildEmailJobId(buildRatingPromptEmailDedupeKey(uid))
    );
    assert.equal(job.status, "sent");
    assert.equal(sends.length, 1);
  });

test("a job still waiting when its type is switched off is never delivered",
  async () => {
    await seedUser();
    await runProducerFor(await seedRatingPromptAnswer("yes"));

    setEnabledEmailTypes(["drop_announcement"]);
    await processEmailJobs.run({} as never);

    const job = await readJob(
      buildEmailJobId(buildRatingPromptEmailDedupeKey(uid))
    );
    assert.equal(job.status, "skipped");
    assert.equal(job.sentAt, null);
    assert.equal(sends.length, 0);
  });

// =============================================================================
// One email a day (email/dailyEmailCap.ts)
// =============================================================================

const CAP_ZONE = "Asia/Tokyo";
const WEEKLY_RECAP_KEY = (climberUid: string) =>
  buildRecapDedupeKey("weekly", "2026-W39", climberUid);

/**
 * Seeds a subscribed climber whose app reported `CAP_ZONE`.
 * @param {string} climberUid - Climber uid
 * @return {Promise<void>}
 */
async function seedCappedClimber(climberUid: string): Promise<void> {
  await seedUser(climberUid, `${climberUid}@example.com`);
  await db.doc(`users/${climberUid}/lifecycle/state`).set({
    device: {timeZone: CAP_ZONE},
  });
}

/**
 * The climber's day document for today on `CAP_ZONE`'s clock.
 * @param {string} climberUid - Climber uid
 * @return {admin.firestore.DocumentReference} The day document
 */
function todayRef(climberUid: string): admin.firestore.DocumentReference {
  return dailyEmailDayRef(
    db,
    climberUid,
    dailyEmailDayKey(new Date(), CAP_ZONE)
  );
}

/**
 * Holds today for a climber's weekly recap, the way the recap send sweep
 * does before their morning.
 * @param {string} climberUid - Climber uid
 * @return {Promise<void>}
 */
async function reserveTodayForRecap(climberUid: string): Promise<void> {
  await reserveDailyEmailDay(db, {
    dayKey: dailyEmailDayKey(new Date(), CAP_ZONE),
    dedupeKey: WEEKLY_RECAP_KEY(climberUid),
    emailType: "weekly_recap_active",
    priority: dailyEmailRuleFor("weekly_recap_active")?.priority ?? 0,
    timeZone: CAP_ZONE,
    uid: climberUid,
  });
}

/**
 * Queues one job for a climber.
 * @param {string} climberUid - Climber uid
 * @param {EmailType} emailType - Email type
 * @param {string} dedupeKey - Dedupe key
 * @param {EmailJobPayload} payload - Payload
 * @return {Promise<string>} The job's id
 */
async function queueFor(
  climberUid: string,
  emailType: EmailType,
  dedupeKey: string,
  payload: EmailJobPayload
): Promise<string> {
  const outcome = await enqueueLifecycleEmailIfAllowed(db, {
    dedupeKey,
    emailType,
    payload,
    recipientEmail: `${climberUid}@example.com`,
    sourceRef: null,
    uid: climberUid,
  });
  assert.equal(outcome, "queued");
  return buildEmailJobId(dedupeKey);
}

const birthdayPayload: EmailJobPayload = {
  ctaUrl: "https://ascendstepper.com/go?src=email-birthday",
  firstName: "Sam",
};

const weeklyRecapPayload = (): EmailJobPayload =>
  buildActiveRecapEmailPayload("weekly", "Sep 21-27, 2026", {
    awardRank: null,
    calendar: [],
    climberCount: 5,
    climbs: 2,
    currentStreakWeeks: 1,
    firstAscents: [],
    floors: 20,
    landmarksFinished: [],
    percentileBand: null,
    previousClimbs: null,
    previousFloors: null,
    previousSteps: null,
    rank: 2,
    steps: 1000,
  });

test("a drop processed on a climber's recap morning waits for the next morning",
  async () => {
    const climber = "cap-drop";
    await seedCappedClimber(climber);
    await reserveTodayForRecap(climber);
    const jobId = await queueFor(
      climber,
      "drop_announcement",
      "drop:cap-test:cap-drop",
      {} as EmailJobPayload
    );

    const before = new Date();
    await processEmailJobs.run({} as never);

    const job = await readJob(jobId);
    assert.equal(job.status, "queued");
    assert.equal(job.dailyCapDeferrals, 1);
    assert.equal(
      job.readyAt.toDate().toISOString(),
      nextLocalDayAtHour(before, CAP_ZONE, 9).toISOString()
    );
    assert.equal(sends.length, 0);
    const day = await todayRef(climber).get();
    assert.equal(day.get("dedupeKey"), WEEKLY_RECAP_KEY(climber));
    assert.equal(day.get("state"), "reserved");
  });

test("the recap that reserved the morning is sent and marks the day sent",
  async () => {
    const climber = "cap-recap";
    await seedCappedClimber(climber);
    await reserveTodayForRecap(climber);
    const jobId = await queueFor(
      climber,
      "weekly_recap_active",
      WEEKLY_RECAP_KEY(climber),
      weeklyRecapPayload()
    );

    await processEmailJobs.run({} as never);

    assert.equal((await readJob(jobId)).status, "sent");
    assert.equal(sends.length, 1);
    assert.equal((await todayRef(climber).get()).get("state"), "sent");
  });

test("a birthday on a day another email already went out is skipped, not moved",
  async () => {
    const climber = "cap-birthday";
    await seedCappedClimber(climber);
    await reserveTodayForRecap(climber);
    await queueFor(
      climber,
      "weekly_recap_active",
      WEEKLY_RECAP_KEY(climber),
      weeklyRecapPayload()
    );
    await processEmailJobs.run({} as never);
    assert.equal(sends.length, 1);

    const birthdayJobId = await queueFor(
      climber,
      "birthday",
      "birthday-email:2026:cap-birthday",
      birthdayPayload
    );
    await processEmailJobs.run({} as never);

    assert.equal((await readJob(birthdayJobId)).status, "skipped");
    assert.equal(sends.length, 1, "one email that day");
  });

test("two emails processed in the same run still leave one for the day",
  async () => {
    const climber = "cap-same-run";
    await seedCappedClimber(climber);
    const firstJobId = await queueFor(
      climber,
      "birthday",
      "birthday-email:2026:cap-same-run",
      birthdayPayload
    );
    const secondJobId = await queueFor(
      climber,
      "weekly_recap_active",
      WEEKLY_RECAP_KEY(climber),
      weeklyRecapPayload()
    );

    await processEmailJobs.run({} as never);

    const statuses = [
      (await readJob(firstJobId)).status,
      (await readJob(secondJobId)).status,
    ].sort();
    assert.equal(sends.length, 1);
    assert.ok(statuses.includes("sent"));
    // Whichever went second gave way: the birthday for good, the recap to
    // the next morning.
    assert.ok(
      statuses.includes("skipped") || statuses.includes("queued"),
      statuses.join(",")
    );
  });

test("a rating reply is not held back by the day's other email", async () => {
  const climber = "cap-rating";
  await seedCappedClimber(climber);
  await queueFor(
    climber,
    "birthday",
    "birthday-email:2026:cap-rating",
    birthdayPayload
  );
  await processEmailJobs.run({} as never);
  assert.equal(sends.length, 1);

  const eventRef = await seedRatingPromptAnswer("yes", climber);
  await runProducerFor(eventRef, climber);
  await processEmailJobs.run({} as never);

  const job = await readJob(
    buildEmailJobId(buildRatingPromptEmailDedupeKey(climber))
  );
  assert.equal(job.status, "sent");
  assert.equal(sends.length, 2);
});

test("an email that could not be sent gives its day back", async () => {
  const climber = "cap-release";
  await seedCappedClimber(climber);
  // A drop job with no drop in it cannot render.
  const jobId = await queueFor(
    climber,
    "drop_announcement",
    "drop:broken:cap-release",
    {} as EmailJobPayload
  );

  await processEmailJobs.run({} as never);

  const job = await readJob(jobId);
  assert.equal(job.status, "failed");
  assert.equal(job.lastErrorCode, "invalid_payload");
  assert.equal((await todayRef(climber).get()).exists, false);
});

/**
 * Reduces a stored job to the fields this suite reasons about.
 * @param {string} jobId - Firestore document ID
 * @param {EmailJobDocument} job - Stored job document
 * @return {Record<string, unknown>} Compact job summary
 */
function summarize(
  jobId: string,
  job: EmailJobDocument
): Record<string, unknown> {
  return {
    id: jobId,
    attemptCount: job.attemptCount,
    lastErrorCode: job.lastErrorCode,
    lastErrorMessage: job.lastErrorMessage,
    provider: job.provider,
    providerMessageId: job.providerMessageId,
    status: job.status,
    type: job.type,
  };
}

/**
 * Reads a stored email job.
 * @param {string} jobId - Firestore document ID
 * @return {Promise<EmailJobDocument>} Stored job document
 */
async function readJob(jobId: string): Promise<EmailJobDocument> {
  const snapshot = await db.collection(EMAIL_JOBS).doc(jobId).get();
  assert.ok(snapshot.exists, `expected email job ${jobId}`);
  return snapshot.data() as EmailJobDocument;
}

/**
 * Seeds the signed-in climber the lifecycle event belongs to.
 *
 * The recorded consent is part of the seed, not a detail: lifecycle email now
 * requires an explicit yes at both the queue-time and send-time gates, so a
 * climber with no stored decision is one this suite would never mail.
 * @param {string} climberUid - Climber uid
 * @param {string} email - Profile address
 * @return {Promise<void>}
 */
async function seedUser(
  climberUid: string = uid,
  email: string = recipientEmail
): Promise<void> {
  const now = admin.firestore.Timestamp.now();

  await db.collection("users").doc(climberUid).set({email});
  await db
    .collection("users")
    .doc(climberUid)
    .collection("communication_preferences")
    .doc("current")
    .set({
      createdAt: now,
      lifecycleEmailsDecidedAt: now,
      lifecycleEmailsEnabled: true,
      lifecycleEmailsSource: "settings",
      schemaVersion: 1,
      updatedAt: now,
    });
}

/**
 * Records the in-app rating prompt answer the producer listens for.
 * @param {string} response - Prompt answer, "yes" or "no"
 * @param {string} climberUid - Climber uid
 * @return {Promise<DocumentReference>} Lifecycle event reference
 */
async function seedRatingPromptAnswer(
  response: string,
  climberUid: string = uid
): Promise<admin.firestore.DocumentReference> {
  const eventRef = db
    .collection("users")
    .doc(climberUid)
    .collection("lifecycle_events")
    .doc(RATING_PROMPT_EVENT_ID);

  await eventRef.set({
    payload: {response},
    recordedAt: admin.firestore.Timestamp.now(),
    type: "rating_prompt_answered",
  });

  return eventRef;
}

/**
 * Runs the lifecycle-event producer over a written event document.
 * @param {DocumentReference} eventRef - Lifecycle event reference
 * @param {string} climberUid - Climber uid
 * @return {Promise<void>}
 */
async function runProducerFor(
  eventRef: admin.firestore.DocumentReference,
  climberUid: string = uid
): Promise<void> {
  const after = await eventRef.get();
  await onLifecycleEventEmailAutomation.run({
    data: {after},
    params: {eventId: RATING_PROMPT_EVENT_ID, uid: climberUid},
  } as never);
}

/**
 * Sets which email types this environment delivers, as a new secret version
 * bound by a deploy would.
 * @param {"all" | string[]} enabledEmailTypes - The setting
 * @return {void}
 */
function setEnabledEmailTypes(enabledEmailTypes: "all" | string[]): void {
  process.env.TRANSACTIONAL_EMAIL_CONFIG = JSON.stringify({
    ...JSON.parse(String(process.env.TRANSACTIONAL_EMAIL_CONFIG)),
    enabledEmailTypes,
  });
}

/**
 * Restores the production-shaped config the suite starts from, so a test
 * that models another environment cannot leak into the next one.
 * @return {void}
 */
function resetEmailConfig(): void {
  process.env.TRANSACTIONAL_EMAIL_CONFIG = JSON.stringify({
    provider: "resend",
    apiKey: "re_emulator_only",
    enabledEmailTypes: "all",
    fromEmail: "hello@updates.ascendstepper.com",
    fromName: "Ascend",
    replyTo: "support@ascendstepper.com",
    unsubscribeSigningKey: "emulator-unsubscribe-signing-key-0123456789",
    websiteUrl: "https://ascendstepper.com",
  });
}

/**
 * Writes the job the deleted waitlist producer used to queue.
 *
 * Deliberately not built through createQueuedEmailJob: the point is a document
 * this build can no longer produce but can still read.
 * @return {Promise<void>}
 */
async function seedRetiredWaitlistJob(): Promise<void> {
  const now = admin.firestore.Timestamp.now();

  await db.collection(EMAIL_JOBS).doc(RETIRED_JOB_ID).set({
    attemptCount: 0,
    createdAt: now,
    dedupeKey: "waitlist-welcome:abc123",
    lastErrorCode: null,
    lastErrorMessage: null,
    payload: {source: "landing_page"},
    processingStartedAt: null,
    provider: null,
    providerMessageId: null,
    readyAt: now,
    recipientEmail: "early-signup@example.com",
    recipientHash: "abc123",
    recipientUid: null,
    scheduledFor: now,
    sentAt: null,
    sourceRef: "waitlist/abc123",
    status: "queued",
    type: "waitlist_welcome",
    updatedAt: now,
  });
}

/**
 * Clears every job between tests so batches never leak across them.
 * @return {Promise<void>}
 */
async function clearEmailJobs(): Promise<void> {
  const snapshot = await db.collection(EMAIL_JOBS).get();
  await Promise.all(snapshot.docs.map((document) => document.ref.delete()));
}
