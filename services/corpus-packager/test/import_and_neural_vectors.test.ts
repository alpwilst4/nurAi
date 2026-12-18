import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { buildSignedCorpusPack } from '../src/application/build_corpus_pack.ts';
import { importRawTextDirectoryToBundle } from '../src/application/import_raw_corpus.ts';
import { generateEphemeralEd25519KeyPair } from '../src/domain/ed25519_signer.ts';

const here = dirname(fileURLToPath(import.meta.url));
const schemaSqlPath = resolve(here, '../../../docs/database/corpus_pack.sql');

test('importRawTextDirectoryToBundle + buildSignedCorpusPack indexes neural 256-dim INT8 embeddings', () => {
  const workDir = mkdtempSync(join(tmpdir(), 'nurai-raw-import-'));
  try {
    const booksDir = join(workDir, 'books');
    const outDir = join(workDir, 'out');
    mkdtempSync(join(workDir, 'dummy'));
    writeFileSync(
      join(workDir, 'sozler_ornek.md'),
      [
        '## Birinci Bölüm',
        '',
        'İlk paragraf metni burada yer alır.',
        '',
        '## İkinci Bölüm',
        '',
        'İkinci paragraf tevekkül ve sabır konusunu işler.',
      ].join('\n'),
      'utf8',
    );

    const bundle = importRawTextDirectoryToBundle({
      inputDir: workDir,
      packId: 'tr-raw-import-v1',
      manifestVersion: 1,
      langCode: 'tr',
      publisherName: 'Yetkili Test Yayınevi',
      publicationYear: 2026,
      licenseDocRef: 'LIC-TEST-2026',
      validUntilUtc: '2035-01-01T00:00:00.000Z',
    });

    assert.equal(bundle.works.length, 1);
    assert.equal(bundle.passages.length, 2);
    assert.equal(bundle.passages[0]?.chapter_path, 'Birinci Bölüm');
    assert.equal(bundle.passages[1]?.chapter_path, 'İkinci Bölüm');

    // Supply precomputed neural embeddings matching multilingual-e5-small-int8-256
    const fakeVec = new Int8Array(256);
    fakeVec[0] = 90;
    fakeVec[1] = -40;
    const vecB64 = Buffer.from(fakeVec.buffer).toString('base64');

    const keys = generateEphemeralEd25519KeyPair();
    const res = buildSignedCorpusPack({
      bundle,
      schemaSqlPath,
      outDir,
      privateKeyPem: keys.privateKeyPem,
      keyId: 'test-neural',
      precomputedEmbeddings: {
        embedding_model_rev: 'multilingual-e5-small-int8-256',
        dimensions: 256,
        vectors_b64: {
          [bundle.passages[0]!.passage_id]: vecB64,
          [bundle.passages[1]!.passage_id]: vecB64,
        },
      },
    });

    const db = new DatabaseSync(res.sqlitePath);
    try {
      const rows = db
        .prepare('SELECT embedding_model_rev, dimensions FROM passage_vectors_meta')
        .all() as Array<{ embedding_model_rev: string; dimensions: number }>;
      assert.equal(rows.length, 2);
      assert.equal(rows[0]?.embedding_model_rev, 'multilingual-e5-small-int8-256');
      assert.equal(rows[0]?.dimensions, 256);
    } finally {
      db.close();
    }
    void booksDir;
  } finally {
    rmSync(workDir, { recursive: true, force: true });
  }
});
