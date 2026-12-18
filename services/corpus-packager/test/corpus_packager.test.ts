import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import {
  buildSignedCorpusPack,
  type CorpusSourceBundle,
} from '../src/application/build_corpus_pack.ts';
import {
  generateEphemeralEd25519KeyPair,
  verifySignedPackManifest,
} from '../src/domain/ed25519_signer.ts';
import { RightsComplianceError } from '../src/domain/rights_gate.ts';
import { normalizeForSearch } from '../src/domain/turkish_normalizer.ts';

const here = dirname(fileURLToPath(import.meta.url));
const repoRoot = resolve(here, '../../..');
const fixturePath = resolve(here, '../fixtures/synthetic_corpus.json');
const schemaSqlPath = resolve(repoRoot, 'docs/database/corpus_pack.sql');

test('normalizes Turkish I/İ/ı/i, circumflexes, and apostrophes (ye\'s -> yes)', () => {
  assert.equal(normalizeForSearch("Ye's ve Şuâlar — İktisat"), 'yes ve sualar iktisat');
});

test('rights gate blocks packaging when edition lacks signed license permission', () => {
  const bundle = JSON.parse(readFileSync(fixturePath, 'utf8')) as CorpusSourceBundle;
  const unlicensedBundle: CorpusSourceBundle = {
    ...bundle,
    rights: [
      {
        ...bundle.rights[0]!,
        allow_offline_copy: false,
      },
    ],
  };

  const keys = generateEphemeralEd25519KeyPair();
  const tmp = mkdtempSync(join(tmpdir(), 'nurai-pack-unlicensed-'));
  try {
    assert.throws(
      () =>
        buildSignedCorpusPack({
          bundle: unlicensedBundle,
          schemaSqlPath,
          outDir: tmp,
          privateKeyPem: keys.privateKeyPem,
          keyId: 'test-key',
        }),
      RightsComplianceError,
    );
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test('builds real SQLite+FTS5 corpus pack, passes FTS5 query, and validates Ed25519 signature + tamper detection', () => {
  const bundle = JSON.parse(readFileSync(fixturePath, 'utf8')) as CorpusSourceBundle;
  const keys = generateEphemeralEd25519KeyPair();
  const tmp = mkdtempSync(join(tmpdir(), 'nurai-pack-'));

  try {
    const res = buildSignedCorpusPack({
      bundle,
      schemaSqlPath,
      outDir: tmp,
      privateKeyPem: keys.privateKeyPem,
      keyId: 'test-key-2026',
    });

    assert.equal(res.passageCount, 4);
    assert.equal(
      verifySignedPackManifest({
        manifest: res.manifest,
        publicKey: keys.publicKeyPem,
      }),
      true,
    );

    // Tampering with manifest SHA-256 must break Ed25519 verification
    const tampered = {
      ...res.manifest,
      full_artifact_sha256: '0'.repeat(64),
    };
    assert.equal(
      verifySignedPackManifest({
        manifest: tampered,
        publicKey: keys.publicKeyPem,
      }),
      false,
    );

    // Verify FTS5 normalized Turkish query ("tevekkul" & "yes") and situation_themes join
    const db = new DatabaseSync(res.sqlitePath);
    try {
      const ftsHits = db
        .prepare(
          `SELECT p.passage_id, p.page_ref, p.sha256_utf8
           FROM passages_fts f
           JOIN passages p ON p.passage_id = f.passage_id
           WHERE passages_fts MATCH ?`,
        )
        .all('yes') as Array<{ passage_id: string; page_ref: string; sha256_utf8: string }>;
      assert.equal(ftsHits.length, 1);
      assert.equal(ftsHits[0]?.passage_id, 'SYN-TR-YEIS-001');
      assert.equal(ftsHits[0]?.sha256_utf8.length, 64);

      const themeHits = db
        .prepare(
          `SELECT st.theme_code, spl.passage_id, vbc.card_id
           FROM situation_themes st
           JOIN situation_passage_links spl ON spl.theme_code = st.theme_code
           LEFT JOIN verified_bridge_cards vbc ON vbc.theme_code = st.theme_code
           WHERE st.theme_code = ?`,
        )
        .all('umutsuzluk_basarisizlik') as Array<{
          theme_code: string;
          passage_id: string;
          card_id: string;
        }>;
      assert.equal(themeHits.length, 1);
      assert.equal(themeHits[0]?.card_id, 'CARD-YEIS-001');
    } finally {
      db.close();
    }
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test('R47: rejects approved cross-language alignment when target text is identical Turkish fallback', () => {
  const bundle = JSON.parse(readFileSync(fixturePath, 'utf8')) as CorpusSourceBundle;
  const badBundle: CorpusSourceBundle = {
    ...bundle,
    passages: bundle.passages.map((p) =>
      p.passage_id === 'SYN-EN-YEIS-001'
        ? { ...p, original_text: bundle.passages[0]!.original_text }
        : p,
    ),
  };

  const keys = generateEphemeralEd25519KeyPair();
  const tmp = mkdtempSync(join(tmpdir(), 'nurai-pack-r47-'));
  try {
    assert.throws(
      () =>
        buildSignedCorpusPack({
          bundle: badBundle,
          schemaSqlPath,
          outDir: tmp,
          privateKeyPem: keys.privateKeyPem,
          keyId: 'test-key',
        }),
      /R47 violation/,
    );
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});
