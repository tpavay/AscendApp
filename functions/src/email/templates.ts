import {
  getMarketingWebsiteUrl,
  getTransactionalReplyToEmail,
} from "./config";
import {birthdaySubject, cleanFirstName} from "./birthday";
import {escapeHtml} from "./html";
import {floorsNoun, formatFloors} from "../floors";
import type {
  BirthdayEmailPayload,
  EmailJobPayload,
  EmailRenderContext,
  EmptyEmailPayload,
  FeedbackAdminNotifyPayload,
  FirstAscentClaimedPayload,
  FirstClimbCompletedPayload,
  LeaderboardFirstPlacePayload,
  RecapActivePayload,
  RecapCalendarCell,
  RecapDeltaChip,
  RecapEarnedBadge,
  RecapInactivePayload,
  TransactionalEmailRenderResult,
} from "./types";

const BRAND_ACCENT_COLOR = "#86D30A";

interface BrandedEmailContent {
  bodyParagraphs: string[];
  ctaLabel: string;
  ctaUrl?: string;
  eyebrow: string;
  headline: string;
  preheader: string;
  subject: string;
  unsubscribeUrl?: string | null;
  whyReceived: string;
}

/**
 * Checks whether an unknown payload is a plain object.
 * @param {unknown} value - Unknown payload
 * @return {boolean} True when value is object-like
 */
function isPlainObject(value: unknown): value is Record<string, unknown> {
  return Boolean(value) && typeof value === "object" && !Array.isArray(value);
}

/**
 * Normalizes a public HTTPS URL for email CTAs.
 * @param {unknown} value - Raw URL value
 * @return {string | null} Normalized URL or null
 */
function normalizeEmailUrl(value: unknown): string | null {
  if (typeof value !== "string" || value.trim().length === 0) {
    return null;
  }

  try {
    const url = new URL(value.trim());
    if (url.protocol !== "https:") {
      return null;
    }

    url.hash = "";
    return url.toString().replace(/\/+$/, "");
  } catch {
    return null;
  }
}

/**
 * Returns a configured app URL or the marketing site fallback.
 * @param {EmailJobPayload} payload - Stored job payload
 * @return {string} CTA URL
 */
function appUrlFromPayload(payload: EmailJobPayload): string {
  if (isPlainObject(payload)) {
    const configuredUrl = normalizeEmailUrl(payload.appUrl);
    if (configuredUrl) {
      return configuredUrl;
    }
  }

  return getMarketingWebsiteUrl();
}

/**
 * Parses an optional lifecycle template payload.
 * @param {EmailJobPayload} payload - Stored job payload
 * @return {EmptyEmailPayload} Validated optional payload
 */
function parseEmptyEmailPayload(payload: EmailJobPayload): EmptyEmailPayload {
  if (!isPlainObject(payload)) {
    return {};
  }

  const appUrl = normalizeEmailUrl(payload.appUrl);
  return appUrl ? {appUrl} : {};
}

/**
 * Reads a required string from a stored template payload.
 * @param {Record<string, unknown>} payload - Stored job payload
 * @param {string} key - Payload key
 * @param {string} errorCode - Error to throw when invalid
 * @return {string} Trimmed string
 */
function requiredString(
  payload: Record<string, unknown>,
  key: string,
  errorCode: string
): string {
  const value = payload[key];
  if (typeof value !== "string" || value.trim().length === 0) {
    throw new Error(errorCode);
  }

  return value.trim();
}

/**
 * Reads a required HTTPS URL from a stored template payload.
 * @param {Record<string, unknown>} payload - Stored job payload
 * @param {string} key - Payload key
 * @param {string} errorCode - Error to throw when invalid
 * @return {string} Normalized URL
 */
function requiredUrl(
  payload: Record<string, unknown>,
  key: string,
  errorCode: string
): string {
  const value = normalizeEmailUrl(payload[key]);
  if (!value) {
    throw new Error(errorCode);
  }

  return value;
}

/**
 * Reads an optional, non-empty string from a stored template payload.
 * @param {Record<string, unknown>} payload - Stored job payload
 * @param {string} key - Payload key
 * @return {string | undefined} Trimmed string, when present
 */
function optionalString(
  payload: Record<string, unknown>,
  key: string
): string | undefined {
  const value = payload[key];
  return typeof value === "string" && value.trim().length > 0 ?
    value.trim() :
    undefined;
}

/**
 * Reads a required finite number from a stored template payload.
 * @param {Record<string, unknown>} payload - Stored job payload
 * @param {string} key - Payload key
 * @param {string} errorCode - Error to throw when invalid
 * @return {number} The number
 */
function requiredNumber(
  payload: Record<string, unknown>,
  key: string,
  errorCode: string
): number {
  const value = payload[key];
  if (typeof value !== "number" || !Number.isFinite(value)) {
    throw new Error(errorCode);
  }
  return value;
}

/**
 * Reads an optional finite number from a stored template payload.
 * @param {Record<string, unknown>} payload - Stored job payload
 * @param {string} key - Payload key
 * @return {number | undefined} The number, when present
 */
function optionalNumber(
  payload: Record<string, unknown>,
  key: string
): number | undefined {
  const value = payload[key];
  return typeof value === "number" && Number.isFinite(value) ?
    value :
    undefined;
}

/**
 * Reads a string array from a stored template payload, dropping anything
 * that is not a non-empty string rather than rejecting the whole email.
 * @param {Record<string, unknown>} payload - Stored job payload
 * @param {string} key - Payload key
 * @return {string[]} Non-empty trimmed strings
 */
function stringArray(payload: Record<string, unknown>, key: string): string[] {
  const value = payload[key];
  if (!Array.isArray(value)) {
    return [];
  }
  return value
    .filter((entry): entry is string =>
      typeof entry === "string" && entry.trim().length > 0)
    .map((entry) => entry.trim());
}

/**
 * Formats a count with thousands separators for recap copy.
 * @param {number} value - Raw count
 * @return {string} Locale-formatted count
 */
function formatCount(value: number): string {
  return Math.max(0, Math.round(value)).toLocaleString("en-US");
}

/**
 * Picks the noun that agrees with a count as `formatCount` prints it.
 * @param {number} value - Raw count
 * @param {string} singular - Singular noun, pluralized with "s"
 * @return {string} "climb" for one, "climbs" otherwise
 */
function nounFor(value: number, singular: string): string {
  return formatCount(value) === "1" ? singular : `${singular}s`;
}

/**
 * Builds a mailto URL for reply-first lifecycle emails.
 * @param {string} subject Original email subject
 * @return {string} Mailto URL
 */
function replyCtaUrl(subject: string): string {
  const replyTo = getTransactionalReplyToEmail();
  const replySubject = encodeURIComponent(`Re: ${subject}`);
  return `mailto:${replyTo}?subject=${replySubject}`;
}

/**
 * Renders the shared customer-facing transactional email layout.
 * @param {BrandedEmailContent} content - Template content
 * @return {TransactionalEmailRenderResult} Rendered email
 */
function renderBrandedEmail(
  content: BrandedEmailContent
): TransactionalEmailRenderResult {
  const websiteUrl = getMarketingWebsiteUrl();
  const iconUrl = `${websiteUrl}/images/ascend-a-icon.png`;
  const privacyPolicyUrl = `${websiteUrl}/privacy`;
  const escapedIconUrl = escapeHtml(iconUrl);
  const escapedPrivacyPolicyUrl = escapeHtml(privacyPolicyUrl);
  const ctaUrl = content.ctaUrl ?? replyCtaUrl(content.subject);
  const escapedCtaUrl = escapeHtml(ctaUrl);
  const unsubscribeUrl = content.unsubscribeUrl ?? null;
  const escapedBody = content.bodyParagraphs.map((paragraph) =>
    escapeHtml(paragraph)
  );

  const text = [
    content.preheader,
    "",
    content.headline,
    "",
    ...content.bodyParagraphs.flatMap((paragraph) => [paragraph, ""]),
    `${content.ctaLabel}: ${ctaUrl}`,
    "",
    content.whyReceived,
    `Privacy Policy: ${privacyPolicyUrl}`,
    ...(unsubscribeUrl ? [`Unsubscribe: ${unsubscribeUrl}`] : []),
  ].join("\n");

  const bodyHtml = escapedBody.map((paragraph) => [
    "<p style=\"margin:0 0 18px;font-size:17px;line-height:1.65;color:#4b5563;max-width:500px;\">",
    paragraph,
    "</p>",
  ].join("")).join("");

  const footerLinksHtml = [
    "<a href=\"",
    escapedPrivacyPolicyUrl,
    "\" style=\"color:#6b7280;text-decoration:underline;\">Privacy Policy</a>",
    ...(unsubscribeUrl ? [
      "<span style=\"color:#9ca3af;\"> &middot; </span><a href=\"",
      escapeHtml(unsubscribeUrl),
      "\" style=\"color:#6b7280;text-decoration:underline;\">Unsubscribe</a>",
    ] : []),
  ].join("");

  const ctaHtml = [
    "<a href=\"",
    escapedCtaUrl,
    "\" style=\"display:inline-block;padding:18px 24px;border-radius:16px;background:",
    BRAND_ACCENT_COLOR,
    ";color:#111111;font-size:16px;line-height:1;font-weight:800;",
    "text-decoration:none;text-transform:uppercase;letter-spacing:0.04em;\">",
    escapeHtml(content.ctaLabel),
    "</a>",
  ].join("");

  return {
    subject: content.subject,
    text,
    html: [
      "<!doctype html>",
      "<html lang=\"en\" xmlns=\"http://www.w3.org/1999/xhtml\"><body style=\"margin:0;padding:0;background:#f4f2eb;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Arial,sans-serif;color:#111111;\">",
      "<div style=\"display:none;max-height:0;overflow:hidden;opacity:0;color:transparent;\">",
      escapeHtml(content.preheader),
      "</div>",
      "<table role=\"presentation\" width=\"100%\" cellspacing=\"0\" cellpadding=\"0\" border=\"0\" style=\"background:#f4f2eb;padding:24px 12px;\"><tr><td align=\"center\">",
      "<table role=\"presentation\" width=\"100%\" cellspacing=\"0\" cellpadding=\"0\" border=\"0\" style=\"max-width:620px;background:#ffffff;border:1px solid rgba(17,17,17,0.08);border-radius:28px;overflow:hidden;\">",
      "<tr><td style=\"background:#111111;padding:24px 30px;\"><table role=\"presentation\" cellspacing=\"0\" cellpadding=\"0\" border=\"0\"><tr><td valign=\"middle\" style=\"padding-right:12px;\"><img src=\"",
      escapedIconUrl,
      "\" width=\"38\" height=\"38\" alt=\"Ascend icon\" style=\"display:block;width:38px;height:38px;border:0;border-radius:9px;\" /></td><td valign=\"middle\" style=\"font-size:15px;line-height:1;color:#ffffff;font-weight:800;letter-spacing:0.08em;text-transform:uppercase;\">Ascend</td></tr></table></td></tr>",
      "<tr><td style=\"padding:36px 30px 26px;\">",
      "<p style=\"margin:0 0 16px;font-size:12px;line-height:1.3;color:",
      BRAND_ACCENT_COLOR,
      ";font-weight:700;letter-spacing:0.22em;text-transform:uppercase;\">",
      escapeHtml(content.eyebrow),
      "</p>",
      "<h1 style=\"margin:0 0 20px;font-size:42px;line-height:1.02;font-weight:900;letter-spacing:-0.03em;color:#111111;\">",
      escapeHtml(content.headline),
      "</h1>",
      bodyHtml,
      "<div style=\"padding-top:10px;text-align:center;\">",
      ctaHtml,
      "</div></td></tr>",
      "<tr><td style=\"padding:0 30px 34px;\"><div style=\"border-top:1px solid rgba(17,17,17,0.08);padding-top:22px;text-align:center;\"><p style=\"margin:0 0 10px;font-size:13px;line-height:1.6;color:#9ca3af;\">",
      escapeHtml(content.whyReceived),
      "</p><p style=\"margin:0 0 10px;font-size:13px;line-height:1.6;color:#9ca3af;\">Need help? Reply to this email.</p><p style=\"margin:0;font-size:13px;line-height:1.6;\">",
      footerLinksHtml,
      "</p></div></td></tr>",
      "</table></td></tr></table></body></html>",
    ].join(""),
  };
}

// =============================================================================
// App-Triggered Customer Templates
// =============================================================================

/**
 * Renders the positive rating follow-up email.
 * @param {EmptyEmailPayload} payload - Optional template payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderRatingPositiveFollowupEmail(
  payload: EmptyEmailPayload = {},
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  void payload;

  return renderBrandedEmail({
    unsubscribeUrl: context.unsubscribeUrl,
    subject: "Thanks for climbing with Ascend",
    preheader: "Your feedback helps shape what we build next.",
    eyebrow: "Founder Note",
    headline: "KEEP PUSHING ASCEND.",
    bodyParagraphs: [
      "Tyler here. Thanks for climbing with Ascend.",
      [
        "If Ascend is making your stair-stepper work more competitive,",
        "reply with what you want next. More climbs, harder goals,",
        "better routines, leaderboard filters - I read every reply.",
      ].join(" "),
    ],
    ctaLabel: "Reply with feedback",
    whyReceived: [
      "You received this because you answered yes to Ascend's",
      "in-app enjoyment prompt.",
    ].join(" "),
  });
}

/**
 * Validates and renders the positive rating follow-up email.
 * @param {EmailJobPayload} payload - Stored job payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderRatingPositiveFollowupEmailFromPayload(
  payload: EmailJobPayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderRatingPositiveFollowupEmail(
    parseEmptyEmailPayload(payload),
    context
  );
}

/**
 * Renders the negative rating feedback email.
 * @param {EmptyEmailPayload} payload - Optional template payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderRatingNegativeFeedbackEmail(
  payload: EmptyEmailPayload = {},
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  void payload;

  return renderBrandedEmail({
    unsubscribeUrl: context.unsubscribeUrl,
    subject: "Tell me what missed",
    preheader: "One reply helps make Ascend better.",
    eyebrow: "Founder Note",
    headline: "TELL ME WHAT MISSED.",
    bodyParagraphs: [
      "Tyler here. Ascend missed for you, and I want to know where.",
      [
        "Reply with the part that felt off: climb tracking, leaderboards,",
        "routines, onboarding, paywall, design, or anything else.",
        "Short is fine.",
      ].join(" "),
    ],
    ctaLabel: "Reply with what missed",
    whyReceived: [
      "You received this because you answered no to Ascend's",
      "in-app enjoyment prompt.",
    ].join(" "),
  });
}

/**
 * Validates and renders the negative rating feedback email.
 * @param {EmailJobPayload} payload - Stored job payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderRatingNegativeFeedbackEmailFromPayload(
  payload: EmailJobPayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderRatingNegativeFeedbackEmail(
    parseEmptyEmailPayload(payload),
    context
  );
}

/**
 * Renders the onboarding abandonment email before paywall.
 * @param {EmptyEmailPayload} payload - Optional template payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderOnboardingAbandonedBeforePaywallEmail(
  payload: EmptyEmailPayload = {},
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  const appUrl = appUrlFromPayload(payload);

  return renderBrandedEmail({
    unsubscribeUrl: context.unsubscribeUrl,
    subject: "Your first climb is waiting",
    preheader: "Pick a landmark. Put your steps on the board.",
    eyebrow: "First Climb",
    headline: "PICK THE CLIMB.",
    bodyParagraphs: [
      "You started Ascend but did not pick your first climb.",
      "Choose a landmark, start stepping, and put a real result on the board.",
    ],
    ctaLabel: "Start your first climb",
    ctaUrl: appUrl,
    whyReceived: [
      "You received this because onboarding started and your first",
      "Ascend climb is still unfinished.",
    ].join(" "),
  });
}

/**
 * Validates and renders the onboarding abandonment email before paywall.
 * @param {EmailJobPayload} payload - Stored job payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderOnboardingAbandonedBeforePaywallEmailFromPayload(
  payload: EmailJobPayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderOnboardingAbandonedBeforePaywallEmail(
    parseEmptyEmailPayload(payload),
    context
  );
}

/**
 * Renders the onboarding abandonment email after paywall.
 * @param {EmptyEmailPayload} payload - Optional template payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderOnboardingAbandonedAfterPaywallEmail(
  payload: EmptyEmailPayload = {},
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  const appUrl = appUrlFromPayload(payload);

  return renderBrandedEmail({
    unsubscribeUrl: context.unsubscribeUrl,
    subject: "Every climb ranked",
    preheader: [
      "Leaderboards, First Ascents, and stair-stepper records",
      "live inside Ascend.",
    ].join(" "),
    eyebrow: "Ranked Climbs",
    headline: "EVERY CLIMB RANKED.",
    bodyParagraphs: [
      [
        "Ascend turns stair-stepper sessions into climbs, ranks,",
        "and permanent records.",
      ].join(" "),
      "Start with one landmark. Take your rank from there.",
    ],
    ctaLabel: "Start climbing",
    ctaUrl: appUrl,
    whyReceived: [
      "You received this because you reached Ascend onboarding but",
      "have not finished the first-climb setup.",
    ].join(" "),
  });
}

/**
 * Validates and renders the onboarding abandonment email after paywall.
 * @param {EmailJobPayload} payload - Stored job payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderOnboardingAbandonedAfterPaywallEmailFromPayload(
  payload: EmailJobPayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderOnboardingAbandonedAfterPaywallEmail(
    parseEmptyEmailPayload(payload),
    context
  );
}

/**
 * Parses the first climb completed template payload.
 * @param {EmailJobPayload} payload - Stored job payload
 * @return {FirstClimbCompletedPayload} Validated payload
 */
function parseFirstClimbCompletedPayload(
  payload: EmailJobPayload
): FirstClimbCompletedPayload {
  if (!isPlainObject(payload)) {
    throw new Error("invalid_first_climb_completed_payload");
  }

  const climbName = typeof payload.climbName === "string" ?
    payload.climbName.trim() :
    "";

  return {
    climbName: climbName.length > 0 ? climbName : undefined,
    resultUrl: requiredUrl(
      payload,
      "resultUrl",
      "invalid_first_climb_completed_payload"
    ),
  };
}

/**
 * Renders the first climb completed email.
 * @param {FirstClimbCompletedPayload} payload - Template payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderFirstClimbCompletedEmail(
  payload: FirstClimbCompletedPayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  const resultLine = payload.climbName ?
    `Your first Ascend climb, ${payload.climbName}, is logged.` :
    "Your first Ascend climb is logged.";

  return renderBrandedEmail({
    unsubscribeUrl: context.unsubscribeUrl,
    subject: "First climb logged",
    preheader: "Your stair-stepper work is on the board.",
    eyebrow: "First Result",
    headline: "FIRST CLIMB LOGGED.",
    bodyParagraphs: [
      resultLine,
      "Now you have a rank to beat, a history to build, and a board to climb.",
    ],
    ctaLabel: "View your result",
    ctaUrl: payload.resultUrl,
    whyReceived: [
      "You received this because your first eligible Ascend Live Climb",
      "was completed.",
    ].join(" "),
  });
}

/**
 * Validates and renders the first climb completed email.
 * @param {EmailJobPayload} payload - Stored job payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderFirstClimbCompletedEmailFromPayload(
  payload: EmailJobPayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderFirstClimbCompletedEmail(
    parseFirstClimbCompletedPayload(payload),
    context
  );
}

/**
 * Parses the First Ascent claimed template payload.
 * @param {EmailJobPayload} payload - Stored job payload
 * @return {FirstAscentClaimedPayload} Validated payload
 */
function parseFirstAscentClaimedPayload(
  payload: EmailJobPayload
): FirstAscentClaimedPayload {
  if (!isPlainObject(payload)) {
    throw new Error("invalid_first_ascent_claimed_payload");
  }

  return {
    climbName: requiredString(
      payload,
      "climbName",
      "invalid_first_ascent_claimed_payload"
    ),
    climbUrl: requiredUrl(
      payload,
      "climbUrl",
      "invalid_first_ascent_claimed_payload"
    ),
  };
}

/**
 * Renders the First Ascent claimed email.
 * @param {FirstAscentClaimedPayload} payload - Template payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderFirstAscentClaimedEmail(
  payload: FirstAscentClaimedPayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderBrandedEmail({
    unsubscribeUrl: context.unsubscribeUrl,
    subject: "You claimed it first",
    preheader: "That First Ascent is yours.",
    eyebrow: "First Ascent",
    headline: "YOU CLAIMED IT FIRST.",
    bodyParagraphs: [
      `You were first up ${payload.climbName}.`,
      [
        "That First Ascent stays on the climb.",
        "Keep climbing before the board fills in behind you.",
      ].join(" "),
    ],
    ctaLabel: "View the climb",
    ctaUrl: payload.climbUrl,
    whyReceived: [
      "You received this because Ascend confirmed you were the first",
      "valid finisher on this climb.",
    ].join(" "),
  });
}

/**
 * Validates and renders the First Ascent claimed email.
 * @param {EmailJobPayload} payload - Stored job payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderFirstAscentClaimedEmailFromPayload(
  payload: EmailJobPayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderFirstAscentClaimedEmail(
    parseFirstAscentClaimedPayload(payload),
    context
  );
}

/**
 * Parses the leaderboard first place template payload.
 * @param {EmailJobPayload} payload - Stored job payload
 * @return {LeaderboardFirstPlacePayload} Validated payload
 */
function parseLeaderboardFirstPlacePayload(
  payload: EmailJobPayload
): LeaderboardFirstPlacePayload {
  if (!isPlainObject(payload)) {
    throw new Error("invalid_leaderboard_first_place_payload");
  }

  return {
    leaderboardName: requiredString(
      payload,
      "leaderboardName",
      "invalid_leaderboard_first_place_payload"
    ),
    leaderboardUrl: requiredUrl(
      payload,
      "leaderboardUrl",
      "invalid_leaderboard_first_place_payload"
    ),
  };
}

/**
 * Renders the leaderboard first place email.
 * @param {LeaderboardFirstPlacePayload} payload - Template payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderLeaderboardFirstPlaceEmail(
  payload: LeaderboardFirstPlacePayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderBrandedEmail({
    unsubscribeUrl: context.unsubscribeUrl,
    subject: "You own the board",
    preheader: "You moved into #1.",
    eyebrow: "Leaderboard",
    headline: "YOU OWN THE BOARD.",
    bodyParagraphs: [
      `You moved into #1 on ${payload.leaderboardName}.`,
      "The board is yours until someone climbs past you. Defend it.",
    ],
    ctaLabel: "View leaderboard",
    ctaUrl: payload.leaderboardUrl,
    whyReceived: [
      "You received this because Ascend confirmed you reached #1",
      "on this leaderboard.",
    ].join(" "),
  });
}

/**
 * Validates and renders the leaderboard first place email.
 * @param {EmailJobPayload} payload - Stored job payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderLeaderboardFirstPlaceEmailFromPayload(
  payload: EmailJobPayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderLeaderboardFirstPlaceEmail(
    parseLeaderboardFirstPlacePayload(payload),
    context
  );
}

// =============================================================================
// Weekly / Monthly Recap
//
// Bespoke dark-themed layout (captain, 2026-09-24, Wispr-Flow-inspired
// structure in Ascend's own brand - dark, green accent, no borrowed colors,
// mascot, or copy). Does not use renderBrandedEmail's light card layout: a
// bold editorial hero leading with rank + percentile, an optional row of
// earned achievement badges, stat cards with green "up only" delta chips,
// and a per-day activity calendar heatmap. Copy is past tense throughout
// ("last week" / "last month") since every send lands after the period it
// describes has closed.
//
// Round 4 (2026-09-24, captain review of the rendered emails): the base
// background is true black (`ThemedBackground`'s own `Color.black`, not an
// off-black), and every surface color is derived from ONE source - white at
// the app's own opacity scale for text/borders/card fills, the brand accent
// at reduced opacity for the calendar's "active" heat step - rather than
// scattered one-off hex values, matching AscendApp/Shared/Managers's
// documented dark theming tokens. Podium ranks (1-3) use the gold medal
// token for the hero box, reserved for exactly this "rank-prestige moment"
// per the design system - every other rank keeps the green accent.
// =============================================================================

const RECAP_BG = "#000000";
const RECAP_CARD_BG = "rgba(255,255,255,0.05)";
const RECAP_BORDER = "rgba(255,255,255,0.10)";
const RECAP_ACCENT_BORDER = "rgba(134,211,10,0.35)";
const RECAP_TEXT = "#ffffff";
const RECAP_TEXT_MUTED = "rgba(255,255,255,0.6)";
const RECAP_CHIP_BG = "rgba(134,211,10,0.16)";
const RECAP_CAL_NONE = "rgba(255,255,255,0.05)";
const RECAP_CAL_ACTIVE = "rgba(134,211,10,0.35)";
const RECAP_ON_ACCENT_TEXT = "#0c0e10";
const RECAP_GOLD = "#D4AF37";
const RECAP_GOLD_BG = "rgba(212,175,55,0.10)";
const RECAP_GOLD_BORDER = "rgba(212,175,55,0.45)";
const RECAP_CARD_SHADOW = "0 1px 3px rgba(0,0,0,0.55)," +
  "inset 0 1px 0 rgba(255,255,255,0.05)";
// The card's side padding. Every recap and birthday row uses it, and the
// tile and badge widths a narrow phone is left with depend on it: at 320
// points the content column is 254 wide.
const RECAP_SIDE_PADDING = 20;
// The space between two tiles or badge cards, across and down.
const RECAP_GUTTER = 12;

interface RecapCadenceCopy {
  ctaLabel: string;
  eyebrow: string;
  gapNoun: string;
  headlineAccent: string;
  headlineLead: string;
  periodNoun: string;
  reviewHeading: string;
  subject: string;
  subjectInactive: string;
  whyReceivedActive: string;
  whyReceivedInactive: string;
}

const WEEKLY_RECAP_COPY: RecapCadenceCopy = {
  ctaLabel: "Open Ascend",
  eyebrow: "Weekly Recap",
  gapNoun: "week",
  headlineAccent: "ON THE STAIR STEPPER.",
  headlineLead: "YOUR WEEK",
  periodNoun: "last week",
  reviewHeading: "Your week in review",
  subject: "Your week on the stair stepper",
  subjectInactive: "We missed you",
  whyReceivedActive: "You received this because Ascend sends climbers a " +
    "weekly recap of their climbs.",
  whyReceivedInactive: "You received this because a week passed with no " +
    "Ascend climbs on your account.",
};

const MONTHLY_RECAP_COPY: RecapCadenceCopy = {
  ctaLabel: "Open Ascend",
  eyebrow: "Monthly Recap",
  gapNoun: "month",
  headlineAccent: "ON THE STAIR STEPPER.",
  headlineLead: "YOUR MONTH",
  periodNoun: "last month",
  reviewHeading: "Your month in review",
  subject: "Your month on the stair stepper",
  subjectInactive: "We missed you",
  whyReceivedActive: "You received this because Ascend sends climbers a " +
    "monthly recap of their climbs.",
  whyReceivedInactive: "You received this because a month passed with no " +
    "Ascend climbs on your account.",
};

/**
 * Parses a recap payload shared by an active climber's weekly or monthly
 * email.
 * @param {EmailJobPayload} payload - Stored job payload
 * @param {string} errorCode - Error to throw when invalid
 * @return {RecapActivePayload} Validated payload
 */
function parseRecapActivePayload(
  payload: EmailJobPayload,
  errorCode: string
): RecapActivePayload {
  if (!isPlainObject(payload)) {
    throw new Error(errorCode);
  }

  return {
    calendar: calendarArray(payload.calendar),
    climbsCompleted: requiredNumber(payload, "climbsCompleted", errorCode),
    climbsDelta: parseDeltaChip(payload.climbsDelta),
    ctaUrl: requiredUrl(payload, "ctaUrl", errorCode),
    currentStreakWeeks: optionalNumber(payload, "currentStreakWeeks"),
    earnedBadges: earnedBadgeArray(payload.earnedBadges),
    fieldSize: optionalNumber(payload, "fieldSize"),
    floorsDelta: parseDeltaChip(payload.floorsDelta),
    landmarksFinished: stringArray(payload, "landmarksFinished"),
    percentileBand: optionalString(payload, "percentileBand"),
    periodLabel: requiredString(payload, "periodLabel", errorCode),
    rank: optionalNumber(payload, "rank"),
    stepsDelta: parseDeltaChip(payload.stepsDelta),
    totalFloors: requiredNumber(payload, "totalFloors", errorCode),
    totalSteps: requiredNumber(payload, "totalSteps", errorCode),
  };
}

/**
 * Parses a recap payload shared by a zero-activity climber's re-engagement
 * email.
 * @param {EmailJobPayload} payload - Stored job payload
 * @param {string} errorCode - Error to throw when invalid
 * @return {RecapInactivePayload} Validated payload
 */
function parseRecapInactivePayload(
  payload: EmailJobPayload,
  errorCode: string
): RecapInactivePayload {
  if (!isPlainObject(payload)) {
    throw new Error(errorCode);
  }

  return {
    ctaUrl: requiredUrl(payload, "ctaUrl", errorCode),
    earnedBadges: earnedBadgeArray(payload.earnedBadges),
    firstAscents: stringArray(payload, "firstAscents"),
    gapCount: requiredNumber(payload, "gapCount", errorCode),
    periodLabel: requiredString(payload, "periodLabel", errorCode),
    suggestedClimbName: optionalString(payload, "suggestedClimbName"),
  };
}

/**
 * Parses a stored delta chip, dropping anything that does not carry every
 * field an "up" chip needs.
 * @param {unknown} value - Raw stored field
 * @return {RecapDeltaChip | undefined} The chip, when it parses
 */
function parseDeltaChip(value: unknown): RecapDeltaChip | undefined {
  if (!isPlainObject(value) || value.direction !== "up") {
    return undefined;
  }
  const label = typeof value.label === "string" ? value.label : "";
  const chipValue = typeof value.value === "string" ? value.value : "";
  return label && chipValue ? {direction: "up", label, value: chipValue} : undefined;
}

/**
 * Parses a stored calendar cell array, dropping anything malformed rather
 * than failing the whole render.
 * @param {unknown} value - Raw stored field
 * @return {RecapCalendarCell[]} Parsed calendar cells
 */
function calendarArray(value: unknown): RecapCalendarCell[] {
  if (!Array.isArray(value)) {
    return [];
  }
  const cells: RecapCalendarCell[] = [];
  for (const entry of value) {
    if (!isPlainObject(entry)) {
      continue;
    }
    const level = entry.level;
    if (level !== "blank" && level !== "none" && level !== "active" &&
      level !== "peak") {
      continue;
    }
    const dayOfMonth = typeof entry.dayOfMonth === "number" ?
      entry.dayOfMonth :
      null;
    cells.push({dayOfMonth, level});
  }
  return cells;
}

/**
 * Parses a stored earned-badge array, dropping anything that does not carry
 * a recognized badge id and a non-empty label.
 * @param {unknown} value - Raw stored field
 * @return {RecapEarnedBadge[]} Parsed badges
 */
function earnedBadgeArray(value: unknown): RecapEarnedBadge[] {
  if (!Array.isArray(value)) {
    return [];
  }
  const badges: RecapEarnedBadge[] = [];
  for (const entry of value) {
    if (!isPlainObject(entry)) {
      continue;
    }
    const id = entry.id;
    if (id !== "top10" && id !== "top100" && id !== "first-ascent") {
      continue;
    }
    const label = typeof entry.label === "string" ? entry.label : "";
    if (!label) {
      continue;
    }
    const detail = typeof entry.detail === "string" ? entry.detail : undefined;
    badges.push({detail, id, label});
  }
  return badges;
}

// The height every stat tile in a grid is given, in pixels of content. It is
// a floor, not a clamp, set to the tallest tile a phone produces so no tile
// has to outgrow it and both rows of the grid stay the same size: a caption
// wrapped onto two lines, and - in a grid that shows any delta chip - the
// two-line chip under it. Measured on the rendered template at 320 and 375
// points wide.
const RECAP_STAT_TILE_HEIGHT = 76;
const RECAP_STAT_TILE_HEIGHT_WITH_CHIPS = 124;
const RECAP_STAT_TILE_SIDE_PADDING = 12;
const RECAP_STAT_VALUE_LINE_HEIGHT = 34;

/**
 * Picks the headline size for a stat grid from its longest value, so a long
 * number stays inside its tile on a 320 point screen, where a tile leaves it
 * 95 points. Mail clients cannot be trusted to size text from the viewport,
 * and one size per grid keeps the four numbers matched.
 * @param {string[]} values - The grid's headline values as printed
 * @return {number} Font size in pixels
 */
function statValueFontSize(values: string[]): number {
  const longest = Math.max(...values.map((value) => value.length));
  if (longest <= 5) {
    return 30;
  }
  if (longest === 6) {
    return 26;
  }
  return longest === 7 ? 23 : 18;
}

/**
 * Renders one stat tile as a table cell.
 *
 * The tile is the cell itself, not a box inside one. Cells in a table row
 * share a height in every mail client, while a box inside a cell is only as
 * tall as its own text: with the box, "climbs completed" wrapping onto two
 * lines on a phone left that tile taller than the "week streak" tile beside
 * it (the weekly recap of 2026-10-05).
 * @param {string} value - Big headline number
 * @param {string} label - Caption below the number
 * @param {RecapDeltaChip | undefined} chip - Optional green delta chip
 * @param {number} height - The grid's shared tile height
 * @param {number} valueSize - The grid's shared headline font size
 * @return {string} Tile cell HTML
 */
function renderStatTileCellHtml(
  value: string,
  label: string,
  chip: RecapDeltaChip | undefined,
  height: number,
  valueSize: number
): string {
  // The chip is two lines at every width, the number over the comparison, so
  // a narrow tile never breaks it anywhere else.
  const chipHtml = chip ? [
    "<span style=\"display:inline-block;margin-top:10px;padding:4px 7px;",
    `border-radius:8px;background:${RECAP_CHIP_BG};color:`,
    `${BRAND_ACCENT_COLOR};font-size:11px;line-height:1.4;`,
    "font-weight:700;white-space:nowrap;\">",
    `▲ ${escapeHtml(chip.value)}<br>${escapeHtml(chip.label)}</span>`,
  ].join("") : "";

  return [
    `<td width="50%" height="${height}" valign="top" `,
    `style="width:50%;height:${height}px;`,
    `vertical-align:top;border:1px solid ${RECAP_BORDER};`,
    "border-radius:16px;",
    `padding:18px ${RECAP_STAT_TILE_SIDE_PADDING}px;`,
    `background:${RECAP_CARD_BG};box-shadow:${RECAP_CARD_SHADOW};">`,
    `<p style="margin:0;font-size:${valueSize}px;font-weight:800;`,
    `color:${RECAP_TEXT};line-height:${RECAP_STAT_VALUE_LINE_HEIGHT}px;`,
    `letter-spacing:-0.01em;">${escapeHtml(value)}</p>`,
    "<p style=\"margin:6px 0 0;font-size:13px;line-height:1.3;color:",
    `${RECAP_TEXT_MUTED};">${escapeHtml(label)}</p>`,
    chipHtml,
    "</td>",
  ].join("");
}

/**
 * Wraps rows of two side-by-side cards in the table both the stat grid and
 * the badge row use. Fixed layout keeps the columns the same width whatever
 * they hold, where automatic layout widens the column with the longer text
 * and, on a narrow phone, the whole email with it.
 * @param {string} rowsHtml - `<tr>` rows
 * @return {string} Table HTML
 */
function renderRecapCardTableHtml(rowsHtml: string): string {
  return [
    "<table role=\"presentation\" width=\"100%\" cellspacing=\"0\" ",
    "cellpadding=\"0\" border=\"0\" style=\"border-collapse:separate;",
    "table-layout:fixed;\">",
    rowsHtml,
    "</table>",
  ].join("");
}

/**
 * Renders the cell that separates two cards in a row. Gutters are their own
 * cells, so the cards' outer edges stay flush with the boxes above and below.
 * @return {string} Gutter cell HTML
 */
function renderRecapGutterCellHtml(): string {
  return `<td width="${RECAP_GUTTER}" style="width:${RECAP_GUTTER}px;` +
    "font-size:0;line-height:0;\">&nbsp;</td>";
}

/**
 * Renders the 2x2 stat tile grid as an email-safe table.
 * @param {Array<[string, string, RecapDeltaChip | undefined]>} cards -
 *   Exactly four (value, label, chip) tuples
 * @return {string} Grid HTML
 */
function renderStatGridHtml(
  cards: Array<[string, string, RecapDeltaChip | undefined]>
): string {
  const height = cards.some((card) => card[2] !== undefined) ?
    RECAP_STAT_TILE_HEIGHT_WITH_CHIPS :
    RECAP_STAT_TILE_HEIGHT;
  const valueSize = statValueFontSize(cards.map((card) => card[0]));
  const gutterRow = `<tr><td colspan="3" height="${RECAP_GUTTER}" ` +
    `style="height:${RECAP_GUTTER}px;font-size:0;line-height:0;">` +
    "&nbsp;</td></tr>";
  const row = (
    left: [string, string, RecapDeltaChip | undefined],
    right: [string, string, RecapDeltaChip | undefined]
  ): string => [
    "<tr>",
    renderStatTileCellHtml(left[0], left[1], left[2], height, valueSize),
    renderRecapGutterCellHtml(),
    renderStatTileCellHtml(right[0], right[1], right[2], height, valueSize),
    "</tr>",
  ].join("");

  return renderRecapCardTableHtml([
    row(cards[0], cards[1]),
    gutterRow,
    row(cards[2], cards[3]),
  ].join(""));
}

/**
 * Renders one calendar day cell.
 * @param {RecapCalendarCell} cell - Cell to render
 * @return {string} Cell HTML
 */
function renderCalendarCellHtml(cell: RecapCalendarCell): string {
  if (cell.level === "blank") {
    return "<td style=\"padding:4px;\"></td>";
  }
  const background = cell.level === "peak" ?
    BRAND_ACCENT_COLOR :
    cell.level === "active" ? RECAP_CAL_ACTIVE : RECAP_CAL_NONE;
  const border = cell.level === "peak" ?
    "1px solid transparent" :
    `1px solid ${RECAP_BORDER}`;
  const textColor = cell.level === "peak" ? RECAP_ON_ACCENT_TEXT : RECAP_TEXT;
  return [
    "<td style=\"padding:4px;\"><div style=\"background:",
    background,
    ";border:",
    border,
    ";border-radius:10px;padding:10px 0;text-align:center;font-size:12px;",
    "font-weight:700;color:",
    textColor,
    ";\">",
    String(cell.dayOfMonth ?? ""),
    "</div></td>",
  ].join("");
}

/**
 * Renders the activity calendar heatmap table plus its legend.
 * @param {RecapCalendarCell[]} cells - Calendar cells, Monday-aligned
 * @return {string} Calendar HTML, or an empty string with no cells
 */
function renderCalendarHtml(cells: RecapCalendarCell[]): string {
  if (cells.length === 0) {
    return "";
  }

  const weekdayHeader = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"]
    .map((day) => "<td style=\"padding:0 3px 8px;text-align:center;" +
      `font-size:11px;font-weight:700;color:${RECAP_TEXT_MUTED};">` +
      `${day}</td>`)
    .join("");

  const weekRows: string[] = [];
  for (let i = 0; i < cells.length; i += 7) {
    const week = cells.slice(i, i + 7).map(renderCalendarCellHtml).join("");
    weekRows.push(`<tr>${week}</tr>`);
  }

  const legendSwatch = (color: string, label: string): string => [
    "<span style=\"display:inline-block;width:10px;height:10px;",
    `border-radius:3px;background:${color};border:1px solid `,
    `${RECAP_BORDER};margin-right:6px;vertical-align:middle;"></span>`,
    `<span style="font-size:12px;color:${RECAP_TEXT_MUTED};`,
    "margin-right:16px;vertical-align:middle;\">",
    label,
    "</span>",
  ].join("");

  return [
    "<table role=\"presentation\" width=\"100%\" cellspacing=\"0\" ",
    // Fixed layout keeps all seven days one width, whatever their numbers.
    "cellpadding=\"0\" border=\"0\" style=\"table-layout:fixed;\"><tr>",
    weekdayHeader,
    "</tr>",
    weekRows.join(""),
    "</table>",
    "<p style=\"margin:14px 0 0;\">",
    legendSwatch(BRAND_ACCENT_COLOR, "Peak day"),
    legendSwatch(RECAP_CAL_ACTIVE, "Active"),
    legendSwatch(RECAP_CAL_NONE, "No activity"),
    "</p>",
  ].join("");
}

/**
 * Renders the hero's lead metric (round 3): the climber's concrete rank AND
 * percentile shown together, whenever the field is large enough for a rank
 * to mean anything. The rank is always stated exactly; the percentile band
 * is an optional badge alongside it, since not every rank reaches one.
 *
 * A podium finish (rank 1-3) uses the gold medal token instead of the green
 * accent - the design system reserves gold for exactly this "rank-prestige
 * moment", applied sparingly and never as a primary surface color.
 * @param {number | undefined} rank - This climber's rank in the closed
 *   period
 * @param {number | undefined} fieldSize - Total climbers ranked
 * @param {string | undefined} band - Percentile band ("Top N%"), if earned
 * @return {string} Callout HTML, or an empty string with no rankable field
 */
function renderRankHeroHtml(
  rank: number | undefined,
  fieldSize: number | undefined,
  band: string | undefined
): string {
  if (rank === undefined || fieldSize === undefined || fieldSize <= 1) {
    return "";
  }
  const isPodium = rank <= 3;
  const accentColor = isPodium ? RECAP_GOLD : BRAND_ACCENT_COLOR;
  const boxBorder = isPodium ? RECAP_GOLD_BORDER : RECAP_ACCENT_BORDER;
  const boxBg = isPodium ? RECAP_GOLD_BG : "rgba(134,211,10,0.08)";
  const badgeTextColor = isPodium ? "#2b2205" : RECAP_ON_ACCENT_TEXT;

  const bandBadgeHtml = band ? [
    "<span style=\"display:inline-block;margin-top:12px;padding:6px 14px;",
    `border-radius:999px;background:${accentColor};color:`,
    `${badgeTextColor};font-size:13px;font-weight:800;">`,
    escapeHtml(band),
    "</span>",
  ].join("") : "";

  return [
    `<div style="margin-top:24px;border:1px solid ${boxBorder};`,
    "border-radius:20px;padding:28px 20px;text-align:center;background:",
    `${boxBg};box-shadow:${RECAP_CARD_SHADOW};">`,
    "<p style=\"margin:0 0 8px;font-size:12px;letter-spacing:0.12em;",
    `text-transform:uppercase;color:${RECAP_TEXT_MUTED};">You ranked</p>`,
    `<p style="margin:0;font-size:32px;font-weight:900;color:${RECAP_TEXT};`,
    `letter-spacing:-0.01em;">#${rank} of ${fieldSize} climbers</p>`,
    bandBadgeHtml,
    "</div>",
  ].join("");
}

/**
 * Maps an earned badge id to its email-safe artwork, copied from the app's
 * own `ProfileAchievementCatalogue` assets
 * (`AscendApp/Resources/Assets.xcassets/Images/LeaderboardTop10`,
 * `LeaderboardTop100`, `FirstAscentBadgeDetailed`) into
 * `web/public/images/badges/`, so this never invents new badge art.
 * @param {RecapEarnedBadge["id"]} id - Which badge
 * @return {string} Marketing-site-relative image path
 */
function recapBadgeImagePath(id: RecapEarnedBadge["id"]): string {
  switch (id) {
  case "top10":
    return "images/badges/top10.png";
  case "top100":
    return "images/badges/top100.png";
  case "first-ascent":
    return "images/badges/first-ascent.png";
  }
}

/**
 * Renders one earned-badge card as a table cell: the real app badge artwork,
 * its locked label, and an optional detail line (the landmark name(s) for a
 * First Ascent badge). The Top 10 / First Ascent badges use the gold
 * "rank-prestige" token, matching `ProfileAchievementCatalogue`'s own gold
 * tint for those two; Top 100 stays on the neutral card treatment, matching
 * the catalogue's secondary-text tint for that badge.
 *
 * The card is the cell itself, for the same reason a stat tile is: two cards
 * side by side stay one height however long a list of landmarks runs, and
 * the shorter card centers its content in it.
 * @param {RecapEarnedBadge} badge - The earned badge
 * @param {string} width - The cell's share of the row, e.g. "50%"
 * @return {string} Card cell HTML
 */
function renderAchievementBadgeCellHtml(
  badge: RecapEarnedBadge,
  width: string
): string {
  const isGold = badge.id !== "top100";
  const border = isGold ? RECAP_GOLD_BORDER : RECAP_BORDER;
  const background = isGold ? RECAP_GOLD_BG : RECAP_CARD_BG;
  const imageUrl = escapeHtml(
    `${getMarketingWebsiteUrl()}/${recapBadgeImagePath(badge.id)}`
  );
  const detailHtml = badge.detail ? [
    "<p style=\"margin:4px 0 0;font-size:12px;line-height:1.4;color:",
    `${RECAP_TEXT_MUTED};">${escapeHtml(badge.detail)}</p>`,
  ].join("") : "";

  return [
    `<td width="${width}" valign="middle" style="width:${width};`,
    `vertical-align:middle;border:1px solid ${border};border-radius:16px;`,
    `padding:16px 10px;background:${background};box-shadow:`,
    `${RECAP_CARD_SHADOW};text-align:center;">`,
    // The artwork's own dark chrome/gold rendering assumes a light backdrop
    // (see ProfileAchievementCatalogue) - a plate behind just the image
    // keeps it legible against this card's dark, tinted fill.
    "<div style=\"display:inline-block;background:#ffffff;",
    "border-radius:12px;padding:8px 10px;margin:0 0 10px;line-height:0;\">",
    `<img src="${imageUrl}" width="72" height="48" alt="${escapeHtml(badge.label)} badge" `,
    "style=\"display:block;width:72px;height:48px;border:0;\" />",
    "</div>",
    "<p style=\"margin:0;font-size:13px;font-weight:800;color:",
    `${RECAP_TEXT};">${escapeHtml(badge.label)}</p>`,
    detailHtml,
    "</td>",
  ].join("");
}

/**
 * Renders every earned-badge card side by side, when the climber earned at
 * least one - the app's real achievement badge artwork for the period
 * (round 5: "we should include our achievement badges that we have in the
 * app"), replacing the old text-only "Achievement earned" callout.
 * @param {RecapEarnedBadge[]} badges - Earned badges, in display order
 * @return {string} Badge row HTML, or an empty string with none earned
 */
function renderAchievementBadgesHtml(badges: RecapEarnedBadge[]): string {
  if (badges.length === 0) {
    return "";
  }
  const width = `${Math.floor(100 / badges.length)}%`;
  const cells = badges
    .map((badge) => renderAchievementBadgeCellHtml(badge, width))
    .join(renderRecapGutterCellHtml());

  return [
    "<div style=\"margin-top:16px;\">",
    renderRecapCardTableHtml(`<tr>${cells}</tr>`),
    "</div>",
  ].join("");
}

/**
 * Renders the shared dark outer shell every recap email uses.
 * @param {string} preheader - Hidden inbox-preview text
 * @param {string} bodyRowsHtml - `<tr>` rows for the card body
 * @return {string} Full HTML document
 */
function renderRecapShellHtml(preheader: string, bodyRowsHtml: string): string {
  const iconUrl = escapeHtml(`${getMarketingWebsiteUrl()}/images/ascend-a-icon.png`);
  return [
    "<!doctype html>",
    "<html lang=\"en\" xmlns=\"http://www.w3.org/1999/xhtml\"><head>",
    "<meta charset=\"utf-8\">",
    "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">",
    // This layout is dark by design, not by client-side inversion - these
    // tell Apple Mail / Outlook.com not to "helpfully" re-theme it.
    "<meta name=\"color-scheme\" content=\"dark\">",
    "<meta name=\"supported-color-schemes\" content=\"dark\">",
    "</head><body style=",
    `"margin:0;padding:0;background:${RECAP_BG};font-family:-apple-system,`,
    `BlinkMacSystemFont,'Segoe UI',Arial,sans-serif;color:${RECAP_TEXT};">`,
    "<div style=\"display:none;max-height:0;overflow:hidden;opacity:0;",
    "color:transparent;\">",
    escapeHtml(preheader),
    "</div>",
    "<table role=\"presentation\" width=\"100%\" cellspacing=\"0\" ",
    `cellpadding="0" border="0" style="background:${RECAP_BG};padding:24px `,
    "12px;\"><tr><td align=\"center\">",
    "<table role=\"presentation\" width=\"100%\" cellspacing=\"0\" ",
    "cellpadding=\"0\" border=\"0\" style=\"max-width:620px;background:",
    RECAP_BG,
    `;border:1px solid ${RECAP_BORDER};border-radius:28px;overflow:hidden;">`,
    "<tr><td style=\"background:#000000;",
    `padding:24px ${RECAP_SIDE_PADDING}px;border-bottom:`,
    `1px solid ${RECAP_BORDER};"><table role=`,
    "\"presentation\" cellspacing=\"0\" cellpadding=\"0\" border=\"0\"><tr>",
    "<td valign=\"middle\" style=\"padding-right:12px;\"><img src=\"",
    iconUrl,
    "\" width=\"38\" height=\"38\" alt=\"Ascend icon\" style=\"display:",
    "block;width:38px;height:38px;border:0;border-radius:9px;\" /></td>",
    "<td valign=\"middle\" style=\"font-size:15px;line-height:1;color:",
    "#ffffff;font-weight:800;letter-spacing:0.08em;text-transform:",
    "uppercase;\">Ascend</td></tr></table></td></tr>",
    bodyRowsHtml,
    "</table></td></tr></table></body></html>",
  ].join("");
}

/**
 * Renders the footer row shared by every recap email.
 * @param {string} whyReceived - Why-received sentence
 * @param {string | null | undefined} unsubscribeUrl - Unsubscribe link
 * @return {string} Footer `<tr>` HTML
 */
function renderRecapFooterHtml(
  whyReceived: string,
  unsubscribeUrl: string | null | undefined
): string {
  const privacyPolicyUrl = escapeHtml(`${getMarketingWebsiteUrl()}/privacy`);
  const unsubscribeHtml = unsubscribeUrl ? [
    "<span style=\"color:#4b5054;\"> &middot; </span><a href=\"",
    escapeHtml(unsubscribeUrl),
    `" style="color:${RECAP_TEXT_MUTED};text-decoration:underline;">`,
    "Unsubscribe</a>",
  ].join("") : "";

  return [
    `<tr><td style="padding:8px ${RECAP_SIDE_PADDING}px 34px;">`,
    "<div style=\"border-top:1px ",
    `solid ${RECAP_BORDER};padding-top:20px;text-align:center;">`,
    "<p style=\"margin:0 0 10px;font-size:12px;line-height:1.6;color:",
    `${RECAP_TEXT_MUTED};">${escapeHtml(whyReceived)}</p>`,
    "<p style=\"margin:0;font-size:12px;line-height:1.6;\"><a href=\"",
    privacyPolicyUrl,
    `" style="color:${RECAP_TEXT_MUTED};text-decoration:underline;">`,
    "Privacy Policy</a>",
    unsubscribeHtml,
    "</p></div></td></tr>",
  ].join("");
}

/**
 * Renders the CTA button HTML, shared by every recap email.
 * @param {string} label - Button label
 * @param {string} url - Button destination
 * @return {string} Button HTML
 */
function renderRecapCtaHtml(label: string, url: string): string {
  return [
    "<a href=\"",
    escapeHtml(url),
    "\" style=\"display:inline-block;padding:16px 26px;border-radius:16px;",
    `background:${BRAND_ACCENT_COLOR};color:${RECAP_ON_ACCENT_TEXT};`,
    "font-size:15px;font-weight:800;text-decoration:none;text-transform:",
    "uppercase;letter-spacing:0.04em;\">",
    escapeHtml(label),
    "</a>",
  ].join("");
}

/**
 * Renders the closing row that holds the centered CTA button, the row the
 * active recap and the birthday email end their body with.
 * @param {string} label - Button label
 * @param {string} url - Button destination
 * @return {string} CTA `<tr>` HTML
 */
function renderRecapCtaRowHtml(label: string, url: string): string {
  return [
    `<tr><td style="padding:0 ${RECAP_SIDE_PADDING}px 40px;`,
    "text-align:center;\">",
    renderRecapCtaHtml(label, url),
    "</td></tr>",
  ].join("");
}

/**
 * Builds the plain-text "Achievement earned" lines for a set of earned
 * badges, shared by both cadences and both variants' plain-text renders -
 * plain text has no images, so this is where a badge's fact still has to
 * land.
 * @param {RecapEarnedBadge[]} badges - Earned badges, in display order
 * @return {string[]} Plain-text lines, one per badge
 */
function buildEarnedBadgeTextLines(badges: RecapEarnedBadge[]): string[] {
  return badges.map((badge) => {
    const detail = badge.detail ? ` (${badge.detail})` : "";
    return `Achievement earned: ${badge.label}${detail}`;
  });
}

/**
 * Builds the plain-text stat lines shared by both cadences' active recap.
 * @param {RecapActivePayload} payload - Validated recap payload
 * @return {string[]} Plain-text lines
 */
function buildRecapActiveTextLines(payload: RecapActivePayload): string[] {
  const chipText = (chip: RecapDeltaChip | undefined): string =>
    chip ? ` (up ${chip.value} ${chip.label})` : "";

  const counted = (value: number, singular: string): string =>
    `${formatCount(value)} ${nounFor(value, singular)}`;

  const lines = [
    counted(payload.totalSteps, "step") + chipText(payload.stepsDelta),
    `${formatFloors(payload.totalFloors)} ${floorsNoun(payload.totalFloors)}` +
      chipText(payload.floorsDelta),
    `${counted(payload.climbsCompleted, "climb")} completed` +
      chipText(payload.climbsDelta),
  ];
  if (payload.currentStreakWeeks !== undefined) {
    lines.push(`${payload.currentStreakWeeks}-week streak`);
  }
  if (payload.rank !== undefined && payload.fieldSize !== undefined &&
    payload.fieldSize > 1) {
    const band = payload.percentileBand ? ` (${payload.percentileBand})` : "";
    lines.push(`You ranked #${payload.rank} of ${payload.fieldSize} ` +
      `climbers${band}`);
  }
  lines.push(...buildEarnedBadgeTextLines(payload.earnedBadges));
  if (payload.landmarksFinished.length > 0) {
    lines.push(`Landmarks finished: ${payload.landmarksFinished.join(", ")}`);
  }
  return lines;
}

/**
 * Renders the active-climber recap for either cadence.
 * @param {RecapCadenceCopy} copy - Cadence-specific copy
 * @param {RecapActivePayload} payload - Template payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
function renderRecapActiveEmail(
  copy: RecapCadenceCopy,
  payload: RecapActivePayload,
  context: EmailRenderContext
): TransactionalEmailRenderResult {
  const fourthCard: [string, string, RecapDeltaChip | undefined] =
    payload.currentStreakWeeks !== undefined ?
      [
        String(payload.currentStreakWeeks),
        "week streak",
        undefined,
      ] :
      [
        formatCount(payload.landmarksFinished.length),
        payload.landmarksFinished.length === 1 ?
          "landmark finished" :
          "landmarks finished",
        undefined,
      ];

  const landmarksLine = payload.landmarksFinished.length > 0 ? [
    "<p style=\"margin:18px 0 0;font-size:14px;line-height:1.6;color:",
    `${RECAP_TEXT_MUTED};">Landmarks finished: `,
    `<span style="color:${RECAP_TEXT};">`,
    escapeHtml(payload.landmarksFinished.join(", ")),
    "</span>.</p>",
  ].join("") : "";

  const bodyRowsHtml = [
    `<tr><td style="padding:40px ${RECAP_SIDE_PADDING}px 34px;">`,
    "<p style=\"margin:0 0 14px;font-size:12px;letter-spacing:0.22em;",
    `text-transform:uppercase;color:${BRAND_ACCENT_COLOR};font-weight:700;">`,
    escapeHtml(copy.eyebrow),
    "</p>",
    "<h1 style=\"margin:0;font-size:40px;line-height:1.05;font-weight:800;",
    `color:#ffffff;letter-spacing:-0.02em;">${escapeHtml(copy.headlineLead)}`,
    "</h1>",
    "<h1 style=\"margin:0 0 14px;font-size:40px;line-height:1.05;",
    `font-weight:900;color:${BRAND_ACCENT_COLOR};letter-spacing:-0.02em;">`,
    `${escapeHtml(copy.headlineAccent)}</h1>`,
    `<p style="margin:0;font-size:14px;color:${RECAP_TEXT_MUTED};">`,
    escapeHtml(payload.periodLabel),
    "</p>",
    renderRankHeroHtml(payload.rank, payload.fieldSize, payload.percentileBand),
    renderAchievementBadgesHtml(payload.earnedBadges),
    "</td></tr>",
    `<tr><td style="padding:0 ${RECAP_SIDE_PADDING}px 34px;">`,
    "<h2 style=\"margin:0 0 18px;font-size:20px;font-weight:800;color:",
    `${RECAP_TEXT};">${escapeHtml(copy.reviewHeading)}</h2>`,
    renderStatGridHtml([
      [
        formatCount(payload.totalSteps),
        nounFor(payload.totalSteps, "step"),
        payload.stepsDelta,
      ],
      [
        formatFloors(payload.totalFloors),
        floorsNoun(payload.totalFloors),
        payload.floorsDelta,
      ],
      [
        formatCount(payload.climbsCompleted),
        `${nounFor(payload.climbsCompleted, "climb")} completed`,
        payload.climbsDelta,
      ],
      fourthCard,
    ]),
    landmarksLine,
    "</td></tr>",
    `<tr><td style="padding:0 ${RECAP_SIDE_PADDING}px 34px;">`,
    "<h2 style=\"margin:0 0 14px;font-size:20px;font-weight:800;color:",
    `${RECAP_TEXT};">Your activity</h2>`,
    renderCalendarHtml(payload.calendar),
    "</td></tr>",
    renderRecapCtaRowHtml(copy.ctaLabel, payload.ctaUrl),
    renderRecapFooterHtml(copy.whyReceivedActive, context.unsubscribeUrl),
  ].join("");

  const textLines = [
    copy.headlineLead + " " + copy.headlineAccent,
    payload.periodLabel,
    "",
    ...buildRecapActiveTextLines(payload),
    "",
    `${copy.ctaLabel}: ${payload.ctaUrl}`,
    "",
    copy.whyReceivedActive,
    `Privacy Policy: ${getMarketingWebsiteUrl()}/privacy`,
    ...(context.unsubscribeUrl ?
      [`Unsubscribe: ${context.unsubscribeUrl}`] :
      []),
  ].join("\n");

  return {
    html: renderRecapShellHtml(
      `${formatCount(payload.climbsCompleted)} ` +
        `${nounFor(payload.climbsCompleted, "climb")}, ` +
        `${formatCount(payload.totalSteps)} ` +
        `${nounFor(payload.totalSteps, "step")} ${copy.periodNoun}.`,
      bodyRowsHtml
    ),
    subject: copy.subject,
    text: textLines,
  };
}

/**
 * Names the gap sentence and the first-ascents-or-suggestion line shared by
 * both the html and text renders of the inactive email.
 * @param {RecapCadenceCopy} copy - Cadence-specific copy
 * @param {RecapInactivePayload} payload - Template payload
 * @return {{gapSentence: string, secondLine: string | undefined}} Body copy
 */
function buildRecapInactiveBodyCopy(
  copy: RecapCadenceCopy,
  payload: RecapInactivePayload
): {gapSentence: string; secondLine: string | undefined} {
  const gapNoun = payload.gapCount === 1 ? copy.gapNoun : `${copy.gapNoun}s`;
  const gapSentence = `We haven't seen you in ${payload.gapCount} ${gapNoun}.`;

  if (payload.firstAscents.length === 1) {
    return {
      gapSentence,
      secondLine: `You hold the First Ascent of ${payload.firstAscents[0]}.`,
    };
  }
  if (payload.firstAscents.length > 1) {
    return {
      gapSentence,
      secondLine: `You hold ${payload.firstAscents.length} First Ascents: ` +
        `${payload.firstAscents.join(", ")}.`,
    };
  }
  return {
    gapSentence,
    secondLine: payload.suggestedClimbName ?
      `${payload.suggestedClimbName} is open and ready.` :
      undefined,
  };
}

/**
 * Renders the zero-activity re-engagement email for either cadence. Gentle
 * by design - the real gap, then one clear thing to look at (First Ascents
 * they hold, or a comeback climb), then one clear action - never a
 * guilt-trip about the gap.
 * @param {RecapCadenceCopy} copy - Cadence-specific copy
 * @param {RecapInactivePayload} payload - Template payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
function renderRecapInactiveEmail(
  copy: RecapCadenceCopy,
  payload: RecapInactivePayload,
  context: EmailRenderContext
): TransactionalEmailRenderResult {
  const {gapSentence, secondLine} = buildRecapInactiveBodyCopy(copy, payload);
  // The sentence above names every held First Ascent, so the badge under it
  // is the artwork and its label alone, and plain text, which has no
  // artwork, leaves the badge line out: one list per email.
  const namedInSentence = (badge: RecapEarnedBadge): boolean =>
    badge.id === "first-ascent" && payload.firstAscents.length > 0;
  const htmlBadges = payload.earnedBadges.map((badge) =>
    namedInSentence(badge) ? {id: badge.id, label: badge.label} : badge);
  const textBadges = payload.earnedBadges.filter((badge) =>
    !namedInSentence(badge));

  const secondLineHtml = secondLine ? [
    "<p style=\"margin:14px 0 0;font-size:16px;line-height:1.6;color:",
    `${RECAP_TEXT};">`,
    escapeHtml(secondLine),
    "</p>",
  ].join("") : "";

  const bodyRowsHtml = [
    `<tr><td style="padding:40px ${RECAP_SIDE_PADDING}px;">`,
    "<p style=\"margin:0 0 14px;font-size:12px;letter-spacing:0.22em;",
    `text-transform:uppercase;color:${BRAND_ACCENT_COLOR};font-weight:700;">`,
    "Next Climb",
    "</p>",
    "<h1 style=\"margin:0 0 18px;font-size:34px;line-height:1.1;",
    "font-weight:800;color:#ffffff;letter-spacing:-0.02em;\">",
    "WE MISSED YOU.",
    "</h1>",
    "<p style=\"margin:0;font-size:16px;line-height:1.6;color:",
    `${RECAP_TEXT_MUTED};">${escapeHtml(gapSentence)} Pick a climb and `,
    "get back on the stair stepper.</p>",
    secondLineHtml,
    renderAchievementBadgesHtml(htmlBadges),
    "<div style=\"padding-top:28px;text-align:center;\">",
    renderRecapCtaHtml("Open Ascend", payload.ctaUrl),
    "</div></td></tr>",
    renderRecapFooterHtml(copy.whyReceivedInactive, context.unsubscribeUrl),
  ].join("");

  const textLines = [
    "WE MISSED YOU.",
    "",
    `${gapSentence} Pick a climb and get back on the stair stepper.`,
    ...(secondLine ? [secondLine] : []),
    ...buildEarnedBadgeTextLines(textBadges),
    "",
    `Open Ascend: ${payload.ctaUrl}`,
    "",
    copy.whyReceivedInactive,
    `Privacy Policy: ${getMarketingWebsiteUrl()}/privacy`,
    ...(context.unsubscribeUrl ?
      [`Unsubscribe: ${context.unsubscribeUrl}`] :
      []),
  ].join("\n");

  return {
    html: renderRecapShellHtml(gapSentence, bodyRowsHtml),
    subject: copy.subjectInactive,
    text: textLines,
  };
}

/**
 * Renders the weekly recap email for a climber active in the window.
 * @param {RecapActivePayload} payload - Template payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderWeeklyRecapActiveEmail(
  payload: RecapActivePayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderRecapActiveEmail(WEEKLY_RECAP_COPY, payload, context);
}

/**
 * Validates and renders the weekly recap email for an active climber.
 * @param {EmailJobPayload} payload - Stored job payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderWeeklyRecapActiveEmailFromPayload(
  payload: EmailJobPayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderWeeklyRecapActiveEmail(
    parseRecapActivePayload(payload, "invalid_weekly_recap_active_payload"),
    context
  );
}

/**
 * Renders the weekly re-engagement email for a climber with no activity in
 * the window.
 * @param {RecapInactivePayload} payload - Template payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderWeeklyRecapInactiveEmail(
  payload: RecapInactivePayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderRecapInactiveEmail(WEEKLY_RECAP_COPY, payload, context);
}

/**
 * Validates and renders the weekly re-engagement email.
 * @param {EmailJobPayload} payload - Stored job payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderWeeklyRecapInactiveEmailFromPayload(
  payload: EmailJobPayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderWeeklyRecapInactiveEmail(
    parseRecapInactivePayload(payload, "invalid_weekly_recap_inactive_payload"),
    context
  );
}

/**
 * Renders the monthly recap email for a climber active in the window.
 * @param {RecapActivePayload} payload - Template payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderMonthlyRecapActiveEmail(
  payload: RecapActivePayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderRecapActiveEmail(MONTHLY_RECAP_COPY, payload, context);
}

/**
 * Validates and renders the monthly recap email for an active climber.
 * @param {EmailJobPayload} payload - Stored job payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderMonthlyRecapActiveEmailFromPayload(
  payload: EmailJobPayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderMonthlyRecapActiveEmail(
    parseRecapActivePayload(payload, "invalid_monthly_recap_active_payload"),
    context
  );
}

/**
 * Renders the monthly re-engagement email for a climber with no activity in
 * the window.
 * @param {RecapInactivePayload} payload - Template payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderMonthlyRecapInactiveEmail(
  payload: RecapInactivePayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderRecapInactiveEmail(MONTHLY_RECAP_COPY, payload, context);
}

/**
 * Validates and renders the monthly re-engagement email.
 * @param {EmailJobPayload} payload - Stored job payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderMonthlyRecapInactiveEmailFromPayload(
  payload: EmailJobPayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderMonthlyRecapInactiveEmail(
    parseRecapInactivePayload(
      payload,
      "invalid_monthly_recap_inactive_payload"
    ),
    context
  );
}

// =============================================================================
// Birthday
//
// The simple warm greeting with the birthday challenge under it: a hello from
// everyone at Ascend, one plain line of challenge and one action. It is built
// from the same recap shell, footer and centered CTA row as the active recap,
// with a left-aligned headline and body, so it reads as the same family. It
// never states the climber's age, and it carries no eyebrow label.
// =============================================================================

const BIRTHDAY_CTA_LABEL = "Start my birthday climb";
const BIRTHDAY_PREHEADER = "Everyone at Ascend is wishing you a great one.";
const BIRTHDAY_WHY_RECEIVED = "You get this because you shared your birthday " +
  "in Ascend.";

/**
 * Parses and validates a stored birthday payload.
 * @param {EmailJobPayload} payload - Stored job payload
 * @return {BirthdayEmailPayload} Validated payload, name cleaned
 */
function parseBirthdayPayload(payload: EmailJobPayload): BirthdayEmailPayload {
  const errorCode = "invalid_birthday_payload";
  if (!isPlainObject(payload)) {
    throw new Error(errorCode);
  }

  const firstName = cleanFirstName(payload.firstName);
  return {
    ctaUrl: requiredUrl(payload, "ctaUrl", errorCode),
    ...(firstName ? {firstName} : {}),
  };
}

/**
 * Renders the birthday email.
 * @param {BirthdayEmailPayload} payload - Template payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderBirthdayEmail(
  payload: BirthdayEmailPayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  const firstName = cleanFirstName(payload.firstName) ?? undefined;
  const headline = firstName ?
    `HAPPY BIRTHDAY, ${firstName.toLocaleUpperCase("en-US")}!` :
    "HAPPY BIRTHDAY!";
  const greeting = "Everyone at Ascend is wishing you a great one. " +
    "Thanks for climbing with us.";
  const challenge = "Climb one floor for every year of your age today.";

  const bodyRowsHtml = [
    `<tr><td style="padding:40px ${RECAP_SIDE_PADDING}px 34px;">`,
    "<p style=\"margin:0 0 6px;font-size:48px;line-height:1.1;\">",
    "\u{1F382}</p>",
    "<h1 style=\"margin:0 0 18px;font-size:34px;line-height:1.1;",
    "font-weight:800;color:#ffffff;letter-spacing:-0.02em;\">",
    escapeHtml(headline),
    "</h1>",
    "<p style=\"margin:0;font-size:16px;line-height:1.6;color:",
    `${RECAP_TEXT_MUTED};">${escapeHtml(greeting)}</p>`,
    "<p style=\"margin:14px 0 0;font-size:16px;line-height:1.6;color:",
    `${RECAP_TEXT};">${escapeHtml(challenge)}</p>`,
    "</td></tr>",
    renderRecapCtaRowHtml(BIRTHDAY_CTA_LABEL, payload.ctaUrl),
    renderRecapFooterHtml(BIRTHDAY_WHY_RECEIVED, context.unsubscribeUrl),
  ].join("");

  const text = [
    headline,
    "",
    greeting,
    "",
    challenge,
    "",
    `${BIRTHDAY_CTA_LABEL}: ${payload.ctaUrl}`,
    "",
    BIRTHDAY_WHY_RECEIVED,
    `Privacy Policy: ${getMarketingWebsiteUrl()}/privacy`,
    ...(context.unsubscribeUrl ?
      [`Unsubscribe: ${context.unsubscribeUrl}`] :
      []),
  ].join("\n");

  return {
    html: renderRecapShellHtml(BIRTHDAY_PREHEADER, bodyRowsHtml),
    subject: birthdaySubject(firstName),
    text,
  };
}

/**
 * Validates and renders the birthday email.
 * @param {EmailJobPayload} payload - Stored job payload
 * @param {EmailRenderContext} context - Per-recipient render context
 * @return {TransactionalEmailRenderResult} Rendered email
 */
export function renderBirthdayEmailFromPayload(
  payload: EmailJobPayload,
  context: EmailRenderContext = {}
): TransactionalEmailRenderResult {
  return renderBirthdayEmail(parseBirthdayPayload(payload), context);
}

// =============================================================================
// Feedback Admin Notification
// =============================================================================

const FEEDBACK_TYPE_LABELS: Record<string, string> = {
  bug_report: "Bug Report",
  feature_request: "Feature Request",
  get_help: "Help Request",
};

const FEEDBACK_TYPE_COLORS: Record<string, string> = {
  bug_report: "#ef4444",
  feature_request: BRAND_ACCENT_COLOR,
  get_help: "#3b82f6",
};

/**
 * Returns the human-readable label for a feedback type.
 * @param {string} type - Raw feedback type value
 * @return {string} Display label
 */
function feedbackTypeLabel(type: string): string {
  return FEEDBACK_TYPE_LABELS[type] ?? type;
}

/**
 * Returns the accent color for a feedback type.
 * @param {string} type - Raw feedback type value
 * @return {string} Hex color string
 */
function feedbackTypeColor(type: string): string {
  return FEEDBACK_TYPE_COLORS[type] ?? "#6b7280";
}

/**
 * Renders the admin notification email for a feedback submission.
 * @param {FeedbackAdminNotifyPayload} payload - Feedback document data
 * @return {TransactionalEmailRenderResult} Subject and rendered bodies
 */
export function renderFeedbackAdminNotifyEmail(
  payload: FeedbackAdminNotifyPayload
): TransactionalEmailRenderResult {
  const label = feedbackTypeLabel(payload.type);
  const color = feedbackTypeColor(payload.type);
  const subject = `Ascend Feedback: ${label}`;

  const escapedMessage = escapeHtml(payload.message);
  const escapedEmail = escapeHtml(payload.userEmail);
  const escapedUserId = escapeHtml(payload.userId);
  const escapedDevice = escapeHtml(payload.deviceModel);
  const escapedOs = escapeHtml(payload.osVersion);
  const escapedAppVersion = escapeHtml(payload.appVersion);
  const escapedBuild = escapeHtml(payload.buildNumber);
  const escapedFeedbackId = escapeHtml(payload.feedbackId);
  const escapedLabel = escapeHtml(label);

  const text = [
    `New ${label} from ${payload.userEmail}`,
    "",
    "Message:",
    payload.message,
    "",
    "---",
    `User: ${payload.userEmail} (${payload.userId})`,
    `Device: ${payload.deviceModel}, iOS ${payload.osVersion}`,
    `App: v${payload.appVersion} (${payload.buildNumber})`,
    `Feedback ID: ${payload.feedbackId}`,
  ].join("\n");

  const metaRow = (labelText: string, value: string): string => `<tr><td style="padding:6px 12px 6px 0;font-size:13px;color:#9ca3af;white-space:nowrap;vertical-align:top;">${labelText}</td><td style="padding:6px 0;font-size:13px;color:#374151;">${value}</td></tr>`;

  const html = [
    "<!doctype html>",
    "<html lang=\"en\"><body style=\"margin:0;padding:0;background:#f4f2eb;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Arial,sans-serif;color:#111111;\">",
    "<table role=\"presentation\" width=\"100%\" cellspacing=\"0\" cellpadding=\"0\" border=\"0\" style=\"background:#f4f2eb;padding:24px 12px;\"><tr><td align=\"center\">",
    "<table role=\"presentation\" width=\"100%\" cellspacing=\"0\" cellpadding=\"0\" border=\"0\" style=\"max-width:620px;background:#ffffff;border:1px solid rgba(17,17,17,0.08);border-radius:24px;overflow:hidden;\">",

    // Header
    "<tr><td style=\"background:#111111;padding:20px 28px;\"><span style=\"font-size:14px;color:#ffffff;font-weight:700;letter-spacing:0.06em;text-transform:uppercase;\">Ascend Feedback</span></td></tr>",

    // Type badge + user
    "<tr><td style=\"padding:28px 28px 0;\">",
    `<span style="display:inline-block;padding:6px 14px;border-radius:8px;background:${color};color:#ffffff;font-size:12px;font-weight:700;letter-spacing:0.06em;text-transform:uppercase;">${escapedLabel}</span>`,
    `<p style="margin:14px 0 0;font-size:14px;color:#6b7280;">From <strong style="color:#111111;">${escapedEmail}</strong></p>`,
    "</td></tr>",

    // Message
    "<tr><td style=\"padding:20px 28px;\">",
    `<div style="padding:16px 20px;background:#f9fafb;border:1px solid #e5e7eb;border-radius:12px;font-size:15px;line-height:1.65;color:#374151;white-space:pre-wrap;">${escapedMessage}</div>`,
    "</td></tr>",

    // Metadata
    "<tr><td style=\"padding:0 28px 28px;\">",
    "<table role=\"presentation\" cellspacing=\"0\" cellpadding=\"0\" border=\"0\" style=\"width:100%;\">",
    metaRow("User ID", escapedUserId),
    metaRow("Device", `${escapedDevice}, iOS ${escapedOs}`),
    metaRow("App Version", `v${escapedAppVersion} (${escapedBuild})`),
    metaRow("Feedback ID", escapedFeedbackId),
    "</table>",
    "</td></tr>",

    // Footer
    "<tr><td style=\"padding:0 28px 24px;\"><div style=\"border-top:1px solid rgba(17,17,17,0.08);padding-top:16px;text-align:center;\"><p style=\"margin:0;font-size:12px;color:#9ca3af;\">Reply to this email to respond directly to the user.</p></div></td></tr>",

    "</table></td></tr></table></body></html>",
  ].join("");

  return {html, subject, text};
}
