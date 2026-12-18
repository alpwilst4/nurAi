export type ReleaseChannel = 'stable' | 'canary';

export type FeedbackIssueCategory =
  | 'citation_mismatch'
  | 'typo_ocr'
  | 'lexicon_error'
  | 'bridge_card_issue'
  | 'translation_mismatch';

export interface PackChunkDescriptor {
  readonly index: number;
  readonly relative_url: string;
  readonly size_bytes: number;
  readonly sha256: string;
}

export interface SignedPackManifestPayload {
  readonly manifest_version: number;
  readonly pack_id: string;
  readonly channel: ReleaseChannel;
  readonly lang_code: string;
  readonly min_app_version: string;
  readonly issued_at_utc: string;
  readonly expires_at_utc: string;
  readonly full_artifact_sha256: string;
  readonly chunks: readonly PackChunkDescriptor[];
  readonly revoked_card_ids: readonly string[];
  readonly revoked_pack_ids: readonly string[];
}

export interface SignedPackManifest extends SignedPackManifestPayload {
  readonly signature_alg: 'Ed25519';
  readonly key_id: string;
  readonly signature_base64: string;
}

export interface RevocationList {
  readonly issued_at_utc: string;
  readonly revoked_pack_ids: readonly string[];
  readonly revoked_card_ids: readonly string[];
  readonly reason_notes: Readonly<Record<string, string>>;
}

export interface PrivacySafeFeedbackReport {
  readonly pack_version: string;
  readonly edition_id: string;
  readonly passage_id: string;
  readonly issue_category: FeedbackIssueCategory;
  readonly app_version: string;
  readonly device_tier: string;
  readonly short_technical_note: string;
}

export const ALLOWED_FEEDBACK_CATEGORIES: ReadonlySet<string> = new Set([
  'citation_mismatch',
  'typo_ocr',
  'lexicon_error',
  'bridge_card_issue',
  'translation_mismatch',
]);

export const ALLOWED_CHANNELS: ReadonlySet<string> = new Set([
  'stable',
  'canary',
]);
