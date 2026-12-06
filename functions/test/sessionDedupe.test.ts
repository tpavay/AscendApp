import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {join} from "node:path";
import test from "node:test";

import {duplicateSessionIds, SessionRecord} from "../src/sessionDedupe.js";

interface VectorSession {
  id: string;
  source: string;
  startSeconds: number;
  durationSeconds: number;
  steps: number;
}

const vector = JSON.parse(readFileSync(
  join(__dirname, "../../../SharedTestVectors/session-dedupe-vector.json"),
  "utf8"
)) as {
  cases: {name: string; sessions: VectorSession[]; duplicates: string[]}[];
  bulk: {
    sessions: number;
    spacingSeconds: number;
    durationSeconds: number;
    steps: number;
    twinOffsetSeconds: number;
  };
};

const BASE_MILLIS = Date.UTC(2026, 8, 1);

function record(session: VectorSession): SessionRecord {
  return {
    workoutId: session.id,
    source: session.source,
    startedAtMillis: BASE_MILLIS + session.startSeconds * 1000,
    durationSeconds: session.durationSeconds,
    steps: session.steps,
  };
}

for (const entry of vector.cases) {
  test(`session dedupe: ${entry.name}`, () => {
    const records = entry.sessions.map(record);
    const expected = [...entry.duplicates].sort();

    assert.deepEqual([...duplicateSessionIds(records)].sort(), expected);
    assert.deepEqual(
      [...duplicateSessionIds([...records].reverse())].sort(),
      expected,
      "the order the records arrive in changes nothing"
    );
  });
}

test("session dedupe: a bulk history of twins keeps one of each", () => {
  const bulk = vector.bulk;
  const records: SessionRecord[] = [];
  for (let index = 0; index < bulk.sessions; index += 1) {
    for (const [suffix, offset] of [["a", 0], ["b", bulk.twinOffsetSeconds]] as
      const) {
      records.push(record({
        id: `${String(index).padStart(5, "0")}-${suffix}`,
        source: "apple_health",
        startSeconds: index * bulk.spacingSeconds + offset,
        durationSeconds: bulk.durationSeconds,
        steps: bulk.steps,
      }));
    }
  }

  const duplicates = duplicateSessionIds(records);

  assert.equal(duplicates.size, bulk.sessions);
});
