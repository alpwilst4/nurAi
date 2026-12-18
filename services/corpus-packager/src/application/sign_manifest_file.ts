import { createPublicKey } from 'node:crypto';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';
import type {
  PackChunkDescriptor,
  ReleaseChannel,
  SignedPackManifest,
  SignedPackManifestPayload,
} from '@nurai/shared-contracts';
import {
  signPackManifest,
  verifySignedPackManifest,
} from '../domain/ed25519_signer.ts';

const SHA256_HEX_RE = /^[a-f0-9]{64}$/i;
const ALLOWED_CHANNELS = new Set<ReleaseChannel>(['stable', 'canary']);

function isNonEmptyString(value: unknown): value is string {
  return typeof value === 'string' && value.trim().length > 0;
}

function isStringArray(value: unknown): value is string[] {
  return Array.isArray(value) && value.every((item) => typeof item === 'string');
}

export function validateUnsignedManifestPayload(
  raw: unknown,
): SignedPackManifestPayload {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error('Unsigned manifest must be a JSON object');
  }
  const obj = raw as Record<string, unknown>;

  const manifestVersion = obj.manifest_version;
  if (
    typeof manifestVersion !== 'number' ||
    !Number.isInteger(manifestVersion) ||
    manifestVersion < 1
  ) {
    throw new Error('Invalid manifest_version: expected integer >= 1');
  }
  if (!isNonEmptyString(obj.pack_id)) {
    throw new Error('Invalid pack_id: expected non-empty string');
  }
  if (
    typeof obj.channel !== 'string' ||
    !ALLOWED_CHANNELS.has(obj.channel as ReleaseChannel)
  ) {
    throw new Error("Invalid channel: expected 'stable' or 'canary'");
  }
  if (!isNonEmptyString(obj.lang_code)) {
    throw new Error('Invalid lang_code: expected non-empty string');
  }
  if (!isNonEmptyString(obj.min_app_version)) {
    throw new Error('Invalid min_app_version: expected non-empty string');
  }
  if (!isNonEmptyString(obj.issued_at_utc)) {
    throw new Error('Invalid issued_at_utc: expected non-empty string');
  }
  if (!isNonEmptyString(obj.expires_at_utc)) {
    throw new Error('Invalid expires_at_utc: expected non-empty string');
  }
  if (
    typeof obj.full_artifact_sha256 !== 'string' ||
    !SHA256_HEX_RE.test(obj.full_artifact_sha256)
  ) {
    throw new Error(
      'Invalid full_artifact_sha256: expected 64-character hex SHA-256',
    );
  }
  if (!Array.isArray(obj.chunks) || obj.chunks.length === 0) {
    throw new Error('Invalid chunks: expected non-empty array');
  }

  const chunks: PackChunkDescriptor[] = obj.chunks.map((rawChunk, idx) => {
    if (!rawChunk || typeof rawChunk !== 'object' || Array.isArray(rawChunk)) {
      throw new Error(`Invalid chunk at index ${idx}: expected object`);
    }
    const c = rawChunk as Record<string, unknown>;
    if (typeof c.index !== 'number' || !Number.isInteger(c.index) || c.index < 0) {
      throw new Error(`Invalid chunk[${idx}].index: expected integer >= 0`);
    }
    if (!isNonEmptyString(c.relative_url)) {
      throw new Error(`Invalid chunk[${idx}].relative_url: expected non-empty string`);
    }
    if (
      typeof c.size_bytes !== 'number' ||
      !Number.isInteger(c.size_bytes) ||
      c.size_bytes < 0
    ) {
      throw new Error(`Invalid chunk[${idx}].size_bytes: expected integer >= 0`);
    }
    if (typeof c.sha256 !== 'string' || !SHA256_HEX_RE.test(c.sha256)) {
      throw new Error(
        `Invalid chunk[${idx}].sha256: expected 64-character hex SHA-256`,
      );
    }
    return {
      index: c.index,
      relative_url: c.relative_url,
      size_bytes: c.size_bytes,
      sha256: c.sha256,
    };
  });

  if (!isStringArray(obj.revoked_card_ids)) {
    throw new Error('Invalid revoked_card_ids: expected string[]');
  }
  if (!isStringArray(obj.revoked_pack_ids)) {
    throw new Error('Invalid revoked_pack_ids: expected string[]');
  }

  return {
    manifest_version: manifestVersion,
    pack_id: obj.pack_id,
    channel: obj.channel as ReleaseChannel,
    lang_code: obj.lang_code,
    min_app_version: obj.min_app_version,
    issued_at_utc: obj.issued_at_utc,
    expires_at_utc: obj.expires_at_utc,
    full_artifact_sha256: obj.full_artifact_sha256,
    chunks,
    revoked_card_ids: obj.revoked_card_ids,
    revoked_pack_ids: obj.revoked_pack_ids,
  };
}

export interface SignManifestFileResult {
  readonly manifestPath: string;
  readonly manifest: SignedPackManifest;
  readonly ed25519Verified: boolean;
}

export function signUnsignedManifestFile(params: {
  readonly unsignedManifestPath: string;
  readonly outManifestPath: string;
  readonly privateKeyPem: string;
  readonly publicKeyPem?: string;
  readonly keyId: string;
}): SignManifestFileResult {
  const rawJson = JSON.parse(
    readFileSync(params.unsignedManifestPath, 'utf8'),
  ) as unknown;
  const payload = validateUnsignedManifestPayload(rawJson);

  const signed = signPackManifest({
    payload,
    keyId: params.keyId,
    privateKey: params.privateKeyPem,
  });

  const verifierKey =
    params.publicKeyPem ?? createPublicKey(params.privateKeyPem);
  const verified = verifySignedPackManifest({
    manifest: signed,
    publicKey: verifierKey,
  });
  if (!verified) {
    throw new Error('Ed25519 self-verification failed for signed manifest!');
  }

  mkdirSync(dirname(params.outManifestPath), { recursive: true });
  writeFileSync(
    params.outManifestPath,
    `${JSON.stringify(signed, null, 2)}\n`,
    'utf8',
  );

  return {
    manifestPath: params.outManifestPath,
    manifest: signed,
    ed25519Verified: verified,
  };
}
