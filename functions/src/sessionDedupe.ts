/**
 * When two stored climbs are two records of one session, and which counts.
 *
 * The server half of `AscendApp/Shared/Models/SessionDedupe.swift`, held to the
 * same answers by `SharedTestVectors/session-dedupe-vector.json`. It runs on
 * every derivation, so rows that were stored twice before the phone learned the
 * rule stop counting twice the next time a standing is derived.
 *
 * Climbs are sorted by start and each is compared only with the few still
 * running when it starts, so the cost grows with the number of climbs rather
 * than with its square. It needs no read beyond the workouts already loaded.
 */

/** How a climb's numbers were come by, in the order they are believed. */
type SessionKind = "live" | "imported" | "typed";

const KIND_RANK: Record<SessionKind, number> = {
  live: 0,
  imported: 1,
  typed: 2,
};

const KIND_BY_SOURCE: Record<string, SessionKind> = {
  headphone_motion: "live",
  apple_health: "imported",
  hevy: "imported",
  manual: "typed",
};

/** Two climbs sharing less than this are neighbours, not one session. */
export const MINIMUM_OVERLAP_MILLIS = 60 * 1000;

/** The share of the shorter climb two unmeasured records need in common. */
const MINIMUM_SHARE = 0.5;

export interface SessionRecord {
  workoutId: string;
  source: string;
  startedAtMillis: number;
  durationSeconds: number;
  steps: number;
}

interface Session {
  id: string;
  kind: SessionKind;
  start: number;
  end: number;
  duration: number;
  steps: number;
}

/**
 * Whether two climbs are records of one session. Two live climbs never are; an
 * import overlapping a live climb by a minute is that climb; a typed climb is a
 * live one only when the live climb covers half of it; two unmeasured records
 * need half of the shorter in common, and two typed ones the same steps and
 * length as well, because the typed start offers "now".
 * @param {Session} first One climb.
 * @param {Session} second The other.
 * @return {boolean} Whether they are one session.
 */
function isSameSession(first: Session, second: Session): boolean {
  if (first.kind === "live" && second.kind === "live") {
    return false;
  }
  const overlap = Math.min(first.end, second.end) -
    Math.max(first.start, second.start);
  if (overlap < MINIMUM_OVERLAP_MILLIS) {
    return false;
  }

  if (first.kind === "live" || second.kind === "live") {
    const other = first.kind === "live" ? second : first;
    return other.kind === "imported" ||
      overlap >= other.duration * MINIMUM_SHARE;
  }
  if (overlap < Math.min(first.duration, second.duration) * MINIMUM_SHARE) {
    return false;
  }
  if (first.kind === "typed" && second.kind === "typed") {
    return first.steps === second.steps &&
      Math.abs(first.duration - second.duration) < 1000;
  }
  return true;
}

/**
 * Whether `first` is the record to keep: measured before imported before typed,
 * then the one with steps, the longer, the fewer steps, the smaller id.
 * @param {Session} first The challenger.
 * @param {Session} second The other record.
 * @return {boolean} Whether `first` ranks higher.
 */
function outranks(first: Session, second: Session): boolean {
  if (first.kind !== second.kind) {
    return KIND_RANK[first.kind] < KIND_RANK[second.kind];
  }
  if ((first.steps > 0) !== (second.steps > 0)) {
    return first.steps > 0;
  }
  if (first.duration !== second.duration) {
    return first.duration > second.duration;
  }
  if (first.steps !== second.steps) {
    return first.steps < second.steps;
  }
  return first.id < second.id;
}

/**
 * The ids of the records that repeat a session another record already holds.
 * The same answer whatever order the records arrive in. A source that does not
 * compete is ignored.
 * @param {SessionRecord[]} records Every climb to compare.
 * @return {Set<string>} The workout ids to leave out.
 */
export function duplicateSessionIds(records: SessionRecord[]): Set<string> {
  const ordered: Session[] = [];
  for (const record of records) {
    const kind = KIND_BY_SOURCE[record.source];
    if (kind === undefined) {
      continue;
    }
    ordered.push({
      id: record.workoutId,
      kind,
      start: record.startedAtMillis,
      end: record.startedAtMillis + record.durationSeconds * 1000,
      duration: record.durationSeconds * 1000,
      steps: record.steps,
    });
  }
  ordered.sort((a, b) => a.start - b.start || (a.id < b.id ? -1 : 1));

  const losers = new Set<string>();
  const live = ordered.filter((session) => session.kind === "live");
  // Live climbs first, so a record one covers never gets to displace anything.
  // `covering` holds the live climbs still running where the walk has reached.
  let covering: Session[] = [];
  let nextLive = 0;
  let running: Session[] = [];

  for (const session of ordered) {
    if (session.kind === "live") {
      continue;
    }
    while (nextLive < live.length && live[nextLive].start <= session.start) {
      covering.push(live[nextLive]);
      nextLive += 1;
    }
    covering = covering.filter((climb) => climb.end > session.start);
    let covered = covering.some((climb) => isSameSession(climb, session));
    for (let later = nextLive;
      !covered && later < live.length && live[later].start < session.end;
      later += 1) {
      covered = isSameSession(live[later], session);
    }
    if (covered) {
      losers.add(session.id);
      continue;
    }

    running = running.filter(
      (kept) => kept.end - session.start >= MINIMUM_OVERLAP_MILLIS
    );
    const rivals = running.filter((kept) => isSameSession(kept, session));
    if (rivals.some((rival) => outranks(rival, session))) {
      losers.add(session.id);
      continue;
    }
    if (rivals.length > 0) {
      for (const rival of rivals) {
        losers.add(rival.id);
      }
      running = running.filter((kept) => !losers.has(kept.id));
    }
    running.push(session);
  }

  return losers;
}
