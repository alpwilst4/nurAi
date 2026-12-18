export interface BlindVaultEnvelope {
  readonly vault_id: string;
  readonly expected_revision: number;
  readonly schema_version: number;
  readonly salt_base64: string;
  readonly nonce_base64: string;
  readonly ciphertext_base64: string;
  readonly mac_base64: string;
}

const ALLOWED_FIELDS: ReadonlySet<string> = new Set([
  'vault_id',
  'expected_revision',
  'schema_version',
  'salt_base64',
  'nonce_base64',
  'ciphertext_base64',
  'mac_base64',
]);

const BASE64_PATTERN = /^[A-Za-z0-9+/=]+$/;
const VAULT_ID_PATTERN = /^[a-zA-Z0-9_-]{8,64}$/;
const MAX_CIPHERTEXT_B64_CHARS = 700_000; // ~512 KB binary cap

export type EnvelopeValidation =
  | { readonly ok: true; readonly envelope: BlindVaultEnvelope }
  | { readonly ok: false; readonly reason: string };

/// Rejects any plaintext user fields (bookmarks, notes, story) and enforces strict opaque E2EE schema.
export function validateBlindVaultEnvelope(raw: unknown): EnvelopeValidation {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    return { ok: false, reason: 'payload_must_be_object' };
  }

  const obj = raw as Record<string, unknown>;
  for (const key of Object.keys(obj)) {
    if (!ALLOWED_FIELDS.has(key)) {
      return { ok: false, reason: `forbidden_or_plaintext_field:${key}` };
    }
  }

  if (typeof obj.vault_id !== 'string' || !VAULT_ID_PATTERN.test(obj.vault_id)) {
    return { ok: false, reason: 'invalid_vault_id' };
  }
  if (
    typeof obj.expected_revision !== 'number' ||
    !Number.isInteger(obj.expected_revision) ||
    obj.expected_revision < 0
  ) {
    return { ok: false, reason: 'invalid_expected_revision' };
  }
  if (obj.schema_version !== 1) {
    return { ok: false, reason: 'unsupported_schema_version' };
  }

  for (const f of ['salt_base64', 'nonce_base64', 'ciphertext_base64', 'mac_base64'] as const) {
    const val = obj[f];
    if (typeof val !== 'string' || val.length === 0 || !BASE64_PATTERN.test(val)) {
      return { ok: false, reason: `invalid_${f}` };
    }
  }

  if ((obj.ciphertext_base64 as string).length > MAX_CIPHERTEXT_B64_CHARS) {
    return { ok: false, reason: 'vault_blob_exceeds_512kb_cap' };
  }

  return {
    ok: true,
    envelope: {
      vault_id: obj.vault_id,
      expected_revision: obj.expected_revision,
      schema_version: 1,
      salt_base64: obj.salt_base64 as string,
      nonce_base64: obj.nonce_base64 as string,
      ciphertext_base64: obj.ciphertext_base64 as string,
      mac_base64: obj.mac_base64 as string,
    },
  };
}
