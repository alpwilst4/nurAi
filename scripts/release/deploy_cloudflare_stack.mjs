import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { auditCorpusPackRights } from '../../services/corpus-packager/src/application/audit_pack_rights.ts';

const here = dirname(fileURLToPath(import.meta.url));
const repoRoot = resolve(here, '../..');

export const R2_BUCKETS = [
  'nurai-signed-packs',
  'nurai-zero-pii-feedback',
  'nurai-e2ee-blind-vaults',
];

export const WORKER_DIRS = [
  'services/catalog-manifest-worker',
  'services/feedback-intake-worker',
  'services/e2ee-sync-worker',
];

export function validateDeployIsolationEnv(env) {
  const accountId = (env.CLOUDFLARE_ACCOUNT_ID ?? '').trim();
  const apiToken = (env.CLOUDFLARE_API_TOKEN ?? '').trim();
  const forbiddenId = (env.NURAI_FORBIDDEN_CF_ACCOUNT_ID ?? '').trim();

  if (!/^[a-f0-9]{32}$/i.test(accountId)) {
    throw new Error(
      'Missing or invalid CLOUDFLARE_ACCOUNT_ID (expected 32-char hex ID for your dedicated release account).',
    );
  }
  if (!apiToken) {
    throw new Error(
      'Missing CLOUDFLARE_API_TOKEN: --apply refuses to fall back to cached Wrangler OAuth credentials.',
    );
  }
  if (forbiddenId && accountId.toLowerCase() === forbiddenId.toLowerCase()) {
    throw new Error(
      `Refusing deploy: CLOUDFLARE_ACCOUNT_ID matches NURAI_FORBIDDEN_CF_ACCOUNT_ID (${forbiddenId}).`,
    );
  }

  return { accountId, apiToken };
}

export function buildCloudflareDeployPlan(opts = {}) {
  const channel = opts.channel ?? 'stable';
  const lang = opts.lang ?? 'tr';
  const steps = [];

  for (const bucket of R2_BUCKETS) {
    steps.push({
      kind: 'r2_bucket_create',
      cwd: repoRoot,
      cmd: 'npx',
      args: ['wrangler', 'r2', 'bucket', 'create', bucket],
    });
  }

  for (const workerDir of WORKER_DIRS) {
    steps.push({
      kind: 'worker_deploy',
      cwd: resolve(repoRoot, workerDir),
      cmd: 'npx',
      args: ['wrangler', 'deploy'],
    });
  }

  if (opts.packDb) {
    const dbPath = resolve(opts.packDb);
    const dbName = basename(dbPath);
    const packId = dbName.replace(/\.db$/i, '');
    steps.push({
      kind: 'r2_put_pack',
      cwd: repoRoot,
      cmd: 'npx',
      args: [
        'wrangler',
        'r2',
        'object',
        'put',
        `nurai-signed-packs/packs/${packId}/${dbName}`,
        '--file',
        dbPath,
        '--remote',
      ],
    });
  }

  if (opts.manifestJson) {
    const manifestPath = resolve(opts.manifestJson);
    steps.push({
      kind: 'r2_put_manifest',
      cwd: repoRoot,
      cmd: 'npx',
      args: [
        'wrangler',
        'r2',
        'object',
        'put',
        `nurai-signed-packs/manifests/${channel}/${lang}/manifest.json`,
        '--file',
        manifestPath,
        '--remote',
      ],
    });
  }

  return steps;
}

function getArg(args, flag) {
  const idx = args.indexOf(flag);
  if (idx >= 0 && idx + 1 < args.length) return args[idx + 1];
  return undefined;
}

function main() {
  const args = process.argv.slice(2);
  const apply = args.includes('--apply');
  const packDb = getArg(args, '--pack-db');
  const manifestJson = getArg(args, '--manifest-json');
  const channel = getArg(args, '--channel') ?? 'stable';
  const lang = getArg(args, '--lang') ?? 'tr';

  if (packDb) {
    const audit = auditCorpusPackRights({
      sqlitePath: resolve(packDb),
      requireProductionSignoff: true,
    });
    if (!audit.passed) {
      console.error(JSON.stringify({ status: 'blocked', audit }, null, 2));
      process.exit(1);
    }
  }

  const plan = buildCloudflareDeployPlan({ packDb, manifestJson, channel, lang });

  if (!apply) {
    console.log(
      JSON.stringify(
        {
          status: 'dry_run',
          isolationGuarantee:
            'No Cloudflare API calls made; --apply requires CLOUDFLARE_ACCOUNT_ID + CLOUDFLARE_API_TOKEN and isolates XDG_CONFIG_HOME.',
          buckets: R2_BUCKETS,
          workers: WORKER_DIRS,
          steps: plan,
        },
        null,
        2,
      ),
    );
    return;
  }

  const { accountId, apiToken } = validateDeployIsolationEnv(process.env);
  const isolatedConfigHome = mkdtempSync(join(tmpdir(), 'nurai-cf-isolated-'));
  try {
    const isolatedEnv = {
      ...process.env,
      CLOUDFLARE_ACCOUNT_ID: accountId,
      CLOUDFLARE_API_TOKEN: apiToken,
      XDG_CONFIG_HOME: isolatedConfigHome,
    };

    for (const step of plan) {
      try {
        execFileSync(step.cmd, step.args, {
          cwd: step.cwd,
          env: isolatedEnv,
          stdio: 'inherit',
        });
      } catch (err) {
        if (step.kind === 'r2_bucket_create') {
          // Bucket may already exist on idempotent re-runs
          continue;
        }
        throw err;
      }
    }
  } finally {
    rmSync(isolatedConfigHome, { recursive: true, force: true });
  }
}

if (
  process.argv[1] &&
  import.meta.url === pathToFileURL(resolve(process.argv[1])).href
) {
  main();
}
