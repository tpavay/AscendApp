/**
 * Wall-clock arithmetic for emails that land at a fixed hour on each
 * climber's own clock. Pure: `Intl` is the only time zone database, so the
 * daylight-saving rules are the runtime's, and nothing here touches
 * Firestore.
 */

import {isValidTimeZone} from "./birthday";

const MINUTE_MS = 60 * 1000;
const DAY_MS = 24 * 60 * MINUTE_MS;

/** A calendar date with no zone. */
export interface LocalDate {
  day: number;
  month: number;
  year: number;
}

/**
 * Reads an instant's wall clock in a zone, to the minute.
 * @param {Date} instant - The instant
 * @param {string} timeZone - A valid IANA zone
 * @return {object} Year, month (1-12), day, hour (0-23) and minute
 */
function wallClockIn(
  instant: Date,
  timeZone: string
): LocalDate & {hour: number; minute: number} {
  const parts = new Intl.DateTimeFormat("en-US", {
    day: "numeric",
    hour: "numeric",
    hourCycle: "h23",
    minute: "numeric",
    month: "numeric",
    timeZone,
    year: "numeric",
  }).formatToParts(instant);
  const read = (type: string): number =>
    Number(parts.find((part) => part.type === type)?.value);
  return {
    day: read("day"),
    hour: read("hour"),
    minute: read("minute"),
    month: read("month"),
    year: read("year"),
  };
}

/**
 * How far a zone's wall clock is ahead of UTC at an instant, in ms.
 * @param {Date} instant - The instant
 * @param {string} timeZone - A valid IANA zone
 * @return {number} The zone's offset at that instant
 */
function offsetMsAt(instant: Date, timeZone: string): number {
  const wall = wallClockIn(instant, timeZone);
  const wallAsUtc = Date.UTC(
    wall.year,
    wall.month - 1,
    wall.day,
    wall.hour,
    wall.minute
  );
  const truncated = Math.floor(instant.getTime() / MINUTE_MS) * MINUTE_MS;
  return wallAsUtc - truncated;
}

/**
 * The instant a zone's clock reads a given date and time. Correct across a
 * daylight-saving change: the offset is the one in force at the answer, not
 * at midnight. A time a spring-forward skips resolves to the instant an hour
 * later on the new clock, which no morning send hour ever lands on.
 * @param {LocalDate} date - The local date
 * @param {number} hour - Local hour, 0-23
 * @param {string} timeZone - A valid IANA zone
 * @return {Date} The instant
 */
export function instantAtLocalTime(
  date: LocalDate,
  hour: number,
  timeZone: string
): Date {
  const wallAsUtc = Date.UTC(date.year, date.month - 1, date.day, hour);
  const firstGuess = wallAsUtc - offsetMsAt(new Date(wallAsUtc), timeZone);
  return new Date(wallAsUtc - offsetMsAt(new Date(firstGuess), timeZone));
}

/**
 * The calendar date an instant falls on in a zone.
 * @param {Date} instant - The instant
 * @param {string} timeZone - A valid IANA zone
 * @return {LocalDate} The local date
 */
export function localDateIn(instant: Date, timeZone: string): LocalDate {
  const {day, month, year} = wallClockIn(instant, timeZone);
  return {day, month, year};
}

/**
 * The calendar date a number of days after another, with no zone involved.
 * @param {LocalDate} date - The starting date
 * @param {number} days - Days to add
 * @return {LocalDate} The later date
 */
function addDays(date: LocalDate, days: number): LocalDate {
  const shifted = new Date(
    Date.UTC(date.year, date.month - 1, date.day) + days * DAY_MS
  );
  return {
    day: shifted.getUTCDate(),
    month: shifted.getUTCMonth() + 1,
    year: shifted.getUTCFullYear(),
  };
}

/**
 * Formats a local date as a "YYYY-MM-DD" key.
 * @param {LocalDate} date - The local date
 * @return {string} Day key
 */
export function localDateKey(date: LocalDate): string {
  const pad = (value: number): string => String(value).padStart(2, "0");
  return `${date.year}-${pad(date.month)}-${pad(date.day)}`;
}

/**
 * The first instant at or after `earliest` that a zone's clock reads
 * `hour`:00 - that day's if it has not passed yet, else the next day's.
 * @param {Date} earliest - Nothing before this
 * @param {string} timeZone - IANA zone; an invalid one reads as UTC
 * @param {number} hour - Local hour, 0-23
 * @return {Date} The send instant
 */
export function firstLocalHourAtOrAfter(
  earliest: Date,
  timeZone: string,
  hour: number
): Date {
  const zone = isValidTimeZone(timeZone) ? timeZone : "Etc/UTC";
  const today = localDateIn(earliest, zone);
  const sameDay = instantAtLocalTime(today, hour, zone);
  return sameDay >= earliest ?
    sameDay :
    instantAtLocalTime(addDays(today, 1), hour, zone);
}

/**
 * `hour`:00 on the local day after the one an instant falls on.
 * @param {Date} instant - The instant
 * @param {string} timeZone - IANA zone; an invalid one reads as UTC
 * @param {number} hour - Local hour, 0-23
 * @return {Date} Tomorrow's `hour`:00 on that clock
 */
export function nextLocalDayAtHour(
  instant: Date,
  timeZone: string,
  hour: number
): Date {
  const zone = isValidTimeZone(timeZone) ? timeZone : "Etc/UTC";
  return instantAtLocalTime(
    addDays(localDateIn(instant, zone), 1),
    hour,
    zone
  );
}
