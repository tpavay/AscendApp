/**
 * The decision layer for each environment's enabled email types.
 *
 * `TRANSACTIONAL_EMAIL_CONFIG.enabledEmailTypes` decides which queued email a
 * project delivers, and it lives in Secret Manager where no review can read
 * it. `functions/enabled-email-types.json` is the repository's record of it,
 * for dev as well as the guarded projects: dev and staging deliver real email
 * too. A secret that delivers anything other than the record is refused, so
 * switching an email on or off is a line somebody reviewed.
 *
 * Nothing here quotes a payload. The only secret-derived text in a message is
 * an email type name this commit already declares.
 */

export const EMAIL_SECRET = "TRANSACTIONAL_EMAIL_CONFIG";
export const EMAIL_TYPES_RECORD_PATH = "functions/enabled-email-types.json";
export const EMAIL_TYPES_SOURCE_PATH = "functions/src/email/types.ts";
export const EMAIL_PROJECTS = Object.freeze([
  "ascend-f2e4f",
  "ascend-staging-fa7d5",
  "ascend-prod-9c8f2",
]);

const ALL = "all";

/**
 * Extracts the email types the Functions source declares.
 * @param {string} source Contents of `functions/src/email/types.ts`.
 * @return {Array<string>} Declared types.
 */
export function parseEmailTypes(source) {
  const list = /export const EMAIL_TYPES = \[([^\]]*)\] as const/.exec(source)?.[1];
  const types = [...(list ?? "").matchAll(/"([a-z0-9_]+)"/g)].map((match) => match[1]);
  if (types.length === 0) {
    throw new Error(`${EMAIL_TYPES_SOURCE_PATH} no longer declares EMAIL_TYPES in a readable form.`);
  }
  return types;
}

/**
 * Reads the committed record, refusing anything it cannot hold a secret to.
 * @param {string} text The record file.
 * @param {Array<string>} knownTypes Types the source declares.
 * @return {Object<string, ("all"|Array<string>)>} Record by project.
 */
export function parseEmailTypesRecord(text, knownTypes) {
  let record;
  try {
    record = JSON.parse(text);
  } catch {
    throw new Error(`${EMAIL_TYPES_RECORD_PATH} is not valid JSON.`);
  }
  const projects = Object.keys(record ?? {}).sort();
  if (projects.join() !== [...EMAIL_PROJECTS].sort().join()) {
    throw new Error(`${EMAIL_TYPES_RECORD_PATH} must record exactly ${EMAIL_PROJECTS.join(", ")}.`);
  }
  for (const [projectId, enabled] of Object.entries(record)) {
    if (enabled === ALL) continue;
    if (!Array.isArray(enabled) || enabled.some((type) => !knownTypes.includes(type))) {
      throw new Error(
        `${EMAIL_TYPES_RECORD_PATH}: ${projectId} must be "${ALL}" or a list of the types in ` +
          `${EMAIL_TYPES_SOURCE_PATH}.`
      );
    }
    if (new Set(enabled).size !== enabled.length) {
      throw new Error(`${EMAIL_TYPES_RECORD_PATH}: ${projectId} lists a type twice.`);
    }
  }
  return record;
}

/**
 * Holds one secret version to the record.
 * @param {object} input Check input.
 * @param {string} input.projectId Firebase project id.
 * @param {string} input.version Version id.
 * @param {string} input.payloadText The version's payload. Never printed.
 * @param {("all"|Array<string>)} input.recorded What the record says.
 * @param {Array<string>} input.knownTypes Types the source declares.
 * @return {{errors: Array<string>, summary: string}} Findings.
 */
export function evaluateEnabledEmailTypes({projectId, version, payloadText, recorded, knownTypes}) {
  const subject = `${EMAIL_SECRET} version ${version} in ${projectId}`;
  const delivered = enabledEmailTypesIn(payloadText);
  if (delivered === null) {
    const problem = `${subject} has no readable enabledEmailTypes, so what it delivers is unknown.`;
    return {errors: [problem], summary: `  ${problem}`};
  }
  const summary = `  ${subject} delivers ${describe(delivered, knownTypes)}.`;
  if (sameTypes(delivered, recorded)) {
    return {errors: [], summary};
  }
  return {
    errors: [
      `${subject} delivers ${describe(delivered, knownTypes)}, but ${EMAIL_TYPES_RECORD_PATH} ` +
        `records ${describe(recorded, knownTypes)}. If the version is right, record it in the ` +
        "reviewed pull request that pins it; if not, build a newer version from the bound one.",
    ],
    summary,
  };
}

function enabledEmailTypesIn(payloadText) {
  let enabled;
  try {
    enabled = JSON.parse(payloadText)?.enabledEmailTypes;
  } catch {
    return null;
  }
  if (enabled === ALL) return ALL;
  return Array.isArray(enabled) && enabled.every((type) => typeof type === "string") ?
    enabled :
    null;
}

function sameTypes(left, right) {
  if (left === ALL || right === ALL) return left === right;
  const normalize = (types) => [...new Set(types)].sort().join();
  return normalize(left) === normalize(right);
}

function describe(enabled, knownTypes) {
  if (enabled === ALL) return "every type";
  const known = knownTypes.filter((type) => enabled.includes(type));
  const unknown = new Set(enabled.filter((type) => !knownTypes.includes(type))).size;
  const names = [...known, ...(unknown > 0 ? [`${unknown} name(s) this commit does not declare`] : [])];
  return names.length === 0 ? "no type" : names.join(", ");
}
