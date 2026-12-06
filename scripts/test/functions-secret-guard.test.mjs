import assert from "node:assert/strict";
import {mkdirSync, mkdtempSync, readFileSync, writeFileSync} from "node:fs";
import {tmpdir} from "node:os";
import {dirname, join, resolve} from "node:path";
import {test} from "node:test";
import {fileURLToPath} from "node:url";

import {
  EMAIL_PROJECTS,
  EMAIL_SECRET,
  EMAIL_TYPES_RECORD_PATH,
  parseEmailTypes,
  parseEmailTypesRecord,
} from "../lib/email-types-guard.mjs";
import {
  createFunctionsSecretBackend,
  decodeFirestoreValue,
} from "../lib/functions-secret-backend.mjs";
import {
  ACKNOWLEDGED_DROPS_KEY,
  GUARDED_PROJECTS,
  REVENUECAT_SECRET,
  SECRET_VERSION_MANIFEST_PATH,
  boundSecretVersions,
  buildGrantSnapshot,
  describeKeyChange,
  diffSecretPayloadKeys,
  evaluateAllowlistInvariant,
  evaluateAllowlistSuperset,
  evaluateDeployedBindings,
  evaluateGrantSurvival,
  isServerGrantedProduct,
  evaluateSecretDrift,
  parseDeclaredSecretNames,
  parseGrantSnapshot,
  parseSecretVersionManifest,
  requiredAllowlistFloor,
  requiredProducts,
  SERVER_GRANTED_PRODUCT_IDS,
} from "../lib/functions-secret-guard.mjs";
import {GoogleApiError, createGoogleRestClient} from "../lib/google-rest-client.mjs";
import {
  PINNED_FIREBASE_TOOLS_VERSION,
  createGoogleAccessTokenSource,
  resolvePinnedFirebaseToolsRoot,
} from "../lib/pinned-firebase-tools.mjs";
import {
  EXIT,
  readRepositoryInputs,
  runEmailTypesCheck,
  runPreflight,
  runVerifyDeploy,
} from "../verify-functions-secrets.mjs";

const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..", "..");
const PRODUCTION = "ascend-prod-9c8f2";
const STAGING = "ascend-staging-fa7d5";
const PROMO = "rc_promo_app_access_lifetime";
const NOW = new Date("2026-09-25T20:00:00Z");
const LIFETIME = "2226-07-08T16:14:30Z";

// Stand-ins for the secret fields. The whole suite asserts none of them ever
// reaches a log line.
const SECRET_VALUES = Object.freeze({
  apiKey: "sk_live_api_key_value_that_must_never_be_printed",
  webhookAuthorization: "Bearer webhook-authorization-value-never-printed",
  webhookSigningSecret: "whsec_signing_secret_value_that_must_never_print",
  appId: "app1a2b3c4d5",
});

function revenueCatConfig(allowedProductIds, overrides = {}) {
  return JSON.stringify({
    ...SECRET_VALUES,
    entitlementId: "app_access",
    allowedProductIds,
    ...overrides,
  });
}

// The versions the 2026-09-25 incident moved between. Version 3 was built
// from a stale local copy and dropped the promo id every comp carries.
const V2 = revenueCatConfig(["ascend_yearly", "ascend_monthly", PROMO]);
const V3 = revenueCatConfig([
  "ascend_lifetime",
  "ascend_monthly",
  "ascend_yearly",
  "ascend_yearly_welcome",
]);
// Stands in for the healthy version: everything the Release build sells, including the welcome
// product the Superwall decline offer sells, and the promo id every comp carries.
const V4 = revenueCatConfig([
  "ascend_lifetime",
  "ascend_monthly",
  "ascend_yearly",
  "ascend_yearly_welcome",
  PROMO,
]);

// The email config as production's record describes it.
function emailConfig(enabledEmailTypes) {
  return JSON.stringify({...SECRET_VALUES, enabledEmailTypes});
}
const PRODUCTION_EMAIL = emailConfig(["drop_announcement"]);

const repository = readRepositoryInputs(REPO_ROOT);

function manifestWith(projectId, pins) {
  const manifest = JSON.parse(repository.manifestText);
  manifest[projectId] = {...manifest[projectId], ...pins};
  return JSON.stringify(manifest);
}

function functionResource(id, bindings) {
  return {
    name: `projects/${PRODUCTION}/locations/us-central1/functions/${id}`,
    serviceConfig: {
      secretEnvironmentVariables: Object.entries(bindings).map(([secret, version]) => ({
        key: secret,
        projectId: PRODUCTION,
        secret,
        version: String(version),
      })),
    },
  };
}

function productionFunctions({revenueCat = 4} = {}) {
  return [
    functionResource("revenueCatWebhook", {[REVENUECAT_SECRET]: revenueCat}),
    functionResource("reconcileAppAccess", {[REVENUECAT_SECRET]: revenueCat}),
    functionResource("processRevenueCatAnalyticsOutbox", {MIXPANEL_SERVER_CONFIG: 2}),
    functionResource("processEmailJobs", {TRANSACTIONAL_EMAIL_CONFIG: 1}),
    functionResource("processStravaUploads", {STRAVA_SERVER_CONFIG: 2}),
    functionResource("onWorkoutWritten", {}),
  ];
}

const compedGrants = [
  {uid: "captain", productId: PROMO, accessUntil: LIFETIME},
  {uid: "viktor", productId: PROMO, accessUntil: LIFETIME},
];
const compLedger = [
  {uid: "captain", lastAction: "grant", productId: PROMO, landing: "LANDED"},
  {uid: "viktor", lastAction: "grant", productId: PROMO, landing: "LANDED"},
];

/**
 * An in-memory project the CLI's run functions read through.
 */
function fakeBackend({
  latest = {
    [REVENUECAT_SECRET]: {version: "4", state: "ENABLED"},
    MIXPANEL_SERVER_CONFIG: {version: "2", state: "ENABLED"},
    TRANSACTIONAL_EMAIL_CONFIG: {version: "1", state: "ENABLED"},
    STRAVA_SERVER_CONFIG: {version: "2", state: "ENABLED"},
  },
  payloads = {
    [`${REVENUECAT_SECRET}@2`]: V2,
    [`${REVENUECAT_SECRET}@3`]: V3,
    [`${REVENUECAT_SECRET}@4`]: V4,
  },
  functions = productionFunctions(),
  grants = compedGrants,
  ledger = compLedger,
  status = {},
  failWith = null,
} = {}) {
  const fail = () => {
    if (failWith) throw failWith;
  };
  const versions = {
    [`${EMAIL_SECRET}@1`]: PRODUCTION_EMAIL,
    [`${EMAIL_SECRET}@2`]: PRODUCTION_EMAIL,
    ...payloads,
  };
  return {
    accessed: [],
    async latestSecretVersion(secret) {
      fail();
      return latest[secret] ?? null;
    },
    async accessSecretVersion(secret, version) {
      fail();
      this.accessed.push(`${secret}@${version}`);
      const payload = versions[`${secret}@${version}`];
      if (payload === undefined) throw new Error(`no ${secret}@${version}`);
      return payload;
    },
    async listFunctions() {
      fail();
      return functions;
    },
    async listGrants() {
      fail();
      return grants;
    },
    async listCompLedger() {
      fail();
      return ledger;
    },
    async readEntitlementStatus(uid) {
      return status[uid] ?? null;
    },
  };
}

function capturingLog() {
  const lines = [];
  const record = (level) => (message) => lines.push({level, message});
  return {
    lines,
    log: {
      info: record("info"),
      notice: record("notice"),
      warning: record("warning"),
      error: record("error"),
    },
    text: () => lines.map((line) => `${line.level}: ${line.message}`).join("\n"),
    errors: () => lines.filter((line) => line.level === "error").map((line) => line.message),
  };
}

function assertNoSecretValues(text) {
  for (const [field, value] of Object.entries(SECRET_VALUES)) {
    assert.ok(!text.includes(value), `the ${field} value reached the log`);
  }
}

function snapshotDirectory() {
  return mkdtempSync(join(tmpdir(), "ascend-secret-guard-"));
}

// ---------------------------------------------------------------------------
// The committed contract
// ---------------------------------------------------------------------------

test("the functions source declares the secrets the manifest pins, for every guarded project", () => {
  const declared = parseDeclaredSecretNames(repository.functionSources);
  assert.deepEqual(declared, [
    "MIXPANEL_SERVER_CONFIG",
    "REVENUECAT_SERVER_CONFIG",
    "STRAVA_SERVER_CONFIG",
    "TRANSACTIONAL_EMAIL_CONFIG",
  ]);

  const manifest = parseSecretVersionManifest(repository.manifestText, declared);
  assert.deepEqual(Object.keys(manifest).sort(), Object.keys(GUARDED_PROJECTS).sort());
  for (const {pins, acknowledgedDrops} of Object.values(manifest)) {
    assert.deepEqual(Object.keys(pins).sort(), declared);
    assert.deepEqual(acknowledgedDrops, []);
  }
});

test("every secret declaration form is found, so a new one cannot slip past the manifest", () => {
  assert.deepEqual(
    parseDeclaredSecretNames([
      'export const a = defineSecret("ALPHA_CONFIG");',
      "const b = defineJsonSecret('BETA_CONFIG');",
      "defineSecret(\n  `GAMMA_CONFIG`\n)",
      'defineSecret("ALPHA_CONFIG")',
    ]),
    ["ALPHA_CONFIG", "BETA_CONFIG", "GAMMA_CONFIG"]
  );
});

test("the manifest refuses a missing, unknown, stale or non-integer pin", () => {
  const declared = ["ALPHA", "BETA"];
  const valid = {
    [STAGING]: {ALPHA: 1, BETA: 2},
    [PRODUCTION]: {ALPHA: 3, BETA: 4},
  };
  assert.deepEqual(parseSecretVersionManifest(JSON.stringify(valid), declared), {
    [STAGING]: {pins: {ALPHA: "1", BETA: "2"}, acknowledgedDrops: []},
    [PRODUCTION]: {pins: {ALPHA: "3", BETA: "4"}, acknowledgedDrops: []},
  });

  const cases = [
    [{[STAGING]: valid[STAGING]}, new RegExp(`${PRODUCTION} has no pins`)],
    [{...valid, "ascend-f2e4f": {ALPHA: 1, BETA: 1}}, /"ascend-f2e4f" is not a guarded project/],
    [{...valid, [PRODUCTION]: {ALPHA: 3}}, /must pin BETA to a positive integer/],
    [{...valid, [PRODUCTION]: {ALPHA: 3, BETA: 4, GONE: 1}}, /pins GONE, which no function/],
    [{...valid, [PRODUCTION]: {ALPHA: "3", BETA: 4}}, /must pin ALPHA to a positive integer/],
    [{...valid, [PRODUCTION]: {ALPHA: 0, BETA: 4}}, /must pin ALPHA to a positive integer/],
  ];
  for (const [manifest, pattern] of cases) {
    assert.throws(() => parseSecretVersionManifest(JSON.stringify(manifest), declared), pattern);
  }
  assert.throws(() => parseSecretVersionManifest("{", declared), /not valid JSON/);
});

test("an allowlist drop is acknowledged only for the pinned version, and anything else is refused", () => {
  const declared = [REVENUECAT_SECRET];
  const withAcknowledgement = (acknowledgement) => JSON.stringify({
    [STAGING]: {[REVENUECAT_SECRET]: 2},
    [PRODUCTION]: {[REVENUECAT_SECRET]: 5, [ACKNOWLEDGED_DROPS_KEY]: acknowledgement},
  });

  assert.deepEqual(
    parseSecretVersionManifest(
      withAcknowledgement({[REVENUECAT_SECRET]: {version: 5, productIds: ["b_product", "a_product"]}}),
      declared
    )[PRODUCTION],
    {pins: {[REVENUECAT_SECRET]: "5"}, acknowledgedDrops: ["a_product", "b_product"]}
  );

  const cases = [
    [
      {[REVENUECAT_SECRET]: {version: 4, productIds: ["ascend_lifetime"]}},
      /acknowledges drops from version 4, but REVENUECAT_SERVER_CONFIG is pinned to version 5[\s\S]*remove the stale one/,
    ],
    [{MIXPANEL_SERVER_CONFIG: {version: 5, productIds: ["x"]}}, /names MIXPANEL_SERVER_CONFIG; only a pinned REVENUECAT_SERVER_CONFIG/],
    [{[REVENUECAT_SECRET]: {version: 5, productIds: []}}, /must be \{"version"/],
    [{[REVENUECAT_SECRET]: {version: 5, productIds: ["x", "x"]}}, /must be \{"version"/],
    [{[REVENUECAT_SECRET]: {version: "5", productIds: ["x"]}}, /must be \{"version"/],
    [["ascend_lifetime"], /must be an object keyed by secret name/],
  ];
  for (const [acknowledgement, pattern] of cases) {
    assert.throws(() => parseSecretVersionManifest(withAcknowledgement(acknowledgement), declared), pattern);
  }
});

test("the required products are derived from the app's own configuration", () => {
  const production = requiredAllowlistFloor({projectId: PRODUCTION, ...repository});
  assert.equal(production.entitlementId, "app_access");
  assert.deepEqual(
    production.products.map((entry) => entry.productId),
    ["ascend_lifetime", "ascend_monthly", "ascend_yearly", "ascend_yearly_welcome", PROMO]
  );
  assert.match(
    production.products.find((entry) => entry.productId === "ascend_yearly_welcome").reasons.join(),
    /Release build sells it \(ASCEND_REVENUECAT_WELCOME_PRODUCT_ID\)/
  );
  assert.match(
    production.products.find((entry) => entry.productId === "ascend_lifetime").reasons.join(),
    /Release build sells it \(ASCEND_REVENUECAT_LIFETIME_PRODUCT_ID\)/
  );
  assert.match(
    production.products.find((entry) => entry.productId === PROMO).reasons.join(),
    /comp-access\.mjs grants it \(lifetime comps\)/
  );
  assert.match(
    production.products.find((entry) => entry.productId === "ascend_yearly").reasons.join(),
    /Release build sells it \(ASCEND_REVENUECAT_YEARLY_PRODUCT_ID\)/
  );

  const staging = requiredAllowlistFloor({projectId: STAGING, ...repository});
  assert.deepEqual(
    staging.products.map((entry) => entry.productId),
    [
      "ascend_staging_lifetime",
      "ascend_staging_monthly",
      "ascend_staging_yearly",
      "ascend_staging_yearly_welcome",
    ]
  );
});

test("the floor refuses to assert nothing", () => {
  assert.throws(
    () => requiredAllowlistFloor({
      projectId: PRODUCTION,
      pbxproj: repository.pbxproj.replaceAll("ASCEND_REVENUECAT_", "ASCEND_OTHER_"),
      monetizationSource: repository.monetizationSource,
    }),
    /declares no ASCEND_REVENUECAT_\*_PRODUCT_ID/
  );
  assert.throws(
    () => requiredAllowlistFloor({
      projectId: PRODUCTION,
      pbxproj: repository.pbxproj,
      monetizationSource: "struct Nothing {}",
    }),
    /exactly one default revenueCatEntitlementID; found 0/
  );
  assert.throws(
    () => requiredAllowlistFloor({projectId: "ascend-f2e4f", ...repository}),
    /not a project the Functions secret guard covers/
  );
});

// ---------------------------------------------------------------------------
// Key diffs
// ---------------------------------------------------------------------------

test("a changed secret is described by key names and never by values", () => {
  const change = diffSecretPayloadKeys(V2, V3);
  assert.deepEqual(change, {
    kind: "json",
    added: [],
    removed: [],
    changed: ["allowedProductIds"],
  });
  const described = describeKeyChange(change);
  assert.equal(described, "keys changed allowedProductIds");
  assertNoSecretValues(described);
  assert.ok(!described.includes(PROMO));

  const rotated = diffSecretPayloadKeys(
    V4,
    revenueCatConfig(["ascend_lifetime"], {apiKey: "sk_live_rotated", newField: true, appId: undefined})
  );
  assert.deepEqual(rotated, {
    kind: "json",
    added: ["newField"],
    removed: ["appId"],
    changed: ["allowedProductIds", "apiKey"],
  });
  assert.equal(
    describeKeyChange(rotated),
    "keys changed allowedProductIds, apiKey; added newField; removed appId"
  );

  assert.deepEqual(diffSecretPayloadKeys(V4, V4), {kind: "identical"});
  assert.deepEqual(
    diffSecretPayloadKeys('{"a":{"x":1,"y":2}}', '{ "a": {"y":2, "x":1} }'),
    {kind: "json", added: [], removed: [], changed: []}
  );
  assert.equal(
    describeKeyChange(diffSecretPayloadKeys('{"a":1}', '{ "a": 1 }')),
    "no key's value changed (formatting only)"
  );
  assert.deepEqual(diffSecretPayloadKeys("plain-token-one", "plain-token-two"), {kind: "opaque"});
  assert.doesNotMatch(describeKeyChange({kind: "opaque"}), /plain-token/);
});

// ---------------------------------------------------------------------------
// Drift
// ---------------------------------------------------------------------------

const declaredRevenueCat = [REVENUECAT_SECRET];
const incidentBindings = boundSecretVersions(productionFunctions({revenueCat: 2}));

test("the 2026-09-25 rebind is refused, naming the functions, the versions and the changed key", () => {
  const {errors, notices} = evaluateSecretDrift({
    projectId: PRODUCTION,
    declaredSecrets: declaredRevenueCat,
    pins: {[REVENUECAT_SECRET]: "2"},
    latest: {[REVENUECAT_SECRET]: {version: "3", state: "ENABLED"}},
    bound: incidentBindings,
    keyChanges: {[REVENUECAT_SECRET]: {"2": diffSecretPayloadKeys(V2, V3)}},
  });

  assert.deepEqual(notices, []);
  assert.equal(errors.length, 1);
  assert.match(errors[0], /REVENUECAT_SERVER_CONFIG in ascend-prod-9c8f2: version 3 is the latest/);
  assert.match(errors[0], /pins version 2 at this commit, so version 3 was never acknowledged/);
  assert.match(
    errors[0],
    /would move reconcileAppAccess, revenueCatWebhook from version 2 to version 3 \(keys changed allowedProductIds\)/
  );
  assert.match(errors[0], /add a newer version rebuilt from the bound one/);
  assertNoSecretValues(errors[0]);
});

test("an acknowledged version is a notice that still names what changes", () => {
  const {errors, notices} = evaluateSecretDrift({
    projectId: PRODUCTION,
    declaredSecrets: declaredRevenueCat,
    pins: {[REVENUECAT_SECRET]: "4"},
    latest: {[REVENUECAT_SECRET]: {version: "4", state: "ENABLED"}},
    bound: boundSecretVersions(productionFunctions({revenueCat: 3})),
    keyChanges: {[REVENUECAT_SECRET]: {"3": diffSecretPayloadKeys(V3, V4)}},
  });
  assert.deepEqual(errors, []);
  assert.deepEqual(notices, [
    "REVENUECAT_SERVER_CONFIG in ascend-prod-9c8f2: this deploy moves " +
      "reconcileAppAccess, revenueCatWebhook from version 3 to the pinned " +
      "version 4 (keys changed allowedProductIds).",
  ]);
});

test("every other drift shape is refused", () => {
  const base = {
    projectId: PRODUCTION,
    declaredSecrets: declaredRevenueCat,
    bound: boundSecretVersions(productionFunctions({revenueCat: 4})),
  };
  const cases = [
    [
      "a live version the commit never pinned",
      {pins: {[REVENUECAT_SECRET]: "3"}, latest: {[REVENUECAT_SECRET]: {version: "4", state: "ENABLED"}}},
      /already bound to version 4, so this commit's pin no longer describes what is live/,
    ],
    [
      "a pin ahead of Secret Manager",
      {pins: {[REVENUECAT_SECRET]: "5"}, latest: {[REVENUECAT_SECRET]: {version: "4", state: "ENABLED"}}},
      /pins version 5, but the latest version is 4[\s\S]*Version 5 does not exist yet/,
    ],
    [
      "a disabled latest version",
      {pins: {[REVENUECAT_SECRET]: "5"}, latest: {[REVENUECAT_SECRET]: {version: "5", state: "DISABLED"}}},
      /version 5 is the latest in ascend-prod-9c8f2 but is DISABLED[\s\S]*latest alias still resolves to it/,
    ],
    [
      "an unpinned version of a secret nothing binds yet",
      {
        declaredSecrets: ["NEW_CONFIG"],
        pins: {NEW_CONFIG: "1"},
        latest: {NEW_CONFIG: {version: "2", state: "ENABLED"}},
      },
      /version 2 was never acknowledged\. No deployed function binds it yet, so this deploy would bind version 2\./,
    ],
    [
      "a secret with no latest version",
      {pins: {[REVENUECAT_SECRET]: "4"}, latest: {}},
      /has no readable latest version/,
    ],
    [
      "a declared secret the manifest does not pin",
      {pins: {}, latest: {[REVENUECAT_SECRET]: {version: "4", state: "ENABLED"}}},
      /pins no version of it for ascend-prod-9c8f2/,
    ],
  ];
  for (const [name, input, pattern] of cases) {
    const {errors} = evaluateSecretDrift({...base, ...input});
    assert.equal(errors.length, 1, name);
    assert.match(errors[0], pattern, name);
  }
});

test("a secret no function binds yet is allowed at its pinned version", () => {
  const {errors, notices} = evaluateSecretDrift({
    projectId: STAGING,
    declaredSecrets: ["NEW_CONFIG"],
    pins: {NEW_CONFIG: "1"},
    latest: {NEW_CONFIG: {version: "1", state: "ENABLED"}},
    bound: {},
  });
  assert.deepEqual(errors, []);
  assert.match(notices[0], /no deployed function binds it yet/);
});

test("bindings are grouped by secret from the Cloud Functions resources", () => {
  assert.deepEqual(boundSecretVersions(productionFunctions({revenueCat: 3})), {
    [REVENUECAT_SECRET]: [
      {functionId: "reconcileAppAccess", version: "3"},
      {functionId: "revenueCatWebhook", version: "3"},
    ],
    MIXPANEL_SERVER_CONFIG: [{functionId: "processRevenueCatAnalyticsOutbox", version: "2"}],
    STRAVA_SERVER_CONFIG: [{functionId: "processStravaUploads", version: "2"}],
    TRANSACTIONAL_EMAIL_CONFIG: [{functionId: "processEmailJobs", version: "1"}],
  });
});

test("a deploy that bound anything but the pin is refused afterwards", () => {
  const errors = evaluateDeployedBindings({
    projectId: PRODUCTION,
    declaredSecrets: [REVENUECAT_SECRET, "MIXPANEL_SERVER_CONFIG", "UNBOUND_CONFIG"],
    pins: {[REVENUECAT_SECRET]: "4", MIXPANEL_SERVER_CONFIG: "2", UNBOUND_CONFIG: "1"},
    bound: boundSecretVersions([
      functionResource("revenueCatWebhook", {[REVENUECAT_SECRET]: 5}),
      functionResource("reconcileAppAccess", {[REVENUECAT_SECRET]: 4}),
      functionResource("processRevenueCatAnalyticsOutbox", {MIXPANEL_SERVER_CONFIG: 2}),
    ]),
  });
  assert.equal(errors.length, 2);
  assert.match(errors[0], /revenueCatWebhook in ascend-prod-9c8f2 is bound to REVENUECAT_SERVER_CONFIG version 5, not the pinned version 4/);
  assert.match(errors[1], /UNBOUND_CONFIG: no function deployed/);
});

// ---------------------------------------------------------------------------
// The allowlist invariant
// ---------------------------------------------------------------------------

const productionFloor = requiredAllowlistFloor({projectId: PRODUCTION, ...repository});

test("version 3's allowlist fails the production invariant and version 4's passes", () => {
  const required = requiredProducts(productionFloor, compedGrants, NOW);
  const v3 = evaluateAllowlistInvariant({
    projectId: PRODUCTION,
    version: "3",
    payloadText: V3,
    entitlementId: "app_access",
    required,
  });
  assert.equal(v3.errors.length, 1);
  assert.match(
    v3.errors[0],
    /REVENUECAT_SERVER_CONFIG version 3 in ascend-prod-9c8f2 does not allowlist rc_promo_app_access_lifetime, which scripts\/comp-access\.mjs grants it \(lifetime comps\) and 2 live app_access grants hold it/
  );
  assertNoSecretValues(v3.errors[0]);

  const v4 = evaluateAllowlistInvariant({
    projectId: PRODUCTION,
    version: "4",
    payloadText: V4,
    entitlementId: "app_access",
    required,
  });
  assert.deepEqual(v4.errors, []);
  assert.deepEqual(v4.allowedProductIds, JSON.parse(V4).allowedProductIds);
});

test("the comp product is required in production even when nobody holds a comp", () => {
  const {errors} = evaluateAllowlistInvariant({
    projectId: PRODUCTION,
    version: "3",
    payloadText: V3,
    entitlementId: "app_access",
    required: requiredProducts(productionFloor, [], NOW),
  });
  assert.equal(errors.length, 1);
  assert.match(errors[0], /does not allowlist rc_promo_app_access_lifetime/);
});

test("every product a live grant holds is required, and an expired grant holds nothing", () => {
  // The staging build sells nothing promotional, so only the live grants can require this one.
  const stagingFloor = requiredAllowlistFloor({projectId: STAGING, ...repository});
  const required = requiredProducts(stagingFloor, [
    {uid: "a", productId: PROMO, accessUntil: LIFETIME},
    {uid: "b", productId: PROMO, accessUntil: null},
    {uid: "c", productId: "rc_promo_app_access_weekly", accessUntil: "2026-09-01T00:00:00Z"},
  ], NOW);
  assert.deepEqual(required.map((entry) => entry.productId), [
    "ascend_staging_lifetime",
    "ascend_staging_monthly",
    "ascend_staging_yearly",
    "ascend_staging_yearly_welcome",
    PROMO,
  ]);
  assert.deepEqual(
    required.find((entry) => entry.productId === PROMO).reasons,
    ["2 live app_access grants hold it"]
  );

  const {errors} = evaluateAllowlistInvariant({
    projectId: STAGING,
    version: "3",
    payloadText: revenueCatConfig([
      "ascend_staging_lifetime",
      "ascend_staging_monthly",
      "ascend_staging_yearly",
      "ascend_staging_yearly_welcome",
    ]),
    entitlementId: "app_access",
    required,
  });
  assert.equal(errors.length, 1);
  assert.match(errors[0], /does not allowlist rc_promo_app_access_lifetime, which 2 live app_access grants hold it/);
});

test("an entitlement or allowlist the functions cannot use is refused without quoting it", () => {
  const required = requiredProducts(productionFloor, [], NOW);
  const wrongEntitlement = evaluateAllowlistInvariant({
    projectId: PRODUCTION,
    version: "5",
    payloadText: revenueCatConfig(JSON.parse(V4).allowedProductIds, {entitlementId: "premium_secret_name"}),
    entitlementId: "app_access",
    required,
  });
  assert.equal(wrongEntitlement.errors.length, 1);
  assert.match(wrongEntitlement.errors[0], /does not name the app's entitlement "app_access"/);
  assert.ok(!wrongEntitlement.errors[0].includes("premium_secret_name"));

  const noAllowlist = evaluateAllowlistInvariant({
    projectId: PRODUCTION,
    version: "5",
    payloadText: revenueCatConfig(undefined),
    entitlementId: "app_access",
    required,
  });
  assert.match(noAllowlist.errors.at(-1), /has no allowedProductIds array of strings/);
  assert.equal(noAllowlist.allowedProductIds, null);

  const notJson = evaluateAllowlistInvariant({
    projectId: PRODUCTION,
    version: "5",
    payloadText: "not json at all",
    entitlementId: "app_access",
    required,
  });
  assert.deepEqual(notJson.errors, [
    "REVENUECAT_SERVER_CONFIG version 5 in ascend-prod-9c8f2 is not a JSON object, so it cannot be checked.",
  ]);
});

// ---------------------------------------------------------------------------
// Grant survival
// ---------------------------------------------------------------------------

function survivalSnapshot(grants = compedGrants, ledger = compLedger) {
  return buildGrantSnapshot({
    projectId: PRODUCTION,
    takenAt: NOW,
    entitlementId: "app_access",
    grants,
    ledger,
  });
}

test("every pre-deploy grant that still exists and is allowlisted survives", () => {
  const result = evaluateGrantSurvival({
    snapshot: survivalSnapshot(),
    currentGrants: compedGrants,
    allowedProductIds: JSON.parse(V4).allowedProductIds,
    now: NOW,
  });
  assert.deepEqual(result.errors, []);
  assert.deepEqual(result.warnings, []);
  assert.equal(
    result.summary,
    "2 of 2 pre-deploy grant(s) still held and allowlisted (2 of them comped per comp_grants)."
  );
});

test("a grant the deploy deleted, or will delete on the next reconcile, fails loudly", () => {
  const result = evaluateGrantSurvival({
    snapshot: survivalSnapshot(),
    currentGrants: [compedGrants[1]],
    allowedProductIds: JSON.parse(V3).allowedProductIds,
    statusByUid: {
      captain: {
        isActive: false,
        sourceEventType: "CLIENT_RECONCILIATION",
        verifiedAt: "2026-09-25T21:00:48Z",
      },
    },
    now: NOW,
  });
  assert.equal(result.errors.length, 2);
  assert.match(
    result.errors[0],
    /^LOST: captain \(comped\) held users\/\{uid\}\/entitlements\/app_access \(rc_promo_app_access_lifetime\) before this deploy and no longer does\. Its entitlement_status says isActive false, sourceEventType CLIENT_RECONCILIATION/
  );
  assert.match(
    result.errors[1],
    /^WILL BE LOST: viktor \(comped\) holds users\/\{uid\}\/entitlements\/app_access for rc_promo_app_access_lifetime, which the version the functions are now bound to does not allowlist/
  );
});

test("a grant that expired during the deploy is not a loss, and a pre-existing ledger gap is a warning", () => {
  const snapshot = survivalSnapshot(
    [
      {uid: "captain", productId: PROMO, accessUntil: LIFETIME},
      {uid: "lapsed", productId: "ascend_monthly", accessUntil: "2026-09-25T19:59:00Z"},
    ],
    [
      ...compLedger,
      {uid: "revoked", lastAction: "revoke", productId: PROMO, landing: null},
    ]
  );
  const result = evaluateGrantSurvival({
    snapshot,
    currentGrants: [compedGrants[0]],
    allowedProductIds: JSON.parse(V4).allowedProductIds,
    now: NOW,
  });
  assert.deepEqual(result.errors, []);
  assert.equal(result.warnings.length, 1);
  assert.match(
    result.warnings[0],
    /comp_grants records a comp for viktor \(rc_promo_app_access_lifetime, landing LANDED\), but it held no users\/\{uid\}\/entitlements\/app_access before this deploy either/
  );
  assert.match(result.summary, /1 of 2 pre-deploy grant\(s\) still held and allowlisted \(1 of them comped per comp_grants\); 1 expired during the deploy/);
});

// ---------------------------------------------------------------------------
// The free week: a grant the server writes with no RevenueCat product behind it
// ---------------------------------------------------------------------------

const FREE_WEEK = "ascend_free_week";
const WEEK_ENDS = "2026-10-01T20:00:00Z";

test("the server-granted product is the one the free week function writes", () => {
  // functions/test/freeWeek.test.ts holds the grant the function writes to the
  // same vector, so the two sides cannot name different products.
  const vector = JSON.parse(readFileSync(
    join(REPO_ROOT, "SharedTestVectors", "server-granted-products-vector.json"),
    "utf8"
  ));
  assert.deepEqual([...SERVER_GRANTED_PRODUCT_IDS], vector.serverGrantedProductIds);
  for (const productId of vector.serverGrantedProductIds) {
    assert.equal(isServerGrantedProduct(productId), true);
  }
  assert.equal(isServerGrantedProduct(FREE_WEEK), true);
  assert.equal(isServerGrantedProduct(PROMO), false);
  assert.equal(isServerGrantedProduct(null), false);
});

test("a running free week is never demanded of the RevenueCat allowlist", () => {
  const floor = requiredAllowlistFloor({projectId: PRODUCTION, ...repository});
  const weeks = Array.from({length: 500}, (_, index) => (
    {uid: `week-${index}`, productId: FREE_WEEK, accessUntil: WEEK_ENDS}
  ));
  const required = requiredProducts(floor, [...compedGrants, ...weeks], NOW);

  assert.equal(required.some((entry) => entry.productId === FREE_WEEK), false);
  assert.deepEqual(required, requiredProducts(floor, compedGrants, NOW));

  const {errors} = evaluateAllowlistInvariant({
    projectId: PRODUCTION,
    version: "4",
    payloadText: V4,
    entitlementId: "app_access",
    required,
  });
  assert.deepEqual(errors, []);
});

test("a free week survives a deploy whose allowlist has never heard of it", () => {
  const week = {uid: "on-the-house", productId: FREE_WEEK, accessUntil: WEEK_ENDS};
  const result = evaluateGrantSurvival({
    snapshot: survivalSnapshot([...compedGrants, week]),
    currentGrants: [...compedGrants, week],
    allowedProductIds: JSON.parse(V4).allowedProductIds,
    now: NOW,
  });
  assert.deepEqual(result.errors, []);
  assert.match(result.summary, /^3 of 3 pre-deploy grant\(s\) still held and allowlisted/);
});

test("a free week that ends during the deploy is an expiry, and one that vanishes early is a loss", () => {
  const ending = {uid: "ending", productId: FREE_WEEK, accessUntil: "2026-09-25T19:59:00Z"};
  const running = {uid: "running", productId: FREE_WEEK, accessUntil: WEEK_ENDS};
  const result = evaluateGrantSurvival({
    snapshot: survivalSnapshot([ending, running], []),
    currentGrants: [],
    allowedProductIds: JSON.parse(V4).allowedProductIds,
    now: NOW,
  });
  assert.equal(result.errors.length, 1);
  assert.match(result.errors[0], /^LOST: running held users\/\{uid\}\/entitlements\/app_access \(ascend_free_week\)/);
  assert.match(result.summary, /1 expired during the deploy/);
});

test("a purchase during the week, or a refund back onto it, is not a loss", () => {
  const bought = evaluateGrantSurvival({
    snapshot: survivalSnapshot(
      [{uid: "climber", productId: FREE_WEEK, accessUntil: WEEK_ENDS}],
      []
    ),
    currentGrants: [{uid: "climber", productId: "ascend_yearly", accessUntil: LIFETIME}],
    allowedProductIds: JSON.parse(V4).allowedProductIds,
    now: NOW,
  });
  assert.deepEqual(bought.errors, []);

  const refunded = evaluateGrantSurvival({
    snapshot: survivalSnapshot(
      [{uid: "climber", productId: "ascend_yearly", accessUntil: LIFETIME}],
      []
    ),
    currentGrants: [{uid: "climber", productId: FREE_WEEK, accessUntil: WEEK_ENDS}],
    allowedProductIds: JSON.parse(V4).allowedProductIds,
    now: NOW,
  });
  assert.deepEqual(refunded.errors, []);
});

test("a snapshot from another project or another tool is refused", () => {
  const text = JSON.stringify(survivalSnapshot());
  assert.equal(parseGrantSnapshot(text, PRODUCTION).grants.length, 2);
  assert.throws(() => parseGrantSnapshot(text, STAGING), /taken for ascend-prod-9c8f2, not ascend-staging-fa7d5/);
  assert.throws(() => parseGrantSnapshot('{"grants": []}', PRODUCTION), /not one the preflight wrote/);
});

// ---------------------------------------------------------------------------
// The command, end to end against an in-memory project
// ---------------------------------------------------------------------------

test("replaying the incident: the preflight refuses version 3 before anything deploys", async () => {
  const capture = capturingLog();
  const directory = snapshotDirectory();
  const backend = fakeBackend({
    latest: {
      [REVENUECAT_SECRET]: {version: "3", state: "ENABLED"},
      MIXPANEL_SERVER_CONFIG: {version: "2", state: "ENABLED"},
      TRANSACTIONAL_EMAIL_CONFIG: {version: "1", state: "ENABLED"},
      STRAVA_SERVER_CONFIG: {version: "2", state: "ENABLED"},
    },
    functions: productionFunctions({revenueCat: 2}),
  });

  const exitCode = await runPreflight({
    projectId: PRODUCTION,
    backend,
    repository: {
      ...repository,
      manifestText: manifestWith(PRODUCTION, {[REVENUECAT_SECRET]: 2, TRANSACTIONAL_EMAIL_CONFIG: 1}),
    },
    snapshotPath: join(directory, "snapshot.json"),
    now: () => NOW,
    log: capture.log,
  });

  assert.equal(exitCode, EXIT.unsafe);
  const errors = capture.errors();
  assert.equal(errors.length, 4);
  assert.match(errors[0], /version 3 was never acknowledged[\s\S]*\(keys changed allowedProductIds\)/);
  assert.match(errors[1], /version 3 in ascend-prod-9c8f2 does not allowlist rc_promo_app_access_lifetime/);
  assert.match(errors[2], /version 3 in ascend-prod-9c8f2 drops rc_promo_app_access_lifetime, which bound version 2 allowlists\./);
  assert.match(errors[3], /must not run: 3 problem\(s\) above\. Nothing has been deployed/);
  assertNoSecretValues(capture.text());
  assert.throws(() => readFileSync(join(directory, "snapshot.json")), /ENOENT/);
});

test("pinning a version does not excuse an allowlist that drops a live product", async () => {
  const capture = capturingLog();
  const exitCode = await runPreflight({
    projectId: PRODUCTION,
    backend: fakeBackend({
      latest: {
        [REVENUECAT_SECRET]: {version: "3", state: "ENABLED"},
        MIXPANEL_SERVER_CONFIG: {version: "2", state: "ENABLED"},
        TRANSACTIONAL_EMAIL_CONFIG: {version: "1", state: "ENABLED"},
        STRAVA_SERVER_CONFIG: {version: "2", state: "ENABLED"},
      },
      functions: productionFunctions({revenueCat: 2}),
    }),
    repository: {
      ...repository,
      manifestText: manifestWith(PRODUCTION, {[REVENUECAT_SECRET]: 3, TRANSACTIONAL_EMAIL_CONFIG: 1}),
    },
    snapshotPath: null,
    now: () => NOW,
    log: capture.log,
  });

  assert.equal(exitCode, EXIT.unsafe);
  assert.match(capture.text(), /notice: [^\n]*moves reconcileAppAccess, revenueCatWebhook from version 2 to the pinned version 3 \(keys changed allowedProductIds\)/);
  assert.equal(capture.errors().length, 3);
  assert.match(capture.errors()[0], /does not allowlist rc_promo_app_access_lifetime/);
  assert.match(capture.errors()[1], /drops rc_promo_app_access_lifetime, which bound version 2 allowlists/);
  assertNoSecretValues(capture.text());
});

// Version 5 drops a product version 4 allowlists that nothing sells, no comp
// uses and no live grant holds, so only the superset check can see it.
const RETIRED = "ascend_weekly";
const V4_WITH_RETIRED = revenueCatConfig([...JSON.parse(V4).allowedProductIds, RETIRED]);
const V5 = revenueCatConfig(JSON.parse(V4).allowedProductIds);

function supersetPreflight({acknowledgement, payloads} = {}) {
  const pins = {[REVENUECAT_SECRET]: 5, TRANSACTIONAL_EMAIL_CONFIG: 1};
  if (acknowledgement) pins[ACKNOWLEDGED_DROPS_KEY] = acknowledgement;
  const capture = capturingLog();
  const run = runPreflight({
    projectId: PRODUCTION,
    backend: fakeBackend({
      latest: {
        [REVENUECAT_SECRET]: {version: "5", state: "ENABLED"},
        MIXPANEL_SERVER_CONFIG: {version: "2", state: "ENABLED"},
        TRANSACTIONAL_EMAIL_CONFIG: {version: "1", state: "ENABLED"},
        STRAVA_SERVER_CONFIG: {version: "2", state: "ENABLED"},
      },
      payloads: payloads ?? {[`${REVENUECAT_SECRET}@4`]: V4_WITH_RETIRED, [`${REVENUECAT_SECRET}@5`]: V5},
    }),
    repository: {...repository, manifestText: manifestWith(PRODUCTION, pins)},
    snapshotPath: null,
    now: () => NOW,
    log: capture.log,
  });
  return run.then((exitCode) => ({exitCode, capture}));
}

test("a pinned version that drops a product the bound version allowlists is refused, naming it", async () => {
  const {exitCode, capture} = await supersetPreflight();
  assert.equal(exitCode, EXIT.unsafe, capture.text());
  assert.equal(capture.errors().length, 2);
  assert.match(
    capture.errors()[0],
    /REVENUECAT_SERVER_CONFIG version 5 in ascend-prod-9c8f2 drops ascend_weekly, which bound version 4 allowlists\.[\s\S]*acknowledge the drop for the pinned version in functions\/secret-versions\.json/
  );
  assertNoSecretValues(capture.text());
});

test("an acknowledged drop deploys with a notice naming it", async () => {
  const {exitCode, capture} = await supersetPreflight({
    acknowledgement: {[REVENUECAT_SECRET]: {version: 5, productIds: [RETIRED]}},
  });
  assert.equal(exitCode, EXIT.safe, capture.text());
  assert.match(
    capture.text(),
    /notice: REVENUECAT_SERVER_CONFIG version 5 in ascend-prod-9c8f2 drops ascend_weekly, which bound version 4 allowlists; functions\/secret-versions\.json acknowledges that drop for version 5\./
  );
});

test("an acknowledgement for a product the pinned version does not drop is refused as stale", async () => {
  const {exitCode, capture} = await supersetPreflight({
    acknowledgement: {[REVENUECAT_SECRET]: {version: 5, productIds: [RETIRED, "ascend_monthly"]}},
  });
  assert.equal(exitCode, EXIT.unsafe, capture.text());
  assert.equal(capture.errors().length, 2);
  assert.match(capture.errors()[0], /acknowledges dropping ascend_monthly from REVENUECAT_SERVER_CONFIG version 5[\s\S]*stale\. Remove it\./);
  assert.match(capture.text(), /notice: [^\n]*drops ascend_weekly[^\n]*acknowledges that drop/);

  const stale = await supersetPreflight({
    acknowledgement: {[REVENUECAT_SECRET]: {version: 4, productIds: [RETIRED]}},
  });
  assert.equal(stale.exitCode, EXIT.unverified);
  assert.match(stale.capture.errors()[0], /acknowledges drops from version 4, but REVENUECAT_SERVER_CONFIG is pinned to version 5/);
});

test("the superset check fails closed when a bound RevenueCat version cannot be read", async () => {
  for (const payloads of [
    {[`${REVENUECAT_SECRET}@5`]: V5},
    {[`${REVENUECAT_SECRET}@4`]: JSON.stringify({entitlementId: "app_access"}), [`${REVENUECAT_SECRET}@5`]: V5},
  ]) {
    const {exitCode, capture} = await supersetPreflight({payloads});
    assert.equal(exitCode, EXIT.unverified, capture.text());
    assert.match(capture.errors()[0], /nothing is verified/);
    assertNoSecretValues(capture.text());
  }
});

test("the superset check compares with every bound version and ignores the acknowledgement of another version", () => {
  const input = {
    projectId: PRODUCTION,
    pin: "5",
    latestVersion: "5",
    latestAllowed: ["ascend_monthly"],
    boundAllowlists: {"3": ["ascend_monthly", "ascend_yearly"], "4": ["ascend_yearly", PROMO]},
    acknowledgedDrops: [],
  };
  const {errors, notices} = evaluateAllowlistSuperset(input);
  assert.deepEqual(notices, []);
  assert.equal(errors.length, 2);
  assert.match(errors[0], /drops ascend_yearly, which bound versions 3 and 4 allowlist\./);
  assert.match(errors[1], /drops rc_promo_app_access_lifetime, which bound version 4 allowlists\./);

  const unpinned = evaluateAllowlistSuperset({
    ...input,
    latestVersion: "6",
    acknowledgedDrops: ["ascend_yearly", PROMO],
  });
  assert.equal(unpinned.errors.length, 2);
  assert.deepEqual(unpinned.notices, []);

  assert.deepEqual(
    evaluateAllowlistSuperset({...input, boundAllowlists: {}, acknowledgedDrops: ["ascend_yearly"]}),
    {errors: [], notices: []}
  );
});

test("an acknowledged move still deploys when a bound version of another secret can no longer be read to compare", async () => {
  const capture = capturingLog();
  const functions = productionFunctions().map((fn) =>
    fn.name.endsWith("/processRevenueCatAnalyticsOutbox") ?
      functionResource("processRevenueCatAnalyticsOutbox", {MIXPANEL_SERVER_CONFIG: 1}) :
      fn
  );
  const exitCode = await runPreflight({
    projectId: PRODUCTION,
    backend: fakeBackend({
      functions,
      payloads: {[`${REVENUECAT_SECRET}@4`]: V4, "MIXPANEL_SERVER_CONFIG@2": "{}"},
    }),
    repository: {
      ...repository,
      manifestText: manifestWith(PRODUCTION, {[REVENUECAT_SECRET]: 4, TRANSACTIONAL_EMAIL_CONFIG: 1}),
    },
    snapshotPath: null,
    now: () => NOW,
    log: capture.log,
  });
  assert.equal(exitCode, EXIT.safe, capture.text());
  assert.match(
    capture.text(),
    /notice: [^\n]*from version 1 to the pinned version 2 \(the versions could not be read to compare \(no MIXPANEL_SERVER_CONFIG@1\)\)/
  );
});

test("a healthy deploy records its grants and the post-deploy check proves they survived", async () => {
  const directory = snapshotDirectory();
  const snapshotPath = join(directory, "snapshot.json");
  const productionRepository = {
    ...repository,
    manifestText: manifestWith(PRODUCTION, {[REVENUECAT_SECRET]: 4, TRANSACTIONAL_EMAIL_CONFIG: 1}),
  };

  const preflight = capturingLog();
  assert.equal(
    await runPreflight({
      projectId: PRODUCTION,
      backend: fakeBackend(),
      repository: productionRepository,
      snapshotPath,
      now: () => NOW,
      log: preflight.log,
    }),
    EXIT.safe,
    preflight.text()
  );
  const snapshot = JSON.parse(readFileSync(snapshotPath, "utf8"));
  assert.deepEqual(snapshot.grants.map((grant) => grant.uid), ["captain", "viktor"]);

  const verify = capturingLog();
  assert.equal(
    await runVerifyDeploy({
      projectId: PRODUCTION,
      backend: fakeBackend(),
      repository: productionRepository,
      snapshotPath,
      now: () => NOW,
      log: verify.log,
    }),
    EXIT.safe,
    verify.text()
  );
  assert.match(verify.text(), /2 of 2 pre-deploy grant\(s\) still held and allowlisted/);

  const lost = capturingLog();
  assert.equal(
    await runVerifyDeploy({
      projectId: PRODUCTION,
      backend: fakeBackend({grants: [compedGrants[1]]}),
      repository: productionRepository,
      snapshotPath,
      now: () => NOW,
      log: lost.log,
    }),
    EXIT.unsafe
  );
  assert.match(lost.errors()[0], /^LOST: captain \(comped\)/);
  assert.match(lost.errors().at(-1), /Stopping before rules, Storage and Hosting/);

  const rebound = capturingLog();
  assert.equal(
    await runVerifyDeploy({
      projectId: PRODUCTION,
      backend: fakeBackend({functions: productionFunctions({revenueCat: 5})}),
      repository: productionRepository,
      snapshotPath,
      now: () => NOW,
      log: rebound.log,
    }),
    EXIT.unsafe
  );
  assert.match(rebound.errors()[0], /bound to REVENUECAT_SERVER_CONFIG version 5, not the pinned version 4/);
  assertNoSecretValues(rebound.text());
});

test("a read that could not run is 'could not verify', never a pass", async () => {
  for (const run of [runPreflight, runVerifyDeploy]) {
    const directory = snapshotDirectory();
    const snapshotPath = join(directory, "snapshot.json");
    writeFileSync(snapshotPath, JSON.stringify(survivalSnapshot()));
    const capture = capturingLog();
    const exitCode = await run({
      projectId: PRODUCTION,
      backend: fakeBackend({
        failWith: new GoogleApiError({message: "HTTP 503", status: 503, transient: true}),
      }),
      repository,
      snapshotPath,
      now: () => NOW,
      log: capture.log,
    });
    assert.equal(exitCode, EXIT.unverified, run.name);
    assert.match(capture.errors()[0], /nothing is verified: HTTP 503/);
  }

  const missingSnapshot = capturingLog();
  assert.equal(
    await runVerifyDeploy({
      projectId: PRODUCTION,
      backend: fakeBackend(),
      repository,
      snapshotPath: join(snapshotDirectory(), "absent.json"),
      now: () => NOW,
      log: missingSnapshot.log,
    }),
    EXIT.unverified
  );
});

// ---------------------------------------------------------------------------
// Enabled email types
// ---------------------------------------------------------------------------

const DEV = "ascend-f2e4f";

test("the record names every project's enabled email types, from types the source declares", () => {
  const known = parseEmailTypes(repository.emailTypesSource);
  assert.ok(known.includes("weekly_recap_active"));
  const record = parseEmailTypesRecord(repository.emailTypesRecordText, known);

  const projects = JSON.parse(readFileSync(join(REPO_ROOT, ".firebaserc"), "utf8")).projects;
  assert.deepEqual(Object.keys(record).sort(), [...new Set(Object.values(projects))].sort());
  assert.deepEqual([...EMAIL_PROJECTS].sort(), Object.keys(record).sort());
});

test("a record that misses a project, misspells a type or repeats one is refused", () => {
  const known = ["birthday", "drop_announcement"];
  const record = {[DEV]: "all", [STAGING]: "all", [PRODUCTION]: ["drop_announcement"]};
  assert.deepEqual(parseEmailTypesRecord(JSON.stringify(record), known), record);

  for (const [broken, message] of [
    [{[DEV]: "all", [STAGING]: "all"}, /must record exactly/],
    [{...record, [PRODUCTION]: ["drop_anouncement"]}, /must be "all" or a list/],
    [{...record, [PRODUCTION]: "none"}, /must be "all" or a list/],
    [{...record, [PRODUCTION]: ["birthday", "birthday"]}, /lists a type twice/],
  ]) {
    assert.throws(() => parseEmailTypesRecord(JSON.stringify(broken), known), message);
  }
  assert.throws(() => parseEmailTypes("export const OTHER = 1;"), /no longer declares EMAIL_TYPES/);
});

async function preflightWithEmail(payload) {
  const capture = capturingLog();
  const exitCode = await runPreflight({
    projectId: PRODUCTION,
    backend: fakeBackend({payloads: {
      [`${REVENUECAT_SECRET}@4`]: V4,
      ...(payload === undefined ? {} : {[`${EMAIL_SECRET}@1`]: payload}),
    }}),
    repository: {
      ...repository,
      manifestText: manifestWith(PRODUCTION, {[REVENUECAT_SECRET]: 4, [EMAIL_SECRET]: 1}),
    },
    now: () => NOW,
    log: capture.log,
  });
  assertNoSecretValues(capture.text());
  return {exitCode, capture};
}

test("a pinned email config that delivers an unrecorded type stops the deploy", async () => {
  const {exitCode, capture} = await preflightWithEmail(
    emailConfig(["drop_announcement", "weekly_recap_active"])
  );

  assert.equal(exitCode, EXIT.unsafe);
  assert.match(
    capture.errors()[0],
    new RegExp(
      `version 1 in ${PRODUCTION} delivers weekly_recap_active, drop_announcement, but ` +
        `${EMAIL_TYPES_RECORD_PATH} records drop_announcement\.`
    )
  );
});

test("an email config switched to every type, or with no readable list, stops the deploy", async () => {
  for (const [payload, message] of [
    [emailConfig("all"), /delivers every type, but/],
    [emailConfig(undefined), /has no readable enabledEmailTypes/],
    ["not json", /has no readable enabledEmailTypes/],
  ]) {
    const {exitCode, capture} = await preflightWithEmail(payload);
    assert.equal(exitCode, EXIT.unsafe, payload);
    assert.match(capture.errors()[0], message);
  }
});

test("a name the source does not declare is counted, never quoted", async () => {
  const {exitCode, capture} = await preflightWithEmail(
    emailConfig(["drop_announcement", SECRET_VALUES.apiKey])
  );

  assert.equal(exitCode, EXIT.unsafe);
  assert.match(capture.errors()[0], /drop_announcement, 1 name\(s\) this commit does not declare/);
});

function devBackend(enabledEmailTypes, {bound = true} = {}) {
  return fakeBackend({
    payloads: {[`${EMAIL_SECRET}@6`]: emailConfig(enabledEmailTypes)},
    functions: bound ? [functionResource("processEmailJobs", {[EMAIL_SECRET]: 6})] : [],
  });
}

test("the dev check reads what the deployed functions are bound to", async () => {
  for (const [backend, expected] of [
    [devBackend("all"), EXIT.safe],
    [devBackend(["birthday"]), EXIT.unsafe],
    [devBackend("all", {bound: false}), EXIT.unverified],
    [fakeBackend({failWith: new Error("HTTP 503")}), EXIT.unverified],
  ]) {
    const capture = capturingLog();
    assert.equal(
      await runEmailTypesCheck({projectId: DEV, backend, repository, log: capture.log}),
      expected,
      capture.text()
    );
    assertNoSecretValues(capture.text());
  }
});

// ---------------------------------------------------------------------------
// The REST layer
// ---------------------------------------------------------------------------

function fakeClient(routes) {
  const requests = [];
  return {
    requests,
    async getJson(url) {
      requests.push({method: "GET", url});
      return route(url);
    },
    async postJson(url, body) {
      requests.push({method: "POST", url, body});
      return route(url, body);
    },
  };

  function route(url, body) {
    for (const [pattern, respond] of routes) {
      if (pattern.test(url)) return respond(url, body);
    }
    throw new GoogleApiError({message: `no route for ${url}`, status: 404, transient: false});
  }
}

test("the backend resolves latest the way the deploy does and treats 404 as absent", async () => {
  const backend = createFunctionsSecretBackend({
    projectId: PRODUCTION,
    client: fakeClient([
      [/REVENUECAT_SERVER_CONFIG\/versions\/latest$/, () => ({
        name: "projects/123/secrets/REVENUECAT_SERVER_CONFIG/versions/4",
        state: "ENABLED",
      })],
      [/versions\/4:access$/, () => ({payload: {data: Buffer.from(V4).toString("base64")}})],
    ]),
  });
  assert.deepEqual(await backend.latestSecretVersion(REVENUECAT_SECRET), {version: "4", state: "ENABLED"});
  assert.equal(await backend.latestSecretVersion("ABSENT_CONFIG"), null);
  assert.equal(await backend.accessSecretVersion(REVENUECAT_SECRET, "4"), V4);
});

test("the backend pages functions and refuses an unreachable region", async () => {
  const backend = createFunctionsSecretBackend({
    projectId: PRODUCTION,
    client: fakeClient([
      [/functions\?pageSize=200&pageToken=next$/, () => ({functions: [{name: "b"}]})],
      [/functions\?pageSize=200$/, () => ({functions: [{name: "a"}], nextPageToken: "next"})],
    ]),
  });
  assert.deepEqual(await backend.listFunctions(), [{name: "a"}, {name: "b"}]);

  const unreachable = createFunctionsSecretBackend({
    projectId: PRODUCTION,
    client: fakeClient([[/functions/, () => ({functions: [], unreachable: ["us-east1"]})]]),
  });
  await assert.rejects(unreachable.listFunctions(), /could not reach us-east1/);
});

test("the backend pages every grant by document name and keeps only app_access grants", async () => {
  const documentName = (uid, id = "app_access") =>
    `projects/${PRODUCTION}/databases/(default)/documents/users/${uid}/entitlements/${id}`;
  const firstPage = Array.from({length: 300}, (_, index) => ({
    document: {
      name: documentName(`u${String(index).padStart(3, "0")}`, index === 5 ? "other" : "app_access"),
      fields: {
        productId: {stringValue: PROMO},
        accessUntil: {timestampValue: LIFETIME},
      },
    },
  }));
  const client = fakeClient([
    [/:runQuery$/, (url, body) => body.structuredQuery.startAt ?
      [{document: {name: documentName("zed"), fields: {productId: {nullValue: null}}}}, {readTime: "t"}] :
      [...firstPage, {readTime: "t"}]],
  ]);
  const grants = await createFunctionsSecretBackend({projectId: PRODUCTION, client}).listGrants("app_access");

  assert.equal(grants.length, 300);
  assert.deepEqual(grants.at(-1), {uid: "zed", productId: null, accessUntil: null});
  assert.deepEqual(grants[0], {uid: "u000", productId: PROMO, accessUntil: LIFETIME});
  const queries = client.requests.map((request) => request.body.structuredQuery);
  assert.deepEqual(queries[0].from, [{collectionId: "entitlements", allDescendants: true}]);
  assert.deepEqual(queries[1].startAt, {
    values: [{referenceValue: documentName("u299")}],
    before: false,
  });
});

test("the ledger reader takes the last history entry", async () => {
  const client = fakeClient([
    [/comp_grants\?pageSize=300$/, () => ({
      documents: [{
        name: `projects/${PRODUCTION}/databases/(default)/documents/comp_grants/captain`,
        fields: {
          lastAction: {stringValue: "grant"},
          history: {arrayValue: {values: [
            {mapValue: {fields: {action: {stringValue: "revoke"}, productId: {stringValue: "old"}}}},
            {mapValue: {fields: {
              action: {stringValue: "grant"},
              productId: {stringValue: PROMO},
              landing: {stringValue: "LANDED"},
            }}},
          ]}},
        },
      }],
    })],
  ]);
  assert.deepEqual(
    await createFunctionsSecretBackend({projectId: PRODUCTION, client}).listCompLedger(),
    [{uid: "captain", lastAction: "grant", productId: PROMO, landing: "LANDED"}]
  );
  assert.deepEqual(decodeFirestoreValue({integerValue: "7"}), 7);
  assert.deepEqual(decodeFirestoreValue({booleanValue: false}), false);
});

function fakeFetch(responses) {
  const calls = [];
  const fetchImpl = async (url, init) => {
    calls.push({url, init});
    const next = responses.shift();
    if (next instanceof Error) throw next;
    return {
      ok: next.status >= 200 && next.status < 300,
      status: next.status,
      text: async () => next.body,
    };
  };
  return {calls, fetchImpl};
}

test("the REST client retries a transient failure and attributes every request to the project", async () => {
  const {calls, fetchImpl} = fakeFetch([
    {status: 503, body: '{"error":{"message":"backend unavailable"}}'},
    new TypeError("socket hang up"),
    {status: 200, body: '{"ok":true}'},
  ]);
  const client = createGoogleRestClient({
    getAccessToken: async () => "access-token",
    quotaProjectId: PRODUCTION,
    fetchImpl,
    sleep: async () => {},
  });
  assert.deepEqual(await client.getJson("https://example.test/a"), {ok: true});
  assert.equal(calls.length, 3);
  assert.equal(calls[0].init.headers.Authorization, "Bearer access-token");
  assert.equal(calls[0].init.headers["x-goog-user-project"], PRODUCTION);
});

test("the REST client returns a refusal at once and never quotes a body", async () => {
  const {calls, fetchImpl} = fakeFetch([
    {status: 403, body: '{"error":{"message":"Permission denied on secret"},"payload":"leak"}'},
  ]);
  const client = createGoogleRestClient({
    getAccessToken: async () => "access-token",
    quotaProjectId: PRODUCTION,
    fetchImpl,
    sleep: async () => {},
  });
  await assert.rejects(client.getJson("https://example.test/secret:access"), (error) => {
    assert.equal(error.status, 403);
    assert.equal(error.transient, false);
    assert.equal(error.message, "GET https://example.test/secret:access failed with HTTP 403: Permission denied on secret");
    return true;
  });
  assert.equal(calls.length, 1);

  const exhausted = createGoogleRestClient({
    getAccessToken: async () => "access-token",
    quotaProjectId: PRODUCTION,
    fetchImpl: fakeFetch([{status: 500, body: ""}, {status: 500, body: ""}, {status: 500, body: ""}]).fetchImpl,
    sleep: async () => {},
  });
  await assert.rejects(exhausted.getJson("https://example.test/b"), /HTTP 500/);
});

// ---------------------------------------------------------------------------
// The deploy credential
// ---------------------------------------------------------------------------

function pinnedAuthStub(accessToken) {
  const directory = mkdtempSync(join(tmpdir(), "ascend-pinned-auth-"));
  mkdirSync(join(directory, "lib"));
  writeFileSync(
    join(directory, "package.json"),
    JSON.stringify({name: "firebase-tools", version: PINNED_FIREBASE_TOOLS_VERSION})
  );
  writeFileSync(
    join(directory, "lib/auth.js"),
    [
      "exports.getGlobalDefaultAccount = () => ({tokens: {refresh_token: \"local-refresh\"}});",
      `exports.getAccessToken = async (refreshToken) => ({access_token: ${JSON.stringify(accessToken)} ?? refreshToken});`,
    ].join("\n")
  );
  return directory;
}

test("access tokens are minted from FIREBASE_TOKEN through the pinned CLI", async () => {
  const getAccessToken = createGoogleAccessTokenSource({
    firebaseToolsRoot: pinnedAuthStub("minted-access"),
    refreshToken: "ci-refresh",
  });
  assert.equal(await getAccessToken(), "minted-access");

  const refused = createGoogleAccessTokenSource({
    firebaseToolsRoot: pinnedAuthStub(null),
    refreshToken: "ci-refresh",
  });
  await assert.rejects(refused(), /Google refused the Firebase refresh token/);

  const unpinned = pinnedAuthStub("x");
  writeFileSync(
    join(unpinned, "package.json"),
    JSON.stringify({name: "firebase-tools", version: "99.0.0"})
  );
  assert.throws(
    () => createGoogleAccessTokenSource({firebaseToolsRoot: unpinned, refreshToken: "t"}),
    /resolved 99\.0\.0/
  );
});

test("the pinned CLI root comes from FIREBASE_TOOLS_ROOT or npm's exec cache", () => {
  assert.equal(
    resolvePinnedFirebaseToolsRoot({env: {FIREBASE_TOOLS_ROOT: "/pinned"}, execFile: () => {
      throw new Error("must not run");
    }}),
    "/pinned"
  );

  const root = mkdtempSync(join(tmpdir(), "ascend-npx-"));
  mkdirSync(join(root, "node_modules/.bin"), {recursive: true});
  mkdirSync(join(root, "node_modules/firebase-tools"));
  let invoked;
  const resolved = resolvePinnedFirebaseToolsRoot({
    env: {},
    execFile: (command, args) => {
      invoked = [command, ...args].join(" ");
      return `${join(root, "node_modules/.bin/firebase")}\n`;
    },
  });
  assert.equal(invoked, `npm exec --yes --package=firebase-tools@${PINNED_FIREBASE_TOOLS_VERSION} -- which firebase`);
  assert.match(resolved, /node_modules\/firebase-tools$/);
});

// ---------------------------------------------------------------------------
// The workflows
// ---------------------------------------------------------------------------

// No YAML parser is a dependency of this repository, so these read the
// workflows' block structure by indentation: a key only counts at its exact
// position under its parent, comments never count, and a step is only the
// keys written at step level.

function workflow(name) {
  return readFileSync(join(REPO_ROOT, ".github/workflows", name), "utf8").split("\n");
}

function indentOf(line) {
  return line.length - line.trimStart().length;
}

function section(lines, key, indent) {
  const header = `${" ".repeat(indent)}${key}:`;
  const start = lines.findIndex((line) => line === header);
  if (start === -1) return null;
  const body = [];
  for (const line of lines.slice(start + 1)) {
    if (line.trim() === "" || line.trimStart().startsWith("#")) continue;
    if (indentOf(line) <= indent) break;
    body.push(line);
  }
  return body;
}

function requiredSection(lines, key, indent) {
  const body = section(lines, key, indent);
  assert.ok(body, `missing ${key}: at indent ${indent}`);
  return body;
}

function mapping(lines, indent) {
  return Object.fromEntries(
    lines
      .filter((line) => indentOf(line) === indent)
      .map((line) => {
        const [key, ...value] = line.trim().split(":");
        return [key, value.join(":").trim()];
      })
  );
}

function jobSteps(lines, job) {
  const jobLines = requiredSection(requiredSection(lines, "jobs", 0), job, 2);
  const steps = [];
  for (const line of requiredSection(jobLines, "steps", 4)) {
    if (line.startsWith("      - ")) {
      steps.push([`        ${line.slice(8)}`]);
      continue;
    }
    assert.ok(steps.length > 0 && indentOf(line) > 6, `unexpected step line: ${line}`);
    steps.at(-1).push(line);
  }
  return steps.map((step) => {
    const keys = mapping(step, 8);
    return {
      name: keys.name,
      run: keys.run,
      keys: Object.keys(keys),
      env: mapping(section(step, "env", 8) ?? [], 10),
    };
  });
}

function assertUnconditionalGuard(step, command) {
  assert.ok(step, "missing guard step");
  assert.equal(step.run, command, step.name);
  assert.equal(step.env.FIREBASE_TOKEN, "${{ secrets.FIREBASE_TOKEN }}", step.name);
  assert.ok(!step.keys.includes("continue-on-error"), `${step.name} must not continue on error`);
}

for (const [file, project] of [
  ["deploy-production.yml", '"${{ vars.FIREBASE_PROJECT_ID_PRODUCTION }}"'],
  ["deploy-staging.yml", STAGING],
]) {
  test(`${file} checks secrets before any backend change and grants before rules`, () => {
    const steps = jobSteps(workflow(file), "deploy-firebase");
    const names = steps.map((step) => step.name);
    const preflightName = "Verify Functions secrets before any backend change";
    const verifyName = "Verify the Functions deploy kept every paid-access grant";
    const order = [
      preflightName,
      "Deploy Firestore indexes",
      "Deploy Functions",
      "Verify deployed functions match this ref",
      verifyName,
      "Deploy Firestore rules",
    ].map((name) => names.indexOf(name));
    for (const position of order) assert.notEqual(position, -1);
    assert.deepEqual(order, [...order].sort((a, b) => a - b));

    const firstDeploy = steps.findIndex((step) => /^npx -y firebase-tools@[\d.]+ deploy /.test(step.run ?? ""));
    assert.notEqual(firstDeploy, -1);
    assert.ok(order[0] < firstDeploy, "the preflight must precede every firebase deploy");

    const snapshot = "--snapshot \"$RUNNER_TEMP/functions-secret-snapshot.json\"";
    const preflight = steps[order[0]];
    const verify = steps[order[4]];
    assertUnconditionalGuard(
      preflight,
      `node scripts/verify-functions-secrets.mjs preflight --project ${project} ${snapshot}`
    );
    assertUnconditionalGuard(
      verify,
      `node scripts/verify-functions-secrets.mjs verify-deploy --project ${project} ${snapshot}`
    );
    for (const step of [preflight, verify]) {
      assert.ok(!step.keys.includes("if"), `${step.name} must not be conditional`);
    }
  });
}

test("a daily read-only check reports a secret drift before the next deploy trips on it", () => {
  const lines = workflow("functions-secret-drift.yml");
  const on = requiredSection(lines, "on", 0);
  const schedule = requiredSection(on, "schedule", 2);
  assert.match(schedule.join("\n"), /^ {4}- cron: "[^"]+"$/);
  assert.ok(section(on, "workflow_dispatch", 2), "the drift check can be run by hand");
  assert.deepEqual(mapping(requiredSection(lines, "permissions", 0), 2), {contents: "read"});

  const steps = jobSteps(lines, "report");
  for (const project of Object.keys(GUARDED_PROJECTS)) {
    const command = `node scripts/verify-functions-secrets.mjs preflight --project ${project}`;
    assertUnconditionalGuard(steps.find((step) => step.run === command), command);
  }
  for (const project of EMAIL_PROJECTS.filter((id) => !Object.hasOwn(GUARDED_PROJECTS, id))) {
    const command = `node scripts/verify-functions-secrets.mjs email-types --project ${project}`;
    assertUnconditionalGuard(steps.find((step) => step.run === command), command);
  }
  for (const step of steps) {
    assert.doesNotMatch(step.run ?? "", /--snapshot|verify-deploy|firebase-tools@[\d.]+ deploy/, step.name);
  }
});

test("the manifest lives where every functions path filter already watches", () => {
  assert.equal(SECRET_VERSION_MANIFEST_PATH, "functions/secret-versions.json");
  for (const file of ["deploy-production.yml", "deploy-staging.yml"]) {
    const push = requiredSection(requiredSection(workflow(file), "on", 0), "push", 2);
    const paths = requiredSection(push, "paths", 4)
      .filter((line) => indentOf(line) === 6)
      .map((line) => line.trim().replace(/^- /, "").replace(/^"(.*)"$/, "$1"));
    assert.ok(paths.includes("functions/**"), file);
  }
});
