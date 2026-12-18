import {
  ALLOWED_FEEDBACK_CATEGORIES,
  type FeedbackIssueCategory,
  type PrivacySafeFeedbackReport,
} from '@nurai/shared-contracts';

const ALLOWED_KEYS: ReadonlySet<string> = new Set([
  'pack_version',
  'edition_id',
  'passage_id',
  'issue_category',
  'app_version',
  'device_tier',
  'short_technical_note',
]);

const EMAIL_PATTERN = /[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/i;
const PHONE_PATTERN = /(?:\+?\d[\d\s-]{8,14}\d)/;
const TCKN_PATTERN = /\b[1-9]\d{10}\b/;
const URL_PATTERN = /https?:\/\/\S+/i;

export type ValidationResult =
  | { readonly ok: true; readonly report: PrivacySafeFeedbackReport }
  | { readonly ok: false; readonly reason: string };

/// SRP Domain Validator: Strictly enforces Zero-PII & schema allowlist
/// so personal life stories, emails, phones, or TCKN can NEVER enter telemetry.
export function validateZeroPiiFeedback(raw: unknown): ValidationResult {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    return { ok: false, reason: 'payload_must_be_object' };
  }

  const obj = raw as Record<string, unknown>;
  for (const key of Object.keys(obj)) {
    if (!ALLOWED_KEYS.has(key)) {
      return { ok: false, reason: `unexpected_field:${key}` };
    }
  }

  for (const key of ALLOWED_KEYS) {
    if (typeof obj[key] !== 'string' || obj[key].trim().length === 0) {
      return { ok: false, reason: `missing_or_empty:${key}` };
    }
  }

  const category = obj.issue_category as string;
  if (!ALLOWED_FEEDBACK_CATEGORIES.has(category)) {
    return { ok: false, reason: 'invalid_issue_category' };
  }

  const note = (obj.short_technical_note as string).trim();
  if (note.length > 240) {
    return { ok: false, reason: 'technical_note_exceeds_240_chars' };
  }

  if (
    EMAIL_PATTERN.test(note) ||
    PHONE_PATTERN.test(note) ||
    TCKN_PATTERN.test(note) ||
    URL_PATTERN.test(note)
  ) {
    return { ok: false, reason: 'pii_or_url_detected_in_note' };
  }

  return {
    ok: true,
    report: {
      pack_version: (obj.pack_version as string).trim(),
      edition_id: (obj.edition_id as string).trim(),
      passage_id: (obj.passage_id as string).trim(),
      issue_category: category as FeedbackIssueCategory,
      app_version: (obj.app_version as string).trim(),
      device_tier: (obj.device_tier as string).trim(),
      short_technical_note: note,
    },
  };
}
