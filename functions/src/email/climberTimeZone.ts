import * as admin from "firebase-admin";
import {DEFAULT_BIRTHDAY_TIME_ZONE, isValidTimeZone} from "./birthday";
import {timeZoneForLocation} from "./locationTimeZone";

/** Devices read per climber to find the newest one that reported a zone. */
const DEVICES_READ_PER_CLIMBER = 5;

/**
 * Where a climber's zone came from, best first:
 *   - `app`: the zone the app reported on its last launch
 *     (`time_zone_observed`, mirrored to `lifecycle/state.device.timeZone`),
 *     which every signed-in climber's app sends whatever they answered about
 *     notifications;
 *   - `device`: the newest push device that reported one, which is what an
 *     app from before that event leaves behind, and only for a climber who
 *     allowed notifications;
 *   - `location`: derived from the profile's city, region and country;
 *   - `default`: `America/Chicago`, the middle of the US population.
 */
export type ClimberTimeZoneSource = "app" | "device" | "location" | "default";

export interface ResolvedClimberTimeZone {
  source: ClimberTimeZoneSource;
  timeZone: string;
}

/**
 * Finds the zone a climber's own clock is in - which is how the recap and
 * birthday emails pick their morning and the trial reminder names its
 * charge date.
 * @param {admin.firestore.Firestore} firestore - Admin Firestore instance
 * @param {string} uid - Firebase Auth user ID
 * @return {Promise<ResolvedClimberTimeZone>} A valid IANA zone and where it
 *   came from
 */
export async function resolveClimberTimeZoneWithSource(
  firestore: admin.firestore.Firestore,
  uid: string
): Promise<ResolvedClimberTimeZone> {
  const userRef = firestore.collection("users").doc(uid);

  const lifecycle = await userRef.collection("lifecycle").doc("state").get();
  const reported = lifecycle.get("device.timeZone");
  if (typeof reported === "string" && isValidTimeZone(reported)) {
    return {source: "app", timeZone: reported};
  }

  const devices = await userRef
    .collection("notification_devices")
    .orderBy("lastSeenAt", "desc")
    .limit(DEVICES_READ_PER_CLIMBER)
    .get();
  for (const device of devices.docs) {
    const zone = device.get("timeZone");
    if (typeof zone === "string" && isValidTimeZone(zone)) {
      return {source: "device", timeZone: zone};
    }
  }

  const profile = await userRef.get();
  const derived = timeZoneForLocation({
    city: profile.get("location_city"),
    country: profile.get("location_country"),
    region: profile.get("location_region"),
  });
  if (derived) {
    return {source: "location", timeZone: derived};
  }

  return {source: "default", timeZone: DEFAULT_BIRTHDAY_TIME_ZONE};
}

/**
 * The climber's zone alone (`resolveClimberTimeZoneWithSource`).
 * @param {admin.firestore.Firestore} firestore - Admin Firestore instance
 * @param {string} uid - Firebase Auth user ID
 * @return {Promise<string>} A valid IANA zone
 */
export async function resolveClimberTimeZone(
  firestore: admin.firestore.Firestore,
  uid: string
): Promise<string> {
  return (await resolveClimberTimeZoneWithSource(firestore, uid)).timeZone;
}
