import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { dirname, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import {
  R2_BUCKETS,
  WORKER_DIRS,
  buildCloudflareDeployPlan,
  validateDeployIsolationEnv,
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
