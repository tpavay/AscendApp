/**
 * Every recap email goes out at 9:00 on its climber's own clock. These are
 * the pure rules behind that: the wall-clock arithmetic, the recap's send
 * morning in zones around the world and across daylight-saving changes, the
 * time zone a profile's location implies, and the one-email-a-day rule.
 */

import test from "node:test";
import assert from "node:assert/strict";
import {
  firstLocalHourAtOrAfter,
  instantAtLocalTime,
  nextLocalDayAtHour,
} from "../src/email/localSendTime.js";
import {timeZoneForLocation} from "../src/email/locationTimeZone.js";
import {
  DAILY_EMAIL_RULES,
  dailyEmailDayKey,
  dailyEmailRuleFor,
  mayTakeDailyEmailDay,
} from "../src/email/dailyEmailCap.js";
import {isValidTimeZone} from "../src/email/birthday.js";
import {EMAIL_TYPES} from "../src/email/types.js";
import {
  isWithinRecapSendSpan,
  recapEmailSendAt,
  recapSendTiming,
  sharesSendDayWithMonthly,
} from "../src/recapEmails.js";
import {previousPeriod} from "../src/leaderboardPeriod.js";

const iso = (date: Date): string => date.toISOString();

// The week of Sep 21-27, 2026, closed at Monday Sep 28 00:00 UTC. Northern
// summer time is still on, and Sydney's has not started yet.
const week = previousPeriod("weekly", new Date("2026-09-28T13:00:00Z"));

test("a week's recap goes out at 9:00 on each climber's own Monday", () => {
  const expected: Array<[string, string]> = [
    ["America/Chicago", "2026-09-28T14:00:00.000Z"],
    ["America/New_York", "2026-09-28T13:00:00.000Z"],
    ["America/Los_Angeles", "2026-09-28T16:00:00.000Z"],
    ["Pacific/Honolulu", "2026-09-28T19:00:00.000Z"],
    ["Europe/London", "2026-09-28T08:00:00.000Z"],
    ["Europe/Berlin", "2026-09-28T07:00:00.000Z"],
    // Half-hour zone: 9:00 sharp, not the next whole UTC hour.
    ["Asia/Kolkata", "2026-09-28T03:30:00.000Z"],
    ["Asia/Kathmandu", "2026-09-28T03:15:00.000Z"],
    // 9:00 in Singapore is 01:00 UTC, the moment compose stops waiting.
    ["Asia/Singapore", "2026-09-28T01:00:00.000Z"],
    ["Etc/GMT+12", "2026-09-28T21:00:00.000Z"],
  ];
  for (const [zone, sendAt] of expected) {
    assert.equal(iso(recapEmailSendAt(week, zone)), sendAt, zone);
  }
});

test("where Monday 9:00 comes before the week has closed, it is Tuesday's",
  () => {
    // Monday 9:00 in Tokyo is Monday 00:00 UTC - the instant the week
    // closes, before its leaderboard is final - and in Sydney it is still
    // Sunday in UTC. Their recap is the next morning.
    const expected: Array<[string, string]> = [
      ["Asia/Tokyo", "2026-09-29T00:00:00.000Z"],
      ["Australia/Sydney", "2026-09-28T23:00:00.000Z"],
      ["Pacific/Auckland", "2026-09-28T20:00:00.000Z"],
      ["Pacific/Kiritimati", "2026-09-28T19:00:00.000Z"],
    ];
    for (const [zone, sendAt] of expected) {
      assert.equal(iso(recapEmailSendAt(week, zone)), sendAt, zone);
      assert.ok(recapEmailSendAt(week, zone) > week.endAt, zone);
    }
  });

test("the month's recap lands at 9:00 local on the day the clocks went back",
  () => {
    // October 2026 closes on Sunday Nov 1, the morning US clocks fall back at
    // 2:00. 9:00 that morning is on the new, standard-time clock.
    const october = previousPeriod("monthly", new Date("2026-11-01T13:00:00Z"));
    assert.equal(october.key, "2026-M10");
    assert.equal(
      iso(recapEmailSendAt(october, "America/New_York")),
      "2026-11-01T14:00:00.000Z"
    );
    assert.equal(
      iso(recapEmailSendAt(october, "America/Chicago")),
      "2026-11-01T15:00:00.000Z"
    );
    assert.equal(
      iso(recapEmailSendAt(october, "America/Los_Angeles")),
      "2026-11-01T17:00:00.000Z"
    );
  });

test("the week the clocks go forward moves the UTC hour, not the local one",
  () => {
    // US clocks sprang forward on Sunday Mar 14, 2027; Europe's on Mar 28.
    const before = previousPeriod("weekly", new Date("2027-03-08T13:00:00Z"));
    const after = previousPeriod("weekly", new Date("2027-03-15T13:00:00Z"));
    assert.equal(
      iso(recapEmailSendAt(before, "America/New_York")),
      "2027-03-08T14:00:00.000Z"
    );
    assert.equal(
      iso(recapEmailSendAt(after, "America/New_York")),
      "2027-03-15T13:00:00.000Z"
    );
    const londonAfter =
      previousPeriod("weekly", new Date("2027-03-29T13:00:00Z"));
    assert.equal(
      iso(recapEmailSendAt(londonAfter, "Europe/London")),
      "2027-03-29T08:00:00.000Z"
    );
  });

test("on a Monday that is the 1st both recaps share each climber's morning",
  () => {
    const sendNow = new Date("2027-02-01T13:00:00Z");
    const weekly = previousPeriod("weekly", sendNow);
    const monthly = previousPeriod("monthly", sendNow);
    assert.ok(sharesSendDayWithMonthly(weekly));
    for (const zone of ["America/Chicago", "Asia/Tokyo", "Europe/Paris"]) {
      assert.equal(
        iso(recapEmailSendAt(weekly, zone)),
        iso(recapEmailSendAt(monthly, zone)),
        zone
      );
    }
  });

test("a recap is early before 9:00, due until 21:00, then missed", () => {
  const sendAt = recapEmailSendAt(week, "America/Chicago");
  const at = (hoursAfter: number) =>
    new Date(sendAt.getTime() + hoursAfter * 3600000);
  assert.equal(recapSendTiming(sendAt, at(-0.25)), "early");
  assert.equal(recapSendTiming(sendAt, at(0)), "due");
  assert.equal(recapSendTiming(sendAt, at(11.75)), "due");
  assert.equal(recapSendTiming(sendAt, at(12)), "missed");
});

test("every zone's morning lies inside the send span, and nothing else does",
  () => {
    const zones = [
      "Etc/GMT+12",
      "Pacific/Honolulu",
      "America/Los_Angeles",
      "Asia/Singapore",
      "Asia/Tokyo",
      "Pacific/Kiritimati",
    ];
    for (const zone of zones) {
      const sendAt = recapEmailSendAt(week, zone);
      assert.ok(isWithinRecapSendSpan(week, sendAt), zone);
      const lastDueMinute = new Date(sendAt.getTime() + 12 * 3600000 - 60000);
      assert.ok(isWithinRecapSendSpan(week, lastDueMinute), zone);
    }
    assert.equal(
      isWithinRecapSendSpan(week, new Date("2026-09-28T00:45:00Z")),
      false
    );
    assert.equal(
      isWithinRecapSendSpan(week, new Date("2026-09-29T14:00:00Z")),
      false
    );
    assert.equal(
      isWithinRecapSendSpan(week, new Date("2026-10-04T13:00:00Z")),
      false
    );
  });

test("wall-clock helpers agree with the zone database", () => {
  assert.equal(
    iso(instantAtLocalTime({day: 1, month: 7, year: 2026}, 9, "Asia/Tokyo")),
    "2026-07-01T00:00:00.000Z"
  );
  // Same morning, before and after: today's 9:00, else tomorrow's.
  assert.equal(
    iso(firstLocalHourAtOrAfter(
      new Date("2026-09-28T13:59:00Z"),
      "America/Chicago",
      9
    )),
    "2026-09-28T14:00:00.000Z"
  );
  assert.equal(
    iso(firstLocalHourAtOrAfter(
      new Date("2026-09-28T14:01:00Z"),
      "America/Chicago",
      9
    )),
    "2026-09-29T14:00:00.000Z"
  );
  // Saturday noon in New York to Sunday 9:00, across the spring-forward.
  assert.equal(
    iso(nextLocalDayAtHour(
      new Date("2027-03-13T17:00:00Z"),
      "America/New_York",
      9
    )),
    "2027-03-14T13:00:00.000Z"
  );
  assert.equal(
    dailyEmailDayKey(new Date("2026-09-28T23:30:00Z"), "Australia/Sydney"),
    "2026-09-29"
  );
  assert.equal(
    dailyEmailDayKey(new Date("2026-09-28T03:30:00Z"), "America/Chicago"),
    "2026-09-27"
  );
});

test("a profile's state or province picks the zone in a multi-zone country",
  () => {
    assert.equal(
      timeZoneForLocation({country: "US", region: "CA"}),
      "America/Los_Angeles"
    );
    assert.equal(
      timeZoneForLocation({country: "US", region: "California"}),
      "America/Los_Angeles"
    );
    assert.equal(
      timeZoneForLocation({country: "US", region: "NY"}),
      "America/New_York"
    );
    assert.equal(
      timeZoneForLocation({country: "US", region: "AZ"}),
      "America/Phoenix"
    );
    assert.equal(
      timeZoneForLocation({country: "CA", region: "BC"}),
      "America/Vancouver"
    );
    assert.equal(
      timeZoneForLocation({country: "AU", region: "Western Australia"}),
      "Australia/Perth"
    );
    assert.equal(
      timeZoneForLocation({country: "us", region: " tx "}),
      "America/Chicago"
    );
  });

test("a city that names a zone of its country picks that zone", () => {
  assert.equal(
    timeZoneForLocation({city: "Denver", country: "US"}),
    "America/Denver"
  );
  assert.equal(
    timeZoneForLocation({city: "Manaus", country: "BR"}),
    "America/Manaus"
  );
  assert.equal(
    timeZoneForLocation({city: "Ciudad Juárez", country: "MX"}),
    "America/Ciudad_Juarez"
  );
  // The region outranks the city when both are there.
  assert.equal(
    timeZoneForLocation({city: "Denver", country: "US", region: "WA"}),
    "America/Los_Angeles"
  );
});

test("otherwise the country's main zone, and nothing for no country", () => {
  assert.equal(timeZoneForLocation({country: "GB"}), "Europe/London");
  assert.equal(timeZoneForLocation({country: "JP"}), "Asia/Tokyo");
  assert.equal(timeZoneForLocation({country: "IN"}), "Asia/Kolkata");
  assert.equal(
    timeZoneForLocation({city: "Springfield", country: "US"}),
    "America/Chicago"
  );
  assert.equal(
    timeZoneForLocation({city: "Montréal", country: "CA"}),
    "America/Toronto"
  );
  assert.equal(
    timeZoneForLocation({country: "BR", region: "SP"}),
    "America/Sao_Paulo"
  );
  assert.equal(timeZoneForLocation({country: "ZZ"}), null);
  assert.equal(timeZoneForLocation({city: "Paris"}), null);
  assert.equal(timeZoneForLocation({country: 42}), null);
});

test("every country's main zone is one this runtime can format in", () => {
  const countries = [
    "AR", "AU", "BR", "CA", "CL", "CN", "DE", "ES", "FR", "GB", "ID", "IN",
    "IT", "JP", "KR", "MX", "NL", "NZ", "PT", "RU", "SE", "UA", "US", "ZA",
  ];
  for (const country of countries) {
    const zone = timeZoneForLocation({country});
    assert.ok(zone && isValidTimeZone(zone), country);
  }
});

test("one email a day: recaps outrank achievements, birthdays and drops",
  () => {
    const priority = (type: Parameters<typeof dailyEmailRuleFor>[0]) =>
      dailyEmailRuleFor(type)?.priority ?? -1;
    assert.ok(priority("monthly_recap_active") > priority("weekly_recap_active"));
    assert.ok(priority("weekly_recap_inactive") > priority("first_ascent_claimed"));
    assert.ok(priority("first_ascent_claimed") > priority("birthday"));
    assert.ok(priority("drip_paywall_abandoned") > priority("birthday"));
    assert.ok(priority("birthday") > priority("drop_announcement"));
    assert.equal(dailyEmailRuleFor("birthday")?.collision, "skip");
    assert.equal(dailyEmailRuleFor("drop_announcement")?.collision, "defer");
    assert.equal(dailyEmailRuleFor("weekly_recap_active")?.collision, "defer");
  });

test("rating replies and the trial charge warning are outside the daily cap",
  () => {
    const uncapped = [
      "rating_positive_followup",
      "rating_negative_feedback",
      "drip_trial_reminder",
    ] as const;
    for (const type of uncapped) {
      assert.equal(dailyEmailRuleFor(type), null, type);
    }
    // Every other type is covered, so a new type fails here until someone
    // decides where it stands.
    const capped = EMAIL_TYPES.filter((type) => DAILY_EMAIL_RULES[type]);
    assert.equal(capped.length, EMAIL_TYPES.length - uncapped.length);
    assert.equal(dailyEmailRuleFor("drip_free_week_unused")?.collision, "defer");
  });

test("a day goes to the first email, or to a higher one over a reservation",
  () => {
    const recap = {dedupeKey: "weekly-recap:2026-W39:u", priority: 40};
    const drop = {dedupeKey: "drop:halloween:u", priority: 10};
    assert.ok(mayTakeDailyEmailDay(null, drop));
    assert.ok(mayTakeDailyEmailDay({...recap, state: "claimed"}, recap));
    // The recap reserved the morning: the drop waits for tomorrow.
    assert.equal(
      mayTakeDailyEmailDay({...recap, state: "reserved"}, drop),
      false
    );
    // A drop only reserved can be displaced by the recap...
    assert.ok(mayTakeDailyEmailDay({...drop, state: "reserved"}, recap));
    // ...but one already being sent, or sent, keeps the day.
    assert.equal(
      mayTakeDailyEmailDay({...drop, state: "claimed"}, recap),
      false
    );
    assert.equal(mayTakeDailyEmailDay({...drop, state: "sent"}, recap), false);
    assert.equal(
      mayTakeDailyEmailDay({...recap, state: "reserved"}, {
        dedupeKey: "monthly-recap:2026-M09:u",
        priority: 50,
      }),
      true
    );
  });
