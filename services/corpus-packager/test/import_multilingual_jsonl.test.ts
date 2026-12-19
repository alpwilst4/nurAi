import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { buildSignedCorpusPack } from '../src/application/build_corpus_pack.ts';
import { importMultilingualJsonlToBundle } from '../src/application/import_multilingual_jsonl.ts';
import {
  generateEphemeralEd25519KeyPair,
  verifySignedPackManifest,
} from '../src/domain/ed25519_signer.ts';

const here = dirname(fileURLToPath(import.meta.url));
const schemaSqlPath = resolve(here, '../../../docs/database/corpus_pack.sql');

function writeJsonl(filePath: string, rows: ReadonlyArray<Record<string, unknown>>): void {
  mkdirSync(dirname(filePath), { recursive: true });
  writeFileSync(
    filePath,
    `${rows.map((r) => JSON.stringify(r)).join('\n')}\n`,
    'utf8',
  );
}

test('importMultilingualJsonlToBundle builds TR/AR/EN SQLite pack with alignments, lexicon, and fallback guards', () => {
  const workDir = mkdtempSync(join(tmpdir(), 'nurai-multiling-import-'));
  try {
    writeJsonl(join(workDir, 'tr', 'sections.jsonl'), [
      {
        id: 'sozler::k1::tr',
        book_slug: 'sozler',
        book_title: 'Sözler',
        unit: 'Birinci Söz',
        section_index: 1,
        section_title: 'Besmele',
        align_key: 'sozler::k1',
        section_id: 'sozler/d001/s001',
        lang: 'tr',
        is_fallback: false,
        text: 'Bismillah her hayrın başıdır; hakiki şükür ve tevekkül gerektir.',
      },
      {
        id: 'sozler::k2::tr',
        book_slug: 'sozler',
        book_title: 'Sözler',
        unit: 'İkinci Söz',
        section_index: 2,
        section_title: 'İman',
        align_key: 'sozler::k2',
        section_id: 'sozler/d002/s001',
        lang: 'tr',
        is_fallback: false,
        text: 'İman tevhidi, tevhid teslimi, teslim tevekkülü iktiza eder.',
      },
    ]);

    writeJsonl(join(workDir, 'ar', 'sections.jsonl'), [
      {
        id: 'sozler::k1::ar',
        book_slug: 'sozler',
        book_title: 'Sözler',
        unit: 'الكلمة الأولى',
        section_index: 1,
        section_title: 'البسملة',
        align_key: 'sozler::k1',
        section_id: 'sozler/d001/s001',
        lang: 'ar',
        is_fallback: false,
        text: 'بسم الله رأس كل خير.',
      },
      {
        id: 'sozler::k2::ar_fb',
        book_slug: 'sozler',
        book_title: 'Sözler',
        unit: 'İkinci Söz',
        section_index: 2,
        section_title: 'İman',
        align_key: 'sozler::k2',
        section_id: 'sozler/d002/s001',
        lang: 'ar',
        is_fallback: true,
        text: 'İman tevhidi, tevhid teslimi, teslim tevekkülü iktiza eder.',
      },
    ]);

    writeJsonl(join(workDir, 'en', 'sections.jsonl'), [
      {
        id: 'sozler::k1::en',
        book_slug: 'sozler',
        book_title: 'Sözler',
        unit: 'The First Word',
        section_index: 1,
        section_title: 'In the Name of God',
        align_key: 'sozler::k1',
        section_id: 'sozler/d001/s001',
        lang: 'en',
        is_fallback: false,
        text: 'In the Name of God is the start of all good.',
      },
      {
        id: 'sozler::k2::en_copy',
        book_slug: 'sozler',
        book_title: 'Sözler',
        unit: 'İkinci Söz',
        section_index: 2,
        section_title: 'İman',
        align_key: 'sozler::k2',
        section_id: 'sozler/d002/s001',
        lang: 'en',
        is_fallback: false,
        // Identical Turkish text accidentally left unmarked — must be excluded from alignments
        text: 'İman tevhidi, tevhid teslimi, teslim tevekkülü iktiza eder.',
      },
    ]);

    writeJsonl(join(workDir, 'ai_training', 'glossary.jsonl'), [
      {
        id: 'glossary::1',
        term: 'Tevekkül',
        category: 'istilah',
        definition_tr: 'Sebeplere riayet edip neticeyi Allah’a bırakmak.',
      },
    ]);

    writeJsonl(
      join(workDir, 'ai_training', 'terminology_alignment_tr_ar_en.jsonl'),
      [
        {
          term_tr: 'Tevekkül',
          term_ar: 'توكل',
          term_en: 'reliance on God',
          category: 'istilah',
          notes: 'Temel kavram',
        },
        {
          term_tr: 'İhlas',
          term_ar: 'إخلاص',
          term_en: 'sincerity',
          category: 'istilah',
          notes: 'Yalnız Allah rızası için amel etmek',
        },
      ],
    );

    const ontologyPath = resolve(here, '../ontology/situation_themes_tr.json');
    const bundle = importMultilingualJsonlToBundle({
      inputDir: workDir,
      packId: 'test-multiling-v1',
      manifestVersion: 1,
      publisherName: 'Test Yayınevi',
      publicationYear: 2026,
      licenseDocRef: 'LIC-MULTILING-TEST',
      validUntilUtc: '2035-01-01T00:00:00.000Z',
      ontologyJsonPath: ontologyPath,
    });

    assert.equal(bundle.works.length, 1);
    assert.equal(bundle.editions.length, 3);
    // 2 TR + 1 AR (fallback dropped) + 2 EN = 5 passages
    assert.equal(bundle.passages.length, 5);
    // Alignments: TR<->AR (k1) + TR<->EN (k1). k2 EN identical-copy is excluded.
    assert.equal(bundle.passage_alignments?.length, 2);
    assert.ok(
      bundle.passage_alignments?.every((a) => a.approval_status === 'candidate'),
    );
    assert.equal(bundle.lexicon.length, 2);
    assert.equal(bundle.situation_themes.length, 60);
    assert.ok(
      bundle.situation_themes.some((t) => t.passage_links.length > 0),
    );

    const outDir = join(workDir, 'out');
    const keys = generateEphemeralEd25519KeyPair();
    const res = buildSignedCorpusPack({
      bundle,
      schemaSqlPath,
      outDir,
      privateKeyPem: keys.privateKeyPem,
      keyId: 'test-multiling',
    });

    assert.equal(
      verifySignedPackManifest({
        manifest: res.manifest,
        publicKey: keys.publicKeyPem,
      }),
      true,
    );

    const db = new DatabaseSync(res.sqlitePath);
    try {
      const ftsHits = db
        .prepare(
          "SELECT passage_id FROM passages_fts WHERE passages_fts MATCH 'tevekkul'",
        )
        .all() as Array<{ passage_id: string }>;
      assert.ok(ftsHits.length >= 1);

      const alignments = db
        .prepare('SELECT approval_status FROM passage_alignments')
        .all() as Array<{ approval_status: string }>;
      assert.equal(alignments.length, 2);
      assert.ok(alignments.every((a) => a.approval_status === 'candidate'));

      const lexCount = db
        .prepare('SELECT COUNT(*) AS cnt FROM lexicon_entries')
        .get() as { cnt: number };
      assert.equal(lexCount.cnt, 2);

      const themeCount = db
        .prepare('SELECT COUNT(*) AS cnt FROM situation_themes')
        .get() as { cnt: number };
      assert.equal(themeCount.cnt, 60);

      const linkCount = db
        .prepare('SELECT COUNT(*) AS cnt FROM situation_passage_links')
        .get() as { cnt: number };
      assert.ok(linkCount.cnt > 0);
    } finally {
      db.close();
    }
  } finally {
    rmSync(workDir, { recursive: true, force: true });
  }
});

test('ontology linker prioritizes canonical high-density doctrinal passages and deduplicates anthology reprints', () => {
  const workDir = mkdtempSync(join(tmpdir(), 'nurai-ont-rank-'));
  try {
    const sharedHastalarText =
      'Ey biçare hasta! Merak etme, sabret. Senin hastalığın sana dert değil, belki bir nevi dermandır ve şifa kapısıdır. Sabır ve tevekkül ile musibet rahmete döner. '.repeat(
        3,
      );
    const giantChronicleText =
      `Tarihi hadise mukaddimesi. ${'Genel hatıralar ve mektuplar silsilesi içinde çeşitli olaylar anlatılır. '.repeat(350)} hastalık ve sabır bir cümlede geçer.`;

    writeJsonl(join(workDir, 'tr', 'sections.jsonl'), [
      {
        id: 't1',
        book_slug: 'tarihce_i_hayat',
        book_title: 'Tarihçe-i Hayat',
        unit: 'İlk Hayatı',
        section_index: 1,
        section_title: 'Uzun Kronik',
        align_key: 'chron::1',
        lang: 'tr',
        is_fallback: false,
        text: giantChronicleText,
      },
      {
        id: 'h1',
        book_slug: 'hastalar_risalesi',
        book_title: 'Hastalar Risalesi',
        unit: 'Yirmi Beşinci Lema',
        section_index: 1,
        section_title: 'Birinci Deva',
        align_key: 'hastalar::deva1',
        lang: 'tr',
        is_fallback: false,
        text: sharedHastalarText,
      },
      {
        id: 'h2-dup',
        book_slug: 'genclik_rehberi',
        book_title: 'Gençlik Rehberi',
        unit: 'Hastalar Bölümü',
        section_index: 2,
        section_title: 'Birinci Deva (Tekrar)',
        align_key: 'hastalar::deva1',
        lang: 'tr',
        is_fallback: false,
        text: sharedHastalarText,
      },
    ]);

    const ontologyPath = resolve(here, '../ontology/situation_themes_tr.json');
    const bundle = importMultilingualJsonlToBundle({
      inputDir: workDir,
      packId: 'test-ont-rank-v1',
      manifestVersion: 1,
      langs: ['tr'],
      publisherName: 'Test Yayınevi',
      publicationYear: 2026,
      licenseDocRef: 'LIC-TEST',
      validUntilUtc: '2035-01-01T00:00:00.000Z',
      ontologyJsonPath: ontologyPath,
    });

    const hastalikTheme = bundle.situation_themes.find(
      (t) => t.theme_code === 'hastalik_sabir',
    );
    assert.ok(hastalikTheme, 'hastalik_sabir theme must exist');
    assert.ok(hastalikTheme.passage_links.length >= 1);
    assert.equal(
      hastalikTheme.passage_links[0].passage_id,
      'TR-HASTALAR-RISALESI-00001',
    );
    const linkedIds = hastalikTheme.passage_links.map((l) => l.passage_id);
    assert.ok(
      !linkedIds.includes('TR-GENCLIK-REHBERI-00001'),
      'Duplicate anthology reprint sharing align_key/text must be deduplicated',
    );
  } finally {
    rmSync(workDir, { recursive: true, force: true });
  }
});

test('ontology linker enforces word boundaries for short terms like kin/ene', () => {
  const workDir = mkdtempSync(join(tmpdir(), 'nurai-ont-boundary-'));
  try {
    writeJsonl(join(workDir, 'tr', 'sections.jsonl'), [
      {
        id: 'b1',
        book_slug: 'sozler',
        book_title: 'Sözler',
        unit: 'Genel',
        section_index: 1,
        section_title: 'Lakin ve Mümkin',
        align_key: 'sozler::b1',
        lang: 'tr',
        is_fallback: false,
        text: 'Lakin her sene mümkin olan pek çok sıkıntı ve sakin haller geceleri geçer.',
      },
      {
        id: 'b2',
        book_slug: 'uhuvvet_risalesi',
        book_title: 'Uhuvvet Risalesi',
        unit: 'Yirmi İkinci Mektup',
        section_index: 1,
        section_title: 'Birinci Vecih',
        align_key: 'uhuvvet::b2',
        lang: 'tr',
        is_fallback: false,
        text: 'Ey ehl-i iman, mümin kardeşine kin ve adavet ve husumet beslemek caiz değildir, affetmek esastır.',
      },
    ]);

    const ontologyPath = resolve(here, '../ontology/situation_themes_tr.json');
    const bundle = importMultilingualJsonlToBundle({
      inputDir: workDir,
      packId: 'test-ont-boundary-v1',
      manifestVersion: 1,
      langs: ['tr'],
      publisherName: 'Test Yayınevi',
      publicationYear: 2026,
      licenseDocRef: 'LIC-TEST',
      validUntilUtc: '2035-01-01T00:00:00.000Z',
      ontologyJsonPath: ontologyPath,
    });

    const affetme = bundle.situation_themes.find((t) => t.theme_code === 'affetme_husumet');
    assert.ok(affetme);
    const linked = affetme.passage_links.map((l) => l.passage_id);
    assert.deepEqual(linked, ['TR-UHUVVET-RISALESI-00001']);
  } finally {
    rmSync(workDir, { recursive: true, force: true });
  }
});
