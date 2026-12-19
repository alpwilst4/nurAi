import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import {
  R2_BUCKETS,
  WORKER_DIRS,
  buildCloudflareDeployPlan,
  validateDeployIsolationEnv,
  verifyModelChunksAgainstManifest,
} from '../../../scripts/release/deploy_cloudflare_stack.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const deployScript = resolve(here, '../../../scripts/release/deploy_cloudflare_stack.mjs');

test('deploy_cloudflare_stack --dry-run outputs 3 buckets and 3 workers without credentials', () => {
  const stdout = execFileSync(process.execPath, [deployScript, '--dry-run'], {
    encoding: 'utf8',
    env: { PATH: process.env.PATH ?? '' },
  });
  const parsed = JSON.parse(stdout) as {
    status: string;
    buckets: string[];
    workers: string[];
    steps: unknown[];
  };
  assert.equal(parsed.status, 'dry_run');
  assert.deepEqual(parsed.buckets, R2_BUCKETS);
  assert.deepEqual(parsed.workers, WORKER_DIRS);
  assert.equal(parsed.steps.length, 6);
});

test('deploy_cloudflare_stack --apply fails closed without dedicated account credentials', () => {
  const res = spawnSync(process.execPath, [deployScript, '--apply'], {
    encoding: 'utf8',
    env: { PATH: process.env.PATH ?? '' },
  });
  assert.notEqual(res.status, 0);
  assert.match(res.stderr, /CLOUDFLARE_ACCOUNT_ID/);
});

test('validateDeployIsolationEnv blocks deploying to NURAI_FORBIDDEN_CF_ACCOUNT_ID', () => {
  const forbidden = '0123456789abcdef0123456789abcdef';
  assert.throws(
    () =>
      validateDeployIsolationEnv({
        CLOUDFLARE_ACCOUNT_ID: forbidden.toUpperCase(),
        CLOUDFLARE_API_TOKEN: 'cf-token-xyz',
        NURAI_FORBIDDEN_CF_ACCOUNT_ID: forbidden,
      }),
    /NURAI_FORBIDDEN_CF_ACCOUNT_ID/,
  );

  const ok = validateDeployIsolationEnv({
    CLOUDFLARE_ACCOUNT_ID: forbidden,
    CLOUDFLARE_API_TOKEN: 'cf-token-xyz',
  });
  assert.equal(ok.accountId, forbidden);
  assert.equal(buildCloudflareDeployPlan().length, 6);
});

test('verifyModelChunksAgainstManifest validates SHA-256 and plans model chunk & revocations uploads', async () => {
  const workDir = mkdtempSync(join(tmpdir(), 'nurai-model-plan-'));
  try {
    const chunkBytes = Buffer.from('GGUF-MODEL-CHUNK-0');
    const chunkSha = createHash('sha256').update(chunkBytes).digest('hex');
    const chunkPath = join(workDir, 'chunk-000.bin');
    const manifestPath = join(workDir, 'model_manifest_signed.json');
    const revPath = join(workDir, 'revocations.json');
    writeFileSync(chunkPath, chunkBytes);
    writeFileSync(
      manifestPath,
      JSON.stringify({
        pack_id: 'qwen25-test',
        signature_base64: 'ZmFrZQ==',
        chunks: [
          {
            index: 0,
            relative_url: 'models/qwen25-test/chunk-000.bin',
            size_bytes: chunkBytes.length,
            sha256: chunkSha,
          },
        ],
      }),
    );
    writeFileSync(revPath, JSON.stringify({ revoked_pack_ids: [], revoked_card_ids: [] }));

    const verified = await verifyModelChunksAgainstManifest({
      modelManifestJson: manifestPath,
      modelChunksDir: workDir,
    });
    assert.equal(verified.verified.length, 1);

    const plan = buildCloudflareDeployPlan({
      modelManifestJson: manifestPath,
      modelChunksDir: workDir,
      revocationsJson: revPath,
      channel: 'stable',
      lang: 'tr',
    });
    const kinds = plan.map((s: { kind: string }) => s.kind);
    assert.ok(kinds.includes('r2_put_model_chunk'));
    assert.ok(kinds.includes('r2_put_model_manifest'));
    assert.ok(kinds.includes('r2_put_revocations'));

    // Tamper chunk and verify fail-closed SHA-256 guard
    writeFileSync(chunkPath, Buffer.from('TAMPERED-CHUNK-000'));
    await assert.rejects(
      verifyModelChunksAgainstManifest({
        modelManifestJson: manifestPath,
        modelChunksDir: workDir,
      }),
      /Chunk SHA-256 mismatch/,
    );
  } finally {
    rmSync(workDir, { recursive: true, force: true });
  }
});
