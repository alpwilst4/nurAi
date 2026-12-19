import { createPublicKey } from 'node:crypto';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { auditCorpusPackRights } from './application/audit_pack_rights.ts';
import {
  buildSignedCorpusPack,
  type CorpusSourceBundle,
  type PrecomputedEmbeddingsInput,
} from './application/build_corpus_pack.ts';
import { generateProductionEd25519KeypairFiles } from './application/generate_keypair_files.ts';
import { importMultilingualJsonlToBundle } from './application/import_multilingual_jsonl.ts';
import { importRawTextDirectoryToBundle } from './application/import_raw_corpus.ts';
import { signUnsignedManifestFile } from './application/sign_manifest_file.ts';
import {
  generateEphemeralEd25519KeyPair,
  verifySignedPackManifest,
} from './domain/ed25519_signer.ts';

function getArg(args: readonly string[], flag: string): string | undefined {
  const idx = args.indexOf(flag);
  if (idx >= 0 && idx + 1 < args.length) return args[idx + 1];
  return undefined;
}

const args = process.argv.slice(2);
const here = dirname(fileURLToPath(import.meta.url));
const repoRoot = resolve(here, '../../..');
const schemaSqlPath = resolve(repoRoot, 'docs/database/corpus_pack.sql');
const outDir = resolve(getArg(args, '--out') ?? resolve(here, '../out'));

const privateKeyPath = getArg(args, '--private-key-pem');
const publicKeyPath = getArg(args, '--public-key-pem');
const keyId = getArg(args, '--key-id') ?? 'dev-ephemeral-2026';

function resolveSigningKeys(): {
  privateKeyPem: string;
  publicKeyPem?: string;
} {
  if (privateKeyPath) {
    return {
      privateKeyPem: readFileSync(resolve(privateKeyPath), 'utf8'),
      publicKeyPem: publicKeyPath
        ? readFileSync(resolve(publicKeyPath), 'utf8')
        : undefined,
    };
  }
  const keys = generateEphemeralEd25519KeyPair();
  return {
    privateKeyPem: keys.privateKeyPem,
    publicKeyPem: keys.publicKeyPem,
  };
}

const signManifestArg = getArg(args, '--sign-manifest');
if (args.includes('--generate-keypair')) {
  const outKeyDir = resolve(
    getArg(args, '--out-key-dir') ?? resolve(repoRoot, 'release_keys'),
  );
  const generated = generateProductionEd25519KeypairFiles({
    outKeyDir,
    keyId: getArg(args, '--key-id') ?? 'prod-2026-01',
    overwrite: args.includes('--overwrite'),
  });
  console.log(
    JSON.stringify(
      {
        status: 'ok',
        mode: 'generate-keypair',
        keyId: generated.keyId,
        privateKeyPath: generated.privateKeyPath,
        publicKeyPath: generated.publicKeyPath,
        dartDefinesExamplePath: generated.dartDefinesExamplePath,
        selfVerified: generated.selfVerified,
      },
      null,
      2,
    ),
  );
  process.exit(0);
}

const auditRightsArg = getArg(args, '--audit-rights');
if (auditRightsArg) {
  const report = auditCorpusPackRights({
    sqlitePath: resolve(auditRightsArg),
    requireProductionSignoff: args.includes('--require-production-signoff'),
  });
  console.log(JSON.stringify(report, null, 2));
  process.exit(report.passed ? 0 : 1);
}

if (signManifestArg) {
  const unsignedManifestPath = resolve(signManifestArg);
  const defaultOutManifest = unsignedManifestPath.includes('_unsigned.json')
    ? unsignedManifestPath.replace('_unsigned.json', '_signed.json')
    : resolve(dirname(unsignedManifestPath), 'manifest.signed.json');
  const outManifestPath = resolve(getArg(args, '--out-manifest') ?? defaultOutManifest);
  const { privateKeyPem, publicKeyPem } = resolveSigningKeys();
  const signed = signUnsignedManifestFile({
    unsignedManifestPath,
    outManifestPath,
    privateKeyPem,
    publicKeyPem,
    keyId,
  });
  console.log(
    JSON.stringify(
      {
        status: 'ok',
        mode: 'sign-manifest',
        manifestPath: signed.manifestPath,
        packId: signed.manifest.pack_id,
        keyId: signed.manifest.key_id,
        fullArtifactSha256: signed.manifest.full_artifact_sha256,
        chunkCount: signed.manifest.chunks.length,
        ed25519Verified: signed.ed25519Verified,
      },
      null,
      2,
    ),
  );
  process.exit(0);
}

let bundle: CorpusSourceBundle;
const importMultilingualDir = getArg(args, '--import-multilingual-dir');
const importDir = getArg(args, '--import-dir');
if (importMultilingualDir) {
  const langsRaw = getArg(args, '--langs');
  const maxBooksRaw = getArg(args, '--max-books');
  const ontologyJson = getArg(args, '--ontology-json');
  bundle = importMultilingualJsonlToBundle({
    inputDir: resolve(importMultilingualDir),
    packId: getArg(args, '--pack-id') ?? 'tr-ar-en-authored-v1',
    manifestVersion: Number(getArg(args, '--manifest-version') ?? '1'),
    langs: langsRaw
      ? langsRaw.split(',').map((s) => s.trim()).filter(Boolean)
      : undefined,
    maxBooks: maxBooksRaw ? Number(maxBooksRaw) : undefined,
    ontologyJsonPath: ontologyJson ? resolve(ontologyJson) : undefined,
    publisherName: getArg(args, '--publisher') ?? 'Yetkili Yayınevi',
    publicationYear: Number(getArg(args, '--year') ?? '2026'),
    licenseDocRef: getArg(args, '--license-ref') ?? 'AUTHOR-DIRECT-GRANT-2026',
    validUntilUtc: getArg(args, '--valid-until') ?? '2035-01-01T00:00:00.000Z',
    allowModelTraining: args.includes('--allow-training'),
    allowAudioSynthesis: args.includes('--allow-audio'),
    includeSupplemental: args.includes('--include-supplemental'),
  });
} else if (importDir) {
  bundle = importRawTextDirectoryToBundle({
    inputDir: resolve(importDir),
    packId: getArg(args, '--pack-id') ?? 'tr-authored-v1',
    manifestVersion: Number(getArg(args, '--manifest-version') ?? '1'),
    langCode: getArg(args, '--lang') ?? 'tr',
    publisherName: getArg(args, '--publisher') ?? 'Yetkili Yayınevi',
    publicationYear: Number(getArg(args, '--year') ?? '2026'),
    licenseDocRef: getArg(args, '--license-ref') ?? 'AUTHOR-DIRECT-GRANT-2026',
    validUntilUtc: getArg(args, '--valid-until') ?? '2035-01-01T00:00:00.000Z',
    allowModelTraining: args.includes('--allow-training'),
    allowAudioSynthesis: args.includes('--allow-audio'),
  });
} else {
  const fixturePath = resolve(
    getArg(args, '--input') ?? resolve(here, '../fixtures/synthetic_corpus.json'),
  );
  bundle = JSON.parse(readFileSync(fixturePath, 'utf8')) as CorpusSourceBundle;
}

const exportBundleJsonArg = getArg(args, '--export-bundle-json');
const exportBundleOnly = args.includes('--export-bundle-only');
let exportedBundlePath: string | undefined;
if (exportBundleJsonArg) {
  exportedBundlePath = resolve(exportBundleJsonArg);
  mkdirSync(dirname(exportedBundlePath), { recursive: true });
  writeFileSync(exportedBundlePath, `${JSON.stringify(bundle, null, 2)}\n`, 'utf8');
}

if (exportBundleOnly) {
  if (!exportedBundlePath) {
    throw new Error('--export-bundle-only requires --export-bundle-json <path>');
  }
  console.log(
    JSON.stringify(
      {
        status: 'ok',
        mode: 'export-bundle-only',
        bundlePath: exportedBundlePath,
        works: bundle.works.length,
        editions: bundle.editions.length,
        passages: bundle.passages.length,
        alignments: bundle.passage_alignments?.length ?? 0,
        lexicon: bundle.lexicon.length,
        themes: bundle.situation_themes.length,
      },
      null,
      2,
    ),
  );
  process.exit(0);
}

const embeddingsPath = getArg(args, '--embeddings-json');
const precomputedEmbeddings = embeddingsPath
  ? (JSON.parse(
      readFileSync(resolve(embeddingsPath), 'utf8'),
    ) as PrecomputedEmbeddingsInput)
  : undefined;

const { privateKeyPem, publicKeyPem } = resolveSigningKeys();

const result = buildSignedCorpusPack({
  bundle,
  schemaSqlPath,
  outDir,
  privateKeyPem,
  keyId,
  precomputedEmbeddings,
});

const verifierKey = publicKeyPem ?? createPublicKey(privateKeyPem);
const verified = verifySignedPackManifest({
  manifest: result.manifest,
  publicKey: verifierKey,
});

if (!verified) {
  throw new Error('Ed25519 self-verification failed!');
}

console.log(
  JSON.stringify(
    {
      status: 'ok',
      sqlitePath: result.sqlitePath,
      manifestPath: result.manifestPath,
      ...(exportedBundlePath ? { bundlePath: exportedBundlePath } : {}),
      works: bundle.works.length,
      editions: bundle.editions.length,
      passages: result.passageCount,
      alignments: bundle.passage_alignments?.length ?? 0,
      lexicon: bundle.lexicon.length,
      themes: bundle.situation_themes.length,
      themeLinks: bundle.situation_themes.reduce(
        (acc, t) => acc + t.passage_links.length,
        0,
      ),
      embeddingModelRev:
        precomputedEmbeddings?.embedding_model_rev ?? 'hashed-trigram-int8-v1',
      artifactSha256: result.manifest.full_artifact_sha256,
      ed25519Verified: verified,
    },
    null,
    2,
  ),
);
