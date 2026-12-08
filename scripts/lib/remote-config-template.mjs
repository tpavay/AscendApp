/**
 * Pure helpers for reasoning about a Remote Config template, split out from
 * `scripts/deploy-remote-config.mjs` so the "do not clobber a live kill switch" rule is
 * testable without a Firebase project.
 */

import {isDeepStrictEqual} from "node:util";

/**
 * Firebase stores parameter values as strings, so a flipped switch comes back off the wire
 * as the string "false", not the boolean. Anything that is not recognisably false - a
 * missing parameter, an empty value, a typo - is treated as "not off", because the caller
 * uses this to decide whether publishing would *undo* something, and guessing "off" there
 * would block routine deploys on a malformed entry.
 */
/**
 * Parameters that are operator *settings* rather than kill switches.
 *
 * A kill switch is a Boolean that ships on and is flipped off to stop a path. A setting carries a
 * value an operator moves deliberately, so it is held to its own contract: the right type, a
 * healthy checked-in baseline, and a description. Both still have to be read by the app, because a
 * parameter nothing reads is a lever that moves nothing.
 *
 * `workout_sync_recovery_epoch` is the first: bumping it after a rules or backend fix gives every
 * stopped workout one more automatic sync attempt without shipping a binary. That matters because
 * `firestore.rules` deploys independently of app releases, so a build-change trigger alone cannot
 * unstick the workouts a rules fix repairs.
 */
export const SETTING_PARAMETERS = Object.freeze({
  minimum_supported_app_version: Object.freeze({ valueType: "STRING", healthyDefault: "0.0.0" }),
  recommended_app_version: Object.freeze({ valueType: "STRING", healthyDefault: "0.0.0" }),
  // Server-read delays for the lifecycle drip emails, in hours (`functions/src/lifecycleDripEmails.ts`).
  lifecycle_email_paywall_abandoned_delay_hours: Object.freeze({ valueType: "NUMBER", healthyDefault: "2" }),
  lifecycle_email_free_week_unused_delay_hours: Object.freeze({ valueType: "NUMBER", healthyDefault: "24" }),
  lifecycle_email_trial_reminder_lead_hours: Object.freeze({ valueType: "NUMBER", healthyDefault: "24" }),
  // What a headphone session's start does when no headphone motion arrives (`block`, `warn` or
  // `off`). Ships at `warn`, the one mode that neither locks a climber out nor drops the probe's
  // evidence, and the app falls back to it for any value it does not recognise.
  headphone_presence_gate_mode: Object.freeze({ valueType: "STRING", healthyDefault: "warn" }),
  workout_sync_recovery_epoch: Object.freeze({
    valueType: "NUMBER",
    healthyDefault: "0",
    // Only ever increased, so its checked-in value is a floor rather than a desired state: once
    // an operator has bumped it, no publish of this template can restate it correctly. That makes
    // the full replace's refusal permanent by design, and the way out is to put the live value
    // back afterwards rather than to leave the project at the floor.
    monotonic: true,
  }),
});

/**
 * Boolean parameters that gate a *rollout* rather than a path that must keep running.
 *
 * A kill switch ships on, and flipping it off is the emergency. A rollout is the opposite: the
 * feature is not live until an operator turns it on, so "off" is its healthy checked-in state and
 * "on" is the deliberate move. That inverts two rules that would otherwise read a rollout wrongly:
 * a live `false` is not a tripped switch that must stop an automated republish, and a live `true`
 * is not drift to quietly overwrite - it is the operator having shipped the feature, and restating
 * the checked-in `false` over it would pull the feature back from every climber at once.
 *
 * `gear_drop_push_enabled` is the first: the gear push stays silent until the captain decides the
 * consent question for climbers who opted in to climb alerts only.
 * `free_week_after_decline_enabled` is the second: the founder letter and the server-granted free
 * week stay dark, and a decline reopens the paywall, until the captain turns it on.
 * `apple_health_step_recalculation_enabled` rewrites climbers' stored step counts, so it changes
 * nothing anywhere until the captain approves that backfill and turns it on.
 */
export const ROLLOUT_PARAMETERS = Object.freeze({
  gear_drop_push_enabled: Object.freeze({ healthyDefault: "false" }),
  free_week_after_decline_enabled: Object.freeze({ healthyDefault: "false" }),
  apple_health_step_recalculation_enabled: Object.freeze({ healthyDefault: "false" }),
  // The lifecycle drip emails: each sweep stays dark until the captain turns its switch on.
  lifecycle_email_paywall_abandoned_enabled: Object.freeze({ healthyDefault: "false" }),
  lifecycle_email_free_week_unused_enabled: Object.freeze({ healthyDefault: "false" }),
  lifecycle_email_trial_reminder_enabled: Object.freeze({ healthyDefault: "false" }),
});

/**
 * Parameters only a Cloud Function reads, so no Swift catalog names them.
 *
 * The parity check exists so the app never reads a parameter the template lacks and the template
 * never carries one nothing reads. A parameter read by `functions/src` is the second case's
 * legitimate exception, and adding a Swift case just to satisfy the check would be a client change
 * that no app reads. Everything else about them - shape, rollout or setting contract, the full
 * replace guard - applies unchanged. Add a key here only when a function reads it.
 */
export const SERVER_ONLY_PARAMETERS = Object.freeze([
  "lifecycle_email_paywall_abandoned_enabled",
  "lifecycle_email_paywall_abandoned_delay_hours",
  "lifecycle_email_free_week_unused_enabled",
  "lifecycle_email_free_week_unused_delay_hours",
  "lifecycle_email_trial_reminder_enabled",
  "lifecycle_email_trial_reminder_lead_hours",
]);

export function isRolloutParameter(key) {
  return Object.hasOwn(ROLLOUT_PARAMETERS, key);
}

/**
 * Parameters whose first publish and every later change are captain operations.
 *
 * The minimum version can lock out the installed base and App Review. The recommended version
 * still changes launch UX for every matching build. They stay in the checked-in template and the
 * archive-to-live validation, but the additive kill-switch workflow must never publish or report
 * them as an automatic dev/staging addition.
 */
export const CAPTAIN_ONLY_PARAMETERS = Object.freeze([
  "minimum_supported_app_version",
  "recommended_app_version",
]);

export function isAutomaticallyPublishedParameter(key) {
  return !CAPTAIN_ONLY_PARAMETERS.includes(key);
}

export function isSettingParameter(key) {
  return Object.hasOwn(SETTING_PARAMETERS, key);
}

/** Whether this setting is only ever increased, so restating its checked-in floor is a move. */
export function isMonotonicSetting(key) {
  return SETTING_PARAMETERS[key]?.monotonic === true;
}

/**
 * What a captain must do in the console after overriding the refusal for `key`.
 *
 * `null` for a setting that returns to parity on its own - a threshold disarms back to the
 * checked-in baseline, so publishing it is the disarm and needs no follow-up. A monotonic setting
 * never returns to parity, so the override is the only way past the guard and it leaves the
 * project at the floor; the value has to be put back by hand, and the tool knows what it was.
 *
 * A rollout an operator turned on is the same shape: the checked-in template is pinned to `false`,
 * so it cannot match the live project until the rollout is retired, and each full replace pulls the
 * feature back until it is turned on again. A rollout the live project holds off with no conditions
 * returns to parity like a threshold does.
 */
export function overrideRecoveryStep(key, liveTemplate) {
  if (isRolloutParameter(key)) {
    const liveParameter = templateParameters(liveTemplate)[key];
    if (isParameterOff(liveParameter) && liveParameter?.conditionalValues === undefined) {
      return null;
    }

    const liveValue = liveParameter?.defaultValue?.value;
    const conditions = liveParameter?.conditionalValues === undefined ? "" : " and its conditional values";

    return (
      `${key} is a rollout, and publishing restates "${ROLLOUT_PARAMETERS[key].healthyDefault}" over ` +
      `the live ${JSON.stringify(liveValue)}${conditions}, which moves every climber's next launch ` +
      "back off the feature. The checked-in value stays false by design, so the template will not " +
      "match the live project and every full replace repeats this until the rollout is retired. " +
      `Immediately after publishing, set ${key} back to ${JSON.stringify(liveValue)}${conditions} in the console.`
    );
  }

  if (!isMonotonicSetting(key)) {
    return null;
  }

  const liveValue = templateParameters(liveTemplate)[key]?.defaultValue?.value;

  return (
    `${key} is only ever increased, and publishing restates ` +
    `"${SETTING_PARAMETERS[key].healthyDefault}" over the live ${JSON.stringify(liveValue)}. ` +
    "The client compares the recovery basis for difference rather than magnitude, so that " +
    "reset is itself a basis change and re-opens every stopped sync series fleet-wide at a " +
    `moment nobody chose. Immediately after publishing, set ${key} back to at least ` +
    `${JSON.stringify(liveValue)} in the console.`
  );
}

/**
 * Every Swift source whose enum raw values are Remote Config parameter keys.
 *
 * Repo-relative and exported so no caller has to remember every catalog. `appFlagKeys` is
 * happy to parse one file, and a check that quietly parses only the flags is indistinguishable
 * from one that passes.
 */
export const APP_PARAMETER_SOURCE_PATHS = Object.freeze([
  "AscendApp/Shared/Services/RemoteConfig/RemoteFeatureFlag.swift",
  "AscendApp/Shared/Services/RemoteConfig/RemoteConfigSetting.swift",
  "AscendApp/Shared/Services/RemoteConfig/RemoteAppVersionParameter.swift",
]);

/** The value type the live backend must declare for one managed parameter. */
export function expectedValueType(key) {
  return SETTING_PARAMETERS[key]?.valueType ?? "BOOLEAN";
}

export function isParameterOff(parameter) {
  return String(parameter?.defaultValue?.value ?? "").trim().toLowerCase() === "false";
}

/**
 * `firebase remoteconfig:get --json` has shipped both a bare template and one wrapped in a
 * `result` envelope. Accept either rather than depending on which the pinned CLI emits.
 *
 * Unwrapping once, here, is what lets every other reader below reach `conditions`,
 * `parameterGroups` and `version` as safely as it reaches `parameters` - a template whose
 * envelope was only stripped for one of those fields would publish an empty condition list
 * over a live one.
 */
export function unwrapTemplate(template) {
  if (template?.parameters !== undefined) {
    return template;
  }
  if (template?.result !== undefined) {
    return template.result;
  }
  return template ?? {};
}

export function templateParameters(template) {
  return unwrapTemplate(template)?.parameters ?? {};
}

export function templateConditions(template) {
  return unwrapTemplate(template)?.conditions ?? [];
}

export function templateParameterGroups(template) {
  return unwrapTemplate(template)?.parameterGroups ?? {};
}

/**
 * The live template's version number, which the backend increments on every publish.
 *
 * This is the only evidence an outside caller has that nothing was published between reading
 * a template and replacing it. Remote Config's publish API is a full replace, and the pinned
 * CLI re-fetches the ETag immediately before its own PUT, so `If-Match` cannot carry a
 * caller's read across that gap - see `publish-new-kill-switches.mjs`. A project that has
 * never been published carries no version at all, which is `null` rather than 0.
 */
export function templateVersionNumber(template) {
  const raw = unwrapTemplate(template)?.version?.versionNumber;
  if (raw === undefined || raw === null || raw === "") {
    return null;
  }
  const parsed = Number(raw);
  return Number.isFinite(parsed) ? parsed : null;
}

/**
 * The automatically published parameters that are currently switched off in the live project -
 * the ones republishing the checked-in template would silently switch back on.
 *
 * A setting stays in scope: the client reads `stringValue` and never inspects `valueType`, so a
 * setting parked at `"false"` is honoured exactly like a switch and must stop an automated
 * republish the same way. Only the captain-only parameters are excluded, because no automated
 * path publishes them at all.
 */
export function findActiveKillSwitches(liveTemplate, localTemplate) {
  const liveParameters = templateParameters(liveTemplate);
  return Object.keys(templateParameters(localTemplate))
    .filter(isAutomaticallyPublishedParameter)
    .filter((key) => !isRolloutParameter(key))
    .filter((key) => isParameterOff(liveParameters[key]))
    .sort();
}

/**
 * The settings the live project holds in a state the checked-in template does not.
 *
 * A setting has no "off" value `isParameterOff` could recognise. It is in use at whatever value an
 * operator moved it to - a version threshold armed to `1.4.0`, a condition scoping that lockout to
 * the builds an incident is about, a sync recovery epoch bumped to 3 - while `templateShapeProblems`
 * pins every checked-in setting to its healthy baseline. So a full replace can only ever write the
 * baseline back over it. The one honest question left is whether the live parameter still matches
 * the value the publish would restate; anything else is a deliberate move, and restating over it
 * silently ends a fleet-wide lockout or closes a re-open window mid-incident.
 *
 * Every setting, not only the captain-only two: the epoch is pinned to `"0"` and is documented as
 * only ever increased, so restating it is not a no-op. The client compares the recovery basis for
 * difference rather than magnitude, so the reset re-opens every stopped sync series fleet-wide -
 * `RemoteConfigSetting.workoutSyncRecoveryEpoch`'s "re-open on the way back down for no stated
 * reason". A monotonic setting also never returns to parity, so this refusal is permanent once it
 * fires; `overrideRecoveryStep` is what makes the way past it safe.
 *
 * Compared structurally and in full, so a lockout scoped through `conditionalValues` counts even
 * when its default is still the baseline - which is the shape the documented App Review guidance
 * tells a captain to arm.
 */
export function findArmedSettings(liveTemplate, localTemplate) {
  const liveParameters = templateParameters(liveTemplate);
  const localParameters = templateParameters(localTemplate);

  return [...Object.keys(SETTING_PARAMETERS), ...Object.keys(ROLLOUT_PARAMETERS)]
    .filter(
      (key) =>
        localParameters[key] !== undefined &&
        liveParameters[key] !== undefined &&
        !isDeepStrictEqual(liveParameters[key], localParameters[key]),
    )
    .sort();
}

/**
 * The Remote Config parameter keys the app actually reads, parsed out of
 * The Remote Config catalog enums. Their raw values ARE the
 * keys, so the Swift sources are the one authority on what the app looks for; deriving them
 * keeps every check honest when a flag or a setting is added.
 *
 * Callers pass both files joined - see `APP_PARAMETER_SOURCE_PATHS`. A caller that reads only
 * the flag enum leaves every setting outside the "a parameter the build reads must exist in
 * the live backend" gate, which is how an operator lever comes to be believed in mid-incident
 * without existing.
 */
export function appFlagKeys(swiftSource) {
  return [...swiftSource.matchAll(/^\s*case\s+\w+\s*=\s*"([a-z0-9_]+)"/gm)]
    .map((match) => match[1])
    .sort();
}

/**
 * Why a live Remote Config template cannot serve the flags this build reads.
 *
 * A flag whose parameter does not exist on the backend is not "off" and is not "on" - it is
 * *unreachable*. The client falls through to `shippedDefault`, the app behaves completely
 * normally, and nobody discovers it until an operator opens the console mid-incident and
 * finds nothing to flip. That silence is the whole failure mode, so this reports on the
 * template's *shape*, never on its values: a switch an operator has deliberately turned off
 * is the mechanism working, and must never be mistaken for a problem.
 *
 * "Unreachable" is wider than "absent". The condition the client actually cares about is
 * `RemoteConfigValue.source == .remote`, which is the single thing
 * `FirebaseRemoteFeatureFlagSource.remoteSourcedValues()` requires before a value counts. A
 * parameter published with "use in-app default", or one carrying only conditional values with
 * no default at all, leaves that source `.static` for a client matching no condition - the
 * key is in the console, looks configured, and still resolves to `shippedDefault`.
 *
 * Parameters the app does not know about are ignored - the backend is allowed to carry keys
 * for other app versions.
 */
export function unpublishedFlagProblems(liveTemplate, appKeys) {
  const liveParameters = templateParameters(liveTemplate);

  return appKeys.flatMap((key) => {
    const parameter = liveParameters[key];

    if (parameter === undefined) {
      return [
        `${key} is missing from the live template - this build's lever is decorative.`,
      ];
    }

    if (parameter.defaultValue?.useInAppDefault === true) {
      return [
        `${key} is published with "use in-app default" - the backend deliberately supplies no ` +
          "value, so the client resolves it from the shipped default and the switch is decorative.",
      ];
    }

    if (parameter.defaultValue?.value === undefined) {
      const only = parameter.conditionalValues ? " only conditional values and" : "";
      return [
        `${key} is published with${only} no default value - a client matching no condition ` +
          "receives nothing from the backend and falls back to the shipped default.",
      ];
    }

    // Not a claim that the current value is inert: the client reads `stringValue` and never
    // inspects `valueType`, so a STRING "false" would in fact be honoured. The template
    // declares the type, and that declaration is what keeps a value the client's strict parser
    // would drop from ever reaching the parameter in the first place. A setting declares its own
    // type - `workout_sync_recovery_epoch` is a NUMBER, and demanding BOOLEAN of it would report
    // a correctly published lever as unreachable.
    const declaredType = expectedValueType(key);
    if (parameter.valueType !== declaredType) {
      return [
        `${key} is published as ${parameter.valueType ?? "an untyped parameter"}, not the ` +
          `${declaredType} the template declares - the console type is what stops a value the ` +
          "client's strict parser would drop from being saved against this parameter.",
      ];
    }

    return [];
  });
}

/**
 * Where the checked-in template and `RemoteFeatureFlag.swift` disagree.
 *
 * Both directions are defects and neither is visible at runtime: a flag the app reads with no
 * parameter behind it is a switch nobody can flip, and a parameter no code reads is a switch
 * that does nothing when someone flips it mid-incident. This is the one thing about a new kill
 * switch that can be checked with no backend at all, which is what makes it the useful
 * assertion on a pull request - the flag is, by definition, not published yet there.
 */
export function flagParityProblems(localTemplate, swiftSource) {
  const appKeys = appFlagKeys(swiftSource);

  if (appKeys.length === 0) {
    return [
      "Parsed no flag keys out of RemoteFeatureFlag.swift. Passing here would mean asserting " +
        "nothing, which is how this class of gap opens in the first place.",
    ];
  }

  const templateKeys = Object.keys(templateParameters(localTemplate)).sort();

  return [
    ...appKeys
      .filter((key) => !templateKeys.includes(key))
      .map(
        (key) =>
          `${key} is read by the app but carries no parameter in remoteconfig.template.json - ` +
          "nothing would ever be published, so the switch could never be flipped.",
      ),
    ...templateKeys
      .filter((key) => !appKeys.includes(key) && !SERVER_ONLY_PARAMETERS.includes(key))
      .map(
        (key) =>
          `${key} is in remoteconfig.template.json but no case in RemoteFeatureFlag.swift ` +
          "reads it - flipping it mid-incident would change nothing.",
      ),
  ];
}

/**
 * Firebase refuses a parameter description longer than this (`DESCRIPTION_EXCEEDS_MAXIMUM_SIZE`)
 * at publish time only: the dry run and the template's own validation both pass it, so a long
 * description surfaced as a failed Deploy Staging publish (run 40143561727, 403 characters).
 */
export const MAX_PARAMETER_DESCRIPTION_LENGTH = 256;

/**
 * Where the checked-in template departs from the shape each kind of parameter must have.
 *
 * The template is the *healthy* state. A kill switch ships on, because a checked-in `false` would
 * publish a project into the disabled state the switch exists to reach deliberately. A setting ships
 * at its baseline, and a rollout ships off, because a checked-in `true` would turn it on for everyone.
 */
export function templateShapeProblems(localTemplate) {
  const parameters = templateParameters(localTemplate);

  if (Object.keys(parameters).length === 0) {
    return ["remoteconfig.template.json declares no parameters."];
  }

  return Object.entries(parameters).flatMap(([key, parameter]) => {
    const problems = [];
    const setting = SETTING_PARAMETERS[key];

    if (setting) {
      if (parameter?.valueType !== setting.valueType) {
        problems.push(
          `${key} is a setting and must be declared ${setting.valueType}, not ` +
            `${parameter?.valueType ?? "untyped"}.`,
        );
      }
      if (parameter?.defaultValue?.value !== setting.healthyDefault) {
        problems.push(
          `${key} must ship at its healthy baseline of "${setting.healthyDefault}" - the ` +
            "checked-in template is the healthy state, so a different value would publish a " +
            "change nobody chose to make.",
        );
      }
    } else {
      if (parameter?.valueType !== "BOOLEAN") {
        problems.push(`${key} must be declared BOOLEAN, not ${parameter?.valueType ?? "untyped"}.`);
      }
      if (isRolloutParameter(key)) {
        if (parameter?.defaultValue?.value !== ROLLOUT_PARAMETERS[key].healthyDefault) {
          problems.push(
            `${key} is a rollout and must ship at "${ROLLOUT_PARAMETERS[key].healthyDefault}" - ` +
              "the checked-in template is the healthy state, and a checked-in true would turn " +
              "the feature on for every climber the moment it is published.",
          );
        }
      } else if (parameter?.defaultValue?.value !== "true") {
        problems.push(
          `${key} must ship on - the checked-in template is the healthy state, and publishing a ` +
            "checked-in false would disable a path nobody chose to disable.",
        );
      }
    }

    if (!(parameter?.description?.length > 0)) {
      problems.push(`${key} needs a description saying what turning it off stops.`);
    } else if (parameter.description.length > MAX_PARAMETER_DESCRIPTION_LENGTH) {
      problems.push(
        `${key} has a ${parameter.description.length}-character description; Firebase refuses ` +
          `anything over ${MAX_PARAMETER_DESCRIPTION_LENGTH} at publish time, after every ` +
          "dry run has passed it.",
      );
    }

    return problems;
  });
}

/**
 * The switches a change adds to, and removes from, the checked-in template.
 *
 * Removals are worth naming on their own: nothing deletes a parameter from a live project, so a
 * switch dropped from this file stays in three consoles until somebody removes it by hand.
 */
export function killSwitchChanges(baseTemplate, currentTemplate) {
  const baseKeys = Object.keys(templateParameters(baseTemplate))
    .filter(isAutomaticallyPublishedParameter)
    .sort();
  const currentKeys = Object.keys(templateParameters(currentTemplate))
    .filter(isAutomaticallyPublishedParameter)
    .sort();

  return {
    added: currentKeys.filter((key) => !baseKeys.includes(key)),
    removed: baseKeys.filter((key) => !currentKeys.includes(key)),
  };
}

/**
 * The captain-only parameters this change adds or removes.
 *
 * Reported apart from `killSwitchChanges` because the two carry opposite instructions, not
 * because one matters less. An added kill switch lands in dev and staging on merge; an added
 * captain-only parameter lands nowhere at all, and the next staging archive refuses until a
 * captain has published it by hand. Suppressing it entirely would leave the reviewer reading
 * "this change adds none" about the one parameter that will stop the build.
 */
export function captainOnlyParameterChanges(baseTemplate, currentTemplate) {
  const captainOnlyKeys = (template) =>
    Object.keys(templateParameters(template))
      .filter((key) => !isAutomaticallyPublishedParameter(key))
      .sort();

  const baseKeys = captainOnlyKeys(baseTemplate);
  const currentKeys = captainOnlyKeys(currentTemplate);

  return {
    added: currentKeys.filter((key) => !baseKeys.includes(key)),
    removed: baseKeys.filter((key) => !currentKeys.includes(key)),
  };
}

/** The fields that make a live parameter differ from the checked-in one in a way worth saying. */
function parameterDrift(key, liveParameter, localParameter) {
  const describe = (value) => (value === undefined ? "nothing" : JSON.stringify(value));
  const drift = [];

  if (liveParameter?.defaultValue?.value !== localParameter?.defaultValue?.value) {
    drift.push(
      `${key}: the live default is ${describe(liveParameter?.defaultValue?.value)}, the ` +
        `checked-in default is ${describe(localParameter?.defaultValue?.value)}.`,
    );
  }
  if (liveParameter?.valueType !== localParameter?.valueType) {
    drift.push(
      `${key}: the live type is ${describe(liveParameter?.valueType)}, the checked-in type is ` +
        `${describe(localParameter?.valueType)}.`,
    );
  }
  if (liveParameter?.description !== localParameter?.description) {
    drift.push(`${key}: the live description differs from the checked-in one.`);
  }

  return drift;
}

/**
 * Every managed key the live template holds inside a parameter group rather than at the top
 * level. `templateParameters` only reads the top level, so such a key looks absent to every
 * check here - and an additive publish would "add" a second copy of a parameter that already
 * exists. Nobody has ever created a group in any Ascend project; if one appears, a human
 * decides what it means rather than an automated publish guessing.
 */
function managedKeysInsideParameterGroups(liveTemplate, managedKeys) {
  return Object.entries(templateParameterGroups(liveTemplate))
    .flatMap(([groupName, group]) =>
      Object.keys(group?.parameters ?? {})
        .filter((key) => managedKeys.includes(key))
        .map((key) => `${key} lives inside the live parameter group "${groupName}"`),
    )
    .sort();
}

/**
 * The live template with the checked-in parameters it has never held added to it.
 *
 * This is the first of the two layers that make an automated publish additive, and it is the
 * one that holds unconditionally: the payload is built from the LIVE template, so an existing
 * parameter - value, type, description and all - is carried across verbatim and a checked-in
 * value is never written over a live one. Conditions and parameter groups come from the live
 * project for the same reason.
 *
 * Kept separate from `additivePublishPlan` so this property can be asserted on its own, in the
 * situation the plan refuses outright: a managed switch that is currently off.
 */
export function additiveMerge(liveTemplate, localTemplate) {
  const liveParameters = templateParameters(liveTemplate);
  const localParameters = templateParameters(localTemplate);
  const missingKeys = Object.keys(localParameters)
    .filter(isAutomaticallyPublishedParameter)
    .filter((key) => liveParameters[key] === undefined)
    .sort();

  return {
    missingKeys,
    mergedTemplate: {
      conditions: structuredClone(templateConditions(liveTemplate)),
      parameterGroups: structuredClone(templateParameterGroups(liveTemplate)),
      parameters: {
        ...structuredClone(liveParameters),
        ...Object.fromEntries(
          missingKeys.map((key) => [key, structuredClone(localParameters[key])]),
        ),
      },
    },
  };
}

/**
 * What an automated, strictly additive publish would do to one project - and every reason it
 * must not run.
 *
 * The first layer is `additiveMerge` above: the payload is built from the live template, so
 * there is no code path that writes a checked-in value over a live one.
 *
 * `refusals` is the second, and it exists because the publish API is a full replace: the
 * payload necessarily restates every live parameter, so a flip that lands between the read and
 * the write would be undone by a payload that was correct when it was built. Rather than race
 * that, an automated run refuses to write anything at all while any managed switch is off. A
 * human with the full picture can still publish by hand.
 */
export function additivePublishPlan(liveTemplate, localTemplate) {
  const liveParameters = templateParameters(liveTemplate);
  const localParameters = templateParameters(localTemplate);
  const managedKeys = Object.keys(localParameters)
    .filter(isAutomaticallyPublishedParameter)
    .sort();

  const {missingKeys, mergedTemplate} = additiveMerge(liveTemplate, localTemplate);
  const activeKillSwitches = findActiveKillSwitches(liveTemplate, localTemplate);
  const groupedKeys = managedKeysInsideParameterGroups(liveTemplate, managedKeys);
  const driftReports = managedKeys
    .filter((key) => liveParameters[key] !== undefined)
    .flatMap((key) => parameterDrift(key, liveParameters[key], localParameters[key]));

  const refusals = [];

  if (groupedKeys.length > 0) {
    refusals.push(
      `The live template nests managed switches in parameter groups (${groupedKeys.join("; ")}). ` +
        "An additive publish cannot tell an existing switch from a missing one there, so it " +
        "reports rather than guesses.",
    );
  }

  if (missingKeys.length > 0 && activeKillSwitches.length > 0) {
    refusals.push(
      `${activeKillSwitches.join(", ")} ${activeKillSwitches.length === 1 ? "is" : "are"} ` +
        "currently OFF. Publishing restates every live parameter, so an automated run will not " +
        "write while a switch is in use - the incident it is stopping outranks a new flag.",
    );
  }

  return {
    managedKeys,
    missingKeys,
    activeKillSwitches,
    driftReports,
    refusals,
    // Withheld rather than merely flagged, so a caller that skips the refusals has nothing to
    // publish instead of something plausible.
    mergedTemplate: refusals.length > 0 ? null : mergedTemplate,
  };
}

/**
 * The managed parameter keys the backend did not store exactly as they were published.
 *
 * Compared structurally, never textually. The REST API serialises a parameter in proto field
 * order - `defaultValue`, `conditionalValues`, `description`, `valueType` - which is not the
 * order the checked-in template writes it, so a key-order-sensitive comparison would report a
 * newly added switch as a failed publish every time and fail the deploy that had just succeeded.
 */
export function publishedParameterMismatches(liveTemplate, publishedTemplate) {
  const liveParameters = templateParameters(liveTemplate);

  return Object.entries(templateParameters(publishedTemplate))
    .filter(([key, parameter]) => !isDeepStrictEqual(liveParameters[key], parameter))
    .map(([key]) => key);
}

/**
 * Why a merged template is not the live template plus exactly the named additions.
 *
 * `additivePublishPlan` is already written to be additive; this proves it of the object that
 * is about to be sent, immediately before sending it. A publisher that trusts its own merge is
 * one refactor away from being a publisher that silently reconciles, and the thing it would
 * overwrite is the only undo a shipped binary has.
 */
export function additiveMergeViolations(liveTemplate, mergedTemplate, addedKeys) {
  if (mergedTemplate === null || mergedTemplate === undefined) {
    return ["There is no merged template to publish."];
  }

  const liveParameters = templateParameters(liveTemplate);
  const mergedParameters = templateParameters(mergedTemplate);
  const violations = [];

  for (const [key, parameter] of Object.entries(liveParameters)) {
    if (!isDeepStrictEqual(mergedParameters[key], parameter)) {
      violations.push(
        `${key} already exists in the project and the merged template would change it. ` +
          "An automated publish may only add.",
      );
    }
  }

  const expectedKeys = [...new Set([...Object.keys(liveParameters), ...addedKeys])].sort();
  const actualKeys = Object.keys(mergedParameters).sort();

  if (!isDeepStrictEqual(actualKeys, expectedKeys)) {
    violations.push(
      `The merged template would publish ${actualKeys.join(", ") || "nothing"} where only ` +
        `${expectedKeys.join(", ") || "nothing"} is accounted for.`,
    );
  }

  for (const key of addedKeys) {
    if (liveParameters[key] !== undefined) {
      violations.push(`${key} was counted as an addition but already exists in the project.`);
    }
  }

  if (!isDeepStrictEqual(mergedTemplate.conditions ?? [], templateConditions(liveTemplate))) {
    violations.push("The merged template would change the project's conditions.");
  }

  if (
    !isDeepStrictEqual(mergedTemplate.parameterGroups ?? {}, templateParameterGroups(liveTemplate))
  ) {
    violations.push("The merged template would change the project's parameter groups.");
  }

  return violations;
}
