import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import type { SignedPackManifest } from '@nurai/shared-contracts';
import { signUnsignedManifestFile } from '../src/application/sign_manifest_file.ts';
import {
  generateEphemeralEd25519KeyPair,
  sha256Hex,
  verifySignedPackManifest,
} from '../src/domain/ed25519_signer.ts';

const here = dirname(fileURLToPath(import.meta.url));
const cliPath = resolve(here, '../src/cli.ts');

test('signUnsignedManifestFile signs and self-verifies model chunk manifest', () => {
  const workDir = mkdtempSync(join(tmpdir(), 'nurai-sign-manifest-'));
  try {
    const unsignedPath = join(workDir, 'model_manifest_unsigned.json');
    const signedPath = join(workDir, 'nested/model_manifest_signed.json');
    const fakeSha = sha256Hex('fake-gguf-payload');

    writeFileSync(
      unsignedPath,
      JSON.stringify({
        manifest_version: 2026122001,
        pack_id: 'qwen35-2b-risale-v1',
        channel: 'stable',
        lang_code: 'tr',
        min_app_version: '1.0.0',
        issued_at_utc: '2026-12-18T00:00:00Z',
        expires_at_utc: '2027-06-16T00:00:00Z',
        full_artifact_sha256: fakeSha,
        chunks: [
          {
            index: 0,
            relative_url: 'models/qwen35-2b-risale-v1/chunk-000.bin',
            size_bytes: 128,
            sha256: fakeSha,
          },
        ],
        revoked_card_ids: [],
        revoked_pack_ids: [],
      }),
      'utf8',
    );

    const keys = generateEphemeralEd25519KeyPair();
    const res = signUnsignedManifestFile({
      unsignedManifestPath: unsignedPath,
      outManifestPath: signedPath,
      privateKeyPem: keys.privateKeyPem,
      publicKeyPem: keys.publicKeyPem,
      keyId: 'test-release-key-1',
    });

    assert.equal(res.ed25519Verified, true);
    assert.equal(res.manifest.signature_alg, 'Ed25519');
    assert.equal(res.manifest.key_id, 'test-release-key-1');
    const diskManifest = JSON.parse(readFileSync(signedPath, 'utf8')) as SignedPackManifest;
    assert.equal(
      verifySignedPackManifest({ manifest: diskManifest, publicKey: keys.publicKeyPem }),
      true,
    );
  } finally {
    rmSync(workDir, { recursive: true, force: true });
  }
});

test('signUnsignedManifestFile rejects invalid manifest schema', () => {
  const workDir = mkdtempSync(join(tmpdir(), 'nurai-sign-invalid-'));
  try {
    const badPath = join(workDir, 'bad.json');
    writeFileSync(
      badPath,
      JSON.stringify({
        manifest_version: 1,
        pack_id: 'bad-pack',
        channel: 'stable',
        lang_code: 'tr',
        min_app_version: '1.0.0',
        issued_at_utc: '2026-12-18T00:00:00Z',
        expires_at_utc: '2027-06-16T00:00:00Z',
        full_artifact_sha256: 'not-a-sha256',
        chunks: [],
        revoked_card_ids: [],
        revoked_pack_ids: [],
      }),
      'utf8',
    );
    const keys = generateEphemeralEd25519KeyPair();
    assert.throws(
      () =>
        signUnsignedManifestFile({
          unsignedManifestPath: badPath,
          outManifestPath: join(workDir, 'out.json'),
          privateKeyPem: keys.privateKeyPem,
          keyId: 'k1',
        }),
      /full_artifact_sha256/,
    );
  } finally {
    rmSync(workDir, { recursive: true, force: true });
  }
});

test('CLI supports --export-bundle-json --export-bundle-only and --sign-manifest', () => {
  const workDir = mkdtempSync(join(tmpdir(), 'nurai-cli-export-'));
  try {
    const corpusDir = join(workDir, 'corpus');
    const trDir = join(corpusDir, 'tr');
    const aiDir = join(corpusDir, 'ai_training');
    const outDir = join(workDir, 'pack_out');
    mkdirSync(trDir, { recursive: true });
    mkdirSync(aiDir, { recursive: true });

    writeFileSync(
      join(trDir, 'sections.jsonl'),
      `${JSON.stringify({
        id: 'sozler::001',
        book_slug: 'sozler',
        book_title: 'Sözler',
        unit: 'Birinci Söz',
        section_title: 'Besmele',
        section_id: 'sec-1',
        section_index: 1,
        align_key: 'ak-1',
        text: 'Bismillah her hayrın başıdır.',
        is_fallback: false,
      })}\n`,
      'utf8',
    );
    writeFileSync(join(aiDir, 'glossary.jsonl'), '', 'utf8');

    const bundleJsonPath = join(workDir, 'exported_bundle.json');
    const exportStdout = execFileSync(
      process.execPath,
      [
        cliPath,
        '--import-multilingual-dir',
        corpusDir,
        '--langs',
        'tr',
        '--out',
        outDir,
        '--export-bundle-json',
        bundleJsonPath,
        '--export-bundle-only',
      ],
      { encoding: 'utf8' },
    );
    const exportSummary = JSON.parse(exportStdout) as {
      status: string;
      mode: string;
      passages: number;
    };
    assert.equal(exportSummary.status, 'ok');
    assert.equal(exportSummary.mode, 'export-bundle-only');
    assert.equal(exportSummary.passages, 1);
    assert.equal(existsSync(bundleJsonPath), true);
    assert.equal(existsSync(outDir), false);

    // Also verify --sign-manifest CLI mode with explicit PEM key pair
    const keys = generateEphemeralEd25519KeyPair();
    const privPemPath = join(workDir, 'priv.pem');
    const pubPemPath = join(workDir, 'pub.pem');
    writeFileSync(privPemPath, keys.privateKeyPem, 'utf8');
    writeFileSync(pubPemPath, keys.publicKeyPem, 'utf8');

    const unsignedPath = join(workDir, 'model_manifest_unsigned.json');
    const signedOutPath = join(workDir, 'model_manifest_signed.json');
    const chunkSha = sha256Hex('chunk-bytes');
    writeFileSync(
      unsignedPath,
      JSON.stringify({
        manifest_version: 2,
        pack_id: 'model-v2',
        channel: 'stable',
        lang_code: 'tr',
        min_app_version: '1.0.0',
        issued_at_utc: '2026-12-18T00:00:00Z',
        expires_at_utc: '2027-06-16T00:00:00Z',
        full_artifact_sha256: chunkSha,
        chunks: [
          {
            index: 0,
            relative_url: 'models/model-v2/chunk-000.bin',
            size_bytes: 11,
            sha256: chunkSha,
          },
        ],
        revoked_card_ids: [],
        revoked_pack_ids: [],
      }),
      'utf8',
    );

    const signStdout = execFileSync(
      process.execPath,
      [
        cliPath,
        '--sign-manifest',
        unsignedPath,
        '--out-manifest',
        signedOutPath,
        '--private-key-pem',
        privPemPath,
        '--public-key-pem',
        pubPemPath,
        '--key-id',
        'prod-key-2026',
      ],
      { encoding: 'utf8' },
    );
    const signSummary = JSON.parse(signStdout) as {
      status: string;
      mode: string;
      ed25519Verified: boolean;
      keyId: string;
    };
    assert.equal(signSummary.status, 'ok');
    assert.equal(signSummary.mode, 'sign-manifest');
    assert.equal(signSummary.ed25519Verified, true);
    assert.equal(signSummary.keyId, 'prod-key-2026');
  } finally {
    rmSync(workDir, { recursive: true, force: true });
  }
});
