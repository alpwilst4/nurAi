import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { createReadStream, existsSync, mkdtempSync, readFileSync, rmSync, statSync } from 'node:fs';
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

function sha256FileSync(filePath) {
  const buf = readFileSync(filePath);
  return createHash('sha256').update(buf).digest('hex');
}

async function sha256FileStream(filePath) {
  return new Promise((resolveHash, rejectHash) => {
    const hash = createHash('sha256');
    const stream = createReadStream(filePath);
    stream.on('data', (chunk) => hash.update(chunk));
    stream.on('error', rejectHash);
    stream.on('end', () => resolveHash(hash.digest('hex')));
  });
}

export async function verifyModelChunksAgainstManifest({
  modelManifestJson,
  modelChunksDir,
}) {
  const manifestPath = resolve(modelManifestJson);
  const chunksDir = resolve(modelChunksDir);
  const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));
  if (!manifest.signature_base64 || !Array.isArray(manifest.chunks) || manifest.chunks.length === 0) {
    throw new Error('Model manifest must be signed and list at least one chunk.');
  }

  const verified = [];
  for (const chunk of manifest.chunks) {
    const fileName = basename(String(chunk.relative_url ?? ''));
    const localPath = join(chunksDir, fileName);
    if (!existsSync(localPath)) {
      throw new Error(`Missing model chunk file: ${localPath}`);
    }
    const stat = statSync(localPath);
    if (stat.size !== chunk.size_bytes) {
      throw new Error(
        `Chunk size mismatch for ${fileName}: expected ${chunk.size_bytes}, got ${stat.size}`,
      );
    }
    const actualSha =
      stat.size > 32 * 1024 * 1024
        ? await sha256FileStream(localPath)
        : sha256FileSync(localPath);
    if (actualSha.toLowerCase() !== String(chunk.sha256).toLowerCase()) {
      throw new Error(
        `Chunk SHA-256 mismatch for ${fileName}: expected ${chunk.sha256}, got ${actualSha}`,
      );
    }
    verified.push({
      relativeUrl: String(chunk.relative_url),
      localPath,
      sizeBytes: stat.size,
      sha256: actualSha,
    });
  }
  return { manifest, verified };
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
        '--content-type',
        'application/octet-stream',
        '--cache-control',
        'public, max-age=31536000, immutable',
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
        '--content-type',
        'application/json; charset=utf-8',
        '--remote',
      ],
    });
  }

  if (opts.modelManifestJson && opts.modelChunksDir) {
    const modelManifestPath = resolve(opts.modelManifestJson);
    const chunksDir = resolve(opts.modelChunksDir);
    const manifest = JSON.parse(readFileSync(modelManifestPath, 'utf8'));
    for (const chunk of manifest.chunks ?? []) {
      const rel = String(chunk.relative_url).replace(/^\/+/, '');
      const localPath = join(chunksDir, basename(rel));
      steps.push({
        kind: 'r2_put_model_chunk',
        cwd: repoRoot,
        cmd: 'npx',
        args: [
          'wrangler',
          'r2',
          'object',
          'put',
          `nurai-signed-packs/${rel}`,
          '--file',
          localPath,
          '--content-type',
          'application/octet-stream',
          '--cache-control',
          'public, max-age=31536000, immutable',
          '--remote',
        ],
      });
    }
    steps.push({
      kind: 'r2_put_model_manifest',
      cwd: repoRoot,
      cmd: 'npx',
      args: [
        'wrangler',
        'r2',
        'object',
        'put',
        `nurai-signed-packs/manifests/models/${channel}/${lang}/manifest.json`,
        '--file',
        modelManifestPath,
        '--content-type',
        'application/json; charset=utf-8',
        '--remote',
      ],
    });
  }

  if (opts.revocationsJson) {
    const revPath = resolve(opts.revocationsJson);
    steps.push({
      kind: 'r2_put_revocations',
      cwd: repoRoot,
      cmd: 'npx',
      args: [
        'wrangler',
        'r2',
        'object',
        'put',
        'nurai-signed-packs/manifests/revocations.json',
        '--file',
        revPath,
        '--content-type',
        'application/json; charset=utf-8',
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

async function main() {
  const args = process.argv.slice(2);
  const apply = args.includes('--apply');
  const packDb = getArg(args, '--pack-db');
  const manifestJson = getArg(args, '--manifest-json');
  const modelManifestJson = getArg(args, '--model-manifest-json');
  const modelChunksDir = getArg(args, '--model-chunks-dir');
  const revocationsJson = getArg(args, '--revocations-json');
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

  if (modelManifestJson && modelChunksDir) {
    await verifyModelChunksAgainstManifest({ modelManifestJson, modelChunksDir });
  }

  const plan = buildCloudflareDeployPlan({
    packDb,
    manifestJson,
    modelManifestJson,
    modelChunksDir,
    revocationsJson,
    channel,
    lang,
  });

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
  await main();
}
