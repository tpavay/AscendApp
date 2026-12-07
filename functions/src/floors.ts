/**
 * How a floor count is written in anything the server sends a climber.
 *
 * Floors are decimal: a climber can stop partway up a floor, so a week can
 * hold 77.5 of them. The rule matches the app's (`FloorsClimbed.formatted`):
 * a whole count reads whole, `77`, and anything else reads to one decimal,
 * `77.5`, rounded to tenths first so 76.97 reads `77`.
 */

/** The most decimal places a floor count is written with. */
export const FLOORS_FRACTION_DIGITS = 1;

/**
 * A floor count as a climber reads it: `1,204`, `77.5`, never negative.
 * @param {number} value Raw floors.
 * @return {string} The count, grouped, with at most one decimal.
 */
export function formatFloors(value: number): string {
  const safe = Number.isFinite(value) ? Math.max(0, value) : 0;
  return safe.toLocaleString("en-US", {
    maximumFractionDigits: FLOORS_FRACTION_DIGITS,
  });
}

/**
 * `floor` for a count that reads exactly one, `floors` for everything else -
 * 0.5 and 1.5 included.
 * @param {number} value Raw floors.
 * @return {string} The noun that agrees with `formatFloors(value)`.
 */
export function floorsNoun(value: number): string {
  return formatFloors(value) === "1" ? "floor" : "floors";
}
