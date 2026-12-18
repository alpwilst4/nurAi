import {
  createHash,
  generateKeyPairSync,
  sign,
  verify,
  type KeyLike,
} from 'node:crypto';
import type {
  SignedPackManifest,
  SignedPackManifestPayload,
} from '@nurai/shared-contracts';

export function sha256Hex(data: string | Uint8Array): string {
  return createHash('sha256').update(data).digest('hex');
}

export function generateEphemeralEd25519KeyPair(): {
  readonly publicKeyPem: string;
  readonly privateKeyPem: string;
} {
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  return {
    publicKeyPem: publicKey.export({ type: 'spki', format: 'pem' }).toString(),
    privateKeyPem: privateKey.export({ type: 'pkcs8', format: 'pem' }).toString(),
  };
}

export function canonicalizeManifestPayload(
  payload: SignedPackManifestPayload,
): string {
  // Deterministic key order JSON serialization for signature stability
  return JSON.stringify({
    manifest_version: payload.manifest_version,
    pack_id: payload.pack_id,
    channel: payload.channel,
    lang_code: payload.lang_code,
    min_app_version: payload.min_app_version,
    issued_at_utc: payload.issued_at_utc,
    expires_at_utc: payload.expires_at_utc,
    full_artifact_sha256: payload.full_artifact_sha256,
    chunks: payload.chunks,
    revoked_card_ids: payload.revoked_card_ids,
    revoked_pack_ids: payload.revoked_pack_ids,
  });
}

export function signPackManifest(params: {
  readonly payload: SignedPackManifestPayload;
  readonly keyId: string;
  readonly privateKey: KeyLike | string;
}): SignedPackManifest {
  const canonical = canonicalizeManifestPayload(params.payload);
  const sig = sign(null, Buffer.from(canonical, 'utf8'), params.privateKey);
  return {
    ...params.payload,
    signature_alg: 'Ed25519',
    key_id: params.keyId,
    signature_base64: sig.toString('base64'),
  };
}

export function verifySignedPackManifest(params: {
  readonly manifest: SignedPackManifest;
  readonly publicKey: KeyLike | string;
}): boolean {
  const canonical = canonicalizeManifestPayload(params.manifest);
  const sigBuf = Buffer.from(params.manifest.signature_base64, 'base64');
  return verify(null, Buffer.from(canonical, 'utf8'), params.publicKey, sigBuf);
}
