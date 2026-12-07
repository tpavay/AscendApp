/**
 * One email a day: a climber gets at most one recap, drop, birthday or
 * achievement email on any calendar day of their own clock, and the recap
 * wins that day.
 *
 * Every type that counts has a rule (`DAILY_EMAIL_RULES`): a priority, and
 * what it does when the day is already taken - `defer` to 9:00 the next
 * morning, or `skip` for an email that only makes sense on its own day (a
 * birthday greeting). Three are left out on purpose: the two rating
 * follow-ups answer something the climber did a minute ago, and the trial
 * reminder is a charge warning that a day's delay would land after the
 * charge.
 *
 * The record is `users/{uid}/email_days/{YYYY-MM-DD}`, one document per
 * climber per local day, written only here:
 *   - `reserved`: a recap that will go out that morning holds the day in
 *     advance (`reserveDailyEmailDay`, called by the recap send sweep as
 *     soon as the period closes), so a drop or birthday processed earlier
 *     that day yields to it instead of beating it to the inbox;
 *   - `claimed`: the email processor took the day for a job it is sending
 *     (`claimDailyEmailDay`), inside one transaction, so two jobs processed
 *     at once can never both have it;
 *   - `sent`: delivered.
 * A higher-priority email may take a day from a lower-priority reservation,
 * never from a claim or a send. A job that could not be sent gives back the
 * day it claimed (`releaseDailyEmailDay`).
 */

import * as admin from "firebase-admin";
import {localDateIn, localDateKey} from "./localSendTime";
import type {EmailType} from "./types";

/** The local hour a deferred email is tried again, the next morning. */
export const DAILY_EMAIL_SEND_HOUR = 9;
/**
 * How many mornings an email may be moved before it is given up. A week of
 * recap mornings in a row cannot happen, so reaching it means the day is
 * held by something that never lets go, and the email is stale by then.
 */
export const MAX_DAILY_CAP_DEFERRALS = 7;

export type DailyEmailCollision = "defer" | "skip";

export interface DailyEmailRule {
  collision: DailyEmailCollision;
  priority: number;
}

const MONTHLY_RECAP: DailyEmailRule = {collision: "defer", priority: 50};
const WEEKLY_RECAP: DailyEmailRule = {collision: "defer", priority: 40};
const ACHIEVEMENT: DailyEmailRule = {collision: "defer", priority: 30};
const FIRST_WEEK_NOTE: DailyEmailRule = {collision: "defer", priority: 25};
const BIRTHDAY: DailyEmailRule = {collision: "skip", priority: 20};
const ANNOUNCEMENT: DailyEmailRule = {collision: "defer", priority: 10};

/** The types one-email-a-day covers, and how each gives way. */
export const DAILY_EMAIL_RULES: Readonly<
  Partial<Record<EmailType, DailyEmailRule>>
> = {
  birthday: BIRTHDAY,
  drip_free_week_unused: FIRST_WEEK_NOTE,
  drip_paywall_abandoned: FIRST_WEEK_NOTE,
  drop_announcement: ANNOUNCEMENT,
  first_ascent_claimed: ACHIEVEMENT,
  first_climb_completed: ACHIEVEMENT,
  leaderboard_first_place: ACHIEVEMENT,
  monthly_recap_active: MONTHLY_RECAP,
  monthly_recap_inactive: MONTHLY_RECAP,
  onboarding_abandoned_after_paywall: FIRST_WEEK_NOTE,
  onboarding_abandoned_before_paywall: FIRST_WEEK_NOTE,
  weekly_recap_active: WEEKLY_RECAP,
  weekly_recap_inactive: WEEKLY_RECAP,
};

/**
 * The one-email-a-day rule for a type, or null for a type it leaves alone.
 * @param {EmailType} type - Email type
 * @return {DailyEmailRule | null} The type's rule
 */
export function dailyEmailRuleFor(type: EmailType): DailyEmailRule | null {
  return DAILY_EMAIL_RULES[type] ?? null;
}

export type DailyEmailDayState = "reserved" | "claimed" | "sent";

/** Who holds a climber's day. */
export interface DailyEmailDayHolder {
  dedupeKey: string;
  priority: number;
  state: DailyEmailDayState;
}

/** The email asking for a day. */
export interface DailyEmailClaimant {
  dedupeKey: string;
  emailType: EmailType;
  priority: number;
}

/**
 * The key of the local day an instant falls on, on a climber's clock.
 * @param {Date} instant - The instant
 * @param {string} timeZone - The climber's IANA zone
 * @return {string} "YYYY-MM-DD"
 */
export function dailyEmailDayKey(instant: Date, timeZone: string): string {
  return localDateKey(localDateIn(instant, timeZone));
}

/**
 * Whether an email may be sent on a day someone may already hold: the day
 * is free, it is the email's own, or a lower-priority email only reserved
 * it. Anything sent or being sent keeps it.
 * @param {DailyEmailDayHolder | null} holder - The day's current holder
 * @param {DailyEmailClaimant} claimant - The email asking
 * @return {boolean} True when the claimant gets the day
 */
export function mayTakeDailyEmailDay(
  holder: DailyEmailDayHolder | null,
  claimant: Pick<DailyEmailClaimant, "dedupeKey" | "priority">
): boolean {
  if (!holder || holder.dedupeKey === claimant.dedupeKey) {
    return true;
  }
  return holder.state === "reserved" && holder.priority < claimant.priority;
}

/**
 * Reads a stored day document, or null when it is not one this file wrote.
 * @param {admin.firestore.DocumentSnapshot} snapshot - The day document
 * @return {DailyEmailDayHolder | null} Its holder
 */
function parseHolder(
  snapshot: admin.firestore.DocumentSnapshot
): DailyEmailDayHolder | null {
  if (!snapshot.exists) {
    return null;
  }
  const dedupeKey = snapshot.get("dedupeKey");
  const priority = snapshot.get("priority");
  const state = snapshot.get("state");
  if (
    typeof dedupeKey !== "string" ||
    typeof priority !== "number" ||
    (state !== "reserved" && state !== "claimed" && state !== "sent")
  ) {
    return null;
  }
  return {dedupeKey, priority, state};
}

/**
 * A climber's day document.
 * @param {admin.firestore.Firestore} firestore - Admin Firestore instance
 * @param {string} uid - Firebase Auth user ID
 * @param {string} dayKey - "YYYY-MM-DD" on the climber's clock
 * @return {admin.firestore.DocumentReference} The document
 */
export function dailyEmailDayRef(
  firestore: admin.firestore.Firestore,
  uid: string,
  dayKey: string
): admin.firestore.DocumentReference {
  return firestore
    .collection("users")
    .doc(uid)
    .collection("email_days")
    .doc(dayKey);
}

/**
 * Takes a day for an email in a state, if `mayTakeDailyEmailDay` allows it.
 * @param {admin.firestore.Firestore} firestore - Admin Firestore instance
 * @param {object} input - Who, which day, and the email
 * @param {DailyEmailDayState} state - What holding it means
 * @return {Promise<boolean>} True when the email holds the day afterwards
 */
async function takeDailyEmailDay(
  firestore: admin.firestore.Firestore,
  input: DailyEmailClaimant & {dayKey: string; timeZone: string; uid: string},
  state: "reserved" | "claimed"
): Promise<boolean> {
  const reference = dailyEmailDayRef(firestore, input.uid, input.dayKey);
  return firestore.runTransaction(async (transaction) => {
    const holder = parseHolder(await transaction.get(reference));
    if (!mayTakeDailyEmailDay(holder, input)) {
      return false;
    }
    // A reservation never downgrades a claim or a send the email already has.
    if (holder?.dedupeKey === input.dedupeKey && state === "reserved") {
      return true;
    }
    transaction.set(reference, {
      dayKey: input.dayKey,
      dedupeKey: input.dedupeKey,
      emailType: input.emailType,
      priority: input.priority,
      state,
      timeZone: input.timeZone,
      updatedAt: admin.firestore.FieldValue.serverTimestamp(),
    });
    return true;
  });
}

/**
 * Holds a climber's day in advance for an email that will go out on it.
 * @param {admin.firestore.Firestore} firestore - Admin Firestore instance
 * @param {object} input - Who, which day, and the email
 * @return {Promise<boolean>} True when the email holds the day
 */
export async function reserveDailyEmailDay(
  firestore: admin.firestore.Firestore,
  input: DailyEmailClaimant & {dayKey: string; timeZone: string; uid: string}
): Promise<boolean> {
  return takeDailyEmailDay(firestore, input, "reserved");
}

/**
 * Takes a climber's day for an email about to be sent.
 * @param {admin.firestore.Firestore} firestore - Admin Firestore instance
 * @param {object} input - Who, which day, and the email
 * @return {Promise<boolean>} True when the email may be sent today
 */
export async function claimDailyEmailDay(
  firestore: admin.firestore.Firestore,
  input: DailyEmailClaimant & {dayKey: string; timeZone: string; uid: string}
): Promise<boolean> {
  return takeDailyEmailDay(firestore, input, "claimed");
}

/**
 * Records that the email holding a day was delivered.
 * @param {admin.firestore.Firestore} firestore - Admin Firestore instance
 * @param {object} input - Who, which day, and the email's dedupe key
 * @return {Promise<void>} Resolves once recorded
 */
export async function markDailyEmailDaySent(
  firestore: admin.firestore.Firestore,
  input: {dayKey: string; dedupeKey: string; uid: string}
): Promise<void> {
  await settleDailyEmailDay(firestore, input, "sent");
}

/**
 * Gives back a day an email claimed and then could not send, so a later
 * email can still have it. A sent day is never given back.
 * @param {admin.firestore.Firestore} firestore - Admin Firestore instance
 * @param {object} input - Who, which day, and the email's dedupe key
 * @return {Promise<void>} Resolves once released
 */
export async function releaseDailyEmailDay(
  firestore: admin.firestore.Firestore,
  input: {dayKey: string; dedupeKey: string; uid: string}
): Promise<void> {
  await settleDailyEmailDay(firestore, input, "released");
}

/**
 * Moves a day the email holds to `sent`, or deletes it.
 * @param {admin.firestore.Firestore} firestore - Admin Firestore instance
 * @param {object} input - Who, which day, and the email's dedupe key
 * @param {"sent" | "released"} outcome - What happened to the email
 * @return {Promise<void>} Resolves once settled
 */
async function settleDailyEmailDay(
  firestore: admin.firestore.Firestore,
  input: {dayKey: string; dedupeKey: string; uid: string},
  outcome: "sent" | "released"
): Promise<void> {
  const reference = dailyEmailDayRef(firestore, input.uid, input.dayKey);
  await firestore.runTransaction(async (transaction) => {
    const holder = parseHolder(await transaction.get(reference));
    if (holder?.dedupeKey !== input.dedupeKey || holder.state === "sent") {
      return;
    }
    if (outcome === "sent") {
      transaction.update(reference, {
        state: "sent",
        updatedAt: admin.firestore.FieldValue.serverTimestamp(),
      });
    } else {
      transaction.delete(reference);
    }
  });
}
