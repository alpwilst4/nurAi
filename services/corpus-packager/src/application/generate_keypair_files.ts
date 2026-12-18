import { chmodSync, existsSync, mkdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import {
  generateEphemeralEd25519KeyPair,
  sha256Hex,
  signPackManifest,
  verifySignedPackManifest,
} from '../domain/ed25519_signer.ts';

export interface GenerateKeypairFilesResult {
  readonly keyId: string;
  readonly privateKeyPath: string;
  readonly publicKeyPath: string;
  readonly dartDefinesExamplePath: string;
  readonly publicKeyPem: string;
  readonly selfVerified: boolean;
}

export function generateProductionEd25519KeypairFiles(params: {
  readonly outKeyDir: string;
  readonly keyId: string;
  readonly overwrite?: boolean;
}): GenerateKeypairFilesResult {
  const sanitizedKeyId = params.keyId.trim();
  if (!/^[a-zA-Z0-9._-]{3,64}$/.test(sanitizedKeyId)) {
    throw new Error(
      `Invalid keyId '${params.keyId}': expected 3-64 chars [a-zA-Z0-9._-]`,
    );
  }

  mkdirSync(params.outKeyDir, { recursive: true });
  const privateKeyPath = join(params.outKeyDir, `${sanitizedKeyId}.private.pem`);
  const publicKeyPath = join(params.outKeyDir, `${sanitizedKeyId}.public.pem`);
  const dartDefinesExamplePath = join(
    params.outKeyDir,
    `${sanitizedKeyId}.dart_defines.example.json`,
  );

  if (!params.overwrite) {
    if (existsSync(privateKeyPath) || existsSync(publicKeyPath)) {
      throw new Error(
        `Refusing to overwrite existing key files for '${sanitizedKeyId}'; pass --overwrite to replace.`,
      );
    }
  }

  const { publicKeyPem, privateKeyPem } = generateEphemeralEd25519KeyPair();

  const probeSha = sha256Hex('nurai-keypair-self-test');
  const signedProbe = signPackManifest({
    keyId: sanitizedKeyId,
    privateKey: privateKeyPem,
    payload: {
      manifest_version: 1,
      pack_id: 'keypair-self-test',
      channel: 'stable',
      lang_code: 'tr',
      min_app_version: '1.0.0',
      issued_at_utc: '2026-12-18T00:00:00Z',
      expires_at_utc: '2027-01-01T00:00:00Z',
      full_artifact_sha256: probeSha,
      chunks: [
        {
          index: 0,
          relative_url: 'packs/self-test.db',
          size_bytes: 0,
          sha256: probeSha,
        },
      ],
      revoked_card_ids: [],
      revoked_pack_ids: [],
    },
  });
  const selfVerified = verifySignedPackManifest({
    manifest: signedProbe,
    publicKey: publicKeyPem,
  });
  if (!selfVerified) {
    throw new Error('Generated Ed25519 keypair failed round-trip verification');
  }

  writeFileSync(privateKeyPath, privateKeyPem, { encoding: 'utf8', mode: 0o600 });
  chmodSync(privateKeyPath, 0o600);
  writeFileSync(publicKeyPath, publicKeyPem, { encoding: 'utf8', mode: 0o644 });

  const dartDefinesExample = {
    NURAI_MANIFEST_BASE_URL: 'https://manifest.example.com',
    NURAI_CDN_BASE_URL: 'https://cdn.example.com',
    NURAI_FEEDBACK_URL: 'https://feedback.example.com',
    NURAI_SYNC_URL: 'https://sync.example.com',
    NURAI_RELEASE_CHANNEL: 'stable',
    NURAI_MANIFEST_PUBKEY_PEM: publicKeyPem,
  };
  writeFileSync(
    dartDefinesExamplePath,
    `${JSON.stringify(dartDefinesExample, null, 2)}\n`,
    { encoding: 'utf8', mode: 0o644 },
  );

  return {
    keyId: sanitizedKeyId,
    privateKeyPath,
    publicKeyPath,
    dartDefinesExamplePath,
    publicKeyPem,
    selfVerified,
  };
}
