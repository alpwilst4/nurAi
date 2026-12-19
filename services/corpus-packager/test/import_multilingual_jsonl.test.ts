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

test('importMultilingualJsonlToBundle ingests supplemental Evrad, Talikat, and complete AR/EN books safely', () => {
  const workDir = mkdtempSync(join(tmpdir(), 'nurai-supp-import-'));
  try {
    writeJsonl(join(workDir, 'tr', 'sections.jsonl'), [
      {
        id: 'sozler::1',
        book_slug: 'sozler',
        book_title: 'Sözler',
        unit: 'Birinci Söz',
        section_index: 1,
        section_title: 'Besmele',
        align_key: 'sozler::1',
        lang: 'tr',
        is_fallback: false,
        text: 'Bismillah her hayrın başıdır.',
      },
    ]);
    writeJsonl(join(workDir, 'ar', 'sections.jsonl'), [
      {
        id: 'isarat::stub',
        book_slug: 'i_sarat_ul_i_caz',
        book_title: 'İşârâtü\'l-İ\'câz',
        unit: 'مقدمة',
        section_index: 1,
        section_title: 'نبذة قصيرة',
        lang: 'ar',
        is_fallback: false,
        text: 'مقدمة قصيرة جدا.',
      },
      {
        id: 'sozler::ar::full',
        book_slug: 'sozler',
        book_title: 'Sözler',
        unit: 'الكلمة الأولى',
        section_index: 1,
        section_title: 'البسملة',
        align_key: 'sozler::1',
        lang: 'ar',
        is_fallback: false,
        text: 'بسم الله رأس كل خير، ومفتاح كل بركة ونور عظيم. '.repeat(20),
      },
    ]);
    writeJsonl(join(workDir, 'en', 'sections.jsonl'), [
      {
        id: 'asa::en::full',
        book_slug: 'asa_yi_musa',
        book_title: 'The Staff of Moses',
        unit: 'Part 1',
        section_index: 1,
        section_title: 'Chapter 1',
        lang: 'en',
        is_fallback: false,
        text: 'A rich complete English translation of the Staff of Moses. '.repeat(30),
      },
      {
        id: 'genclik::en::short',
        book_slug: 'genclik_rehberi',
        book_title: 'A Guide for Youth',
        unit: 'Short',
        section_index: 1,
        section_title: 'Intro',
        lang: 'en',
        is_fallback: false,
        text: 'Short intro.',
      },
    ]);

    // Supplemental files
    writeJsonl(join(workDir, 'tr', 'talikat', 'talikat_tr.jsonl'), [
      {
        id: 'talikat::1',
        lang: 'tr',
        book_slug: 'talikat',
        book_title: "Ta'lîkât (Bir Mantık Şaheseri)",
        page_number: 1,
        is_fallback: false,
        text: 'Mantık ilmine dair önemli bir şerh ve tahşiye sayfasıdır.',
      },
    ]);
    writeJsonl(join(workDir, 'evrad', 'cevsen.jsonl'), [
      {
        id: 'cevsen::bab_1',
        bab_number: 1,
        transliteration: 'Allâhümme innî eselüke biesmâike',
        turkish_text: "Allah'ım! Senden isimlerinin hakkı için istiyorum.",
        arabic_text: 'اللهم إني أسألك بأسمائك',
      },
    ]);
    writeJsonl(join(workDir, 'evrad', 'buyuk_cevsen_ekleri.jsonl'), [
      {
        id: 'ek::celcelutiye::1',
        book_slug: 'celcelutiye',
        book_title: 'Celcelûtiye',
        page_number: 1,
        text: 'Bede’tü bibismillahi rûhî bihîhtedet.',
      },
    ]);
    writeJsonl(join(workDir, 'ar', 'complete_rasaelalnour.jsonl'), [
      {
        id: 'ar::isarat::1',
        lang: 'ar',
        book_slug: 'isarat_ul_icaz_ar',
        book_title: 'إشارات الإعجاز في مظان الإيجاز',
        section_title: 'الفاتحة',
        is_fallback: false,
        text: 'تفسير إشارات الإعجاز الكامل المفصل لسورة الفاتحة. '.repeat(25),
      },
      {
        id: 'ar::sozler::alt',
        lang: 'ar',
        book_slug: 'kelimat_sozler_ar',
        book_title: 'الكلمات',
        section_title: 'الكلمة الأولى',
        is_fallback: false,
        text: 'بسم الله رأس كل خير.',
      },
      {
        id: 'ar::melahik::1',
        lang: 'ar',
        book_slug: 'melahik_lahikalar_ar',
        book_title: 'الملاحق',
        section_title: 'رسالة بارلا',
        is_fallback: false,
        text: 'من رسائل الملاحق المباركة لطلاب النور.',
      },
    ]);
    const longGuide = Array.from(
      { length: 20 },
      (_, i) => `Paragraph ${i + 1}: Guidance and reflection for youth on faith and gratitude. `.repeat(10),
    ).join('\n\n');
    writeJsonl(join(workDir, 'en', 'complete_books.jsonl'), [
      {
        id: 'en::guide::1',
        lang: 'en',
        book_slug: 'a-guide-for-youth',
        book_title: 'A Guide for Youth (Gençlik Rehberi)',
        section_index: 1,
        section_title: 'Full Book',
        is_fallback: false,
        text: longGuide,
      },
      {
        id: 'en::staff::short',
        lang: 'en',
        book_slug: 'staff-of-moses',
        book_title: 'The Staff of Moses',
        section_index: 1,
        section_title: 'Condensed',
        is_fallback: false,
        text: 'Shorter condensed excerpt.',
      },
      {
        id: 'en::gleams::1',
        lang: 'en',
        book_slug: 'gleams-of-truth',
        book_title: 'Gleams of Truth',
        section_index: 1,
        section_title: 'Seeds of Reality',
        is_fallback: false,
        text: 'Gleams of truth illuminated through contemplation.',
      },
    ]);

    // Default includeSupplemental: false leaves supplemental books out
    const baseline = importMultilingualJsonlToBundle({
      inputDir: workDir,
      packId: 'test-no-supp-v1',
      manifestVersion: 1,
      publisherName: 'Test',
      publicationYear: 2026,
      licenseDocRef: 'LIC-TEST',
      validUntilUtc: '2035-01-01T00:00:00.000Z',
    });
    assert.ok(!baseline.works.some((w) => w.work_id === 'WORK-TALIKAT'));
    assert.ok(!baseline.works.some((w) => w.work_id === 'WORK-BUYUK-CEVSEN'));
    assert.ok(!baseline.works.some((w) => w.work_id === 'WORK-CELCELUTIYE'));
    assert.ok(!baseline.works.some((w) => w.work_id === 'WORK-MELAHIK-LAHIKALAR'));
    assert.ok(!baseline.works.some((w) => w.work_id === 'WORK-GLEAMS-OF-TRUTH'));

    // includeSupplemental: true brings everything in cleanly
    const full = importMultilingualJsonlToBundle({
      inputDir: workDir,
      packId: 'test-supp-v3',
      manifestVersion: 3,
      publisherName: 'Test',
      publicationYear: 2026,
      licenseDocRef: 'LIC-TEST',
      validUntilUtc: '2035-01-01T00:00:00.000Z',
      includeSupplemental: true,
    });

    const workById = new Map(full.works.map((w) => [w.work_id, w]));
    assert.ok(workById.has('WORK-TALIKAT'));
    assert.ok(workById.has('WORK-BUYUK-CEVSEN'));
    assert.ok(workById.has('WORK-CELCELUTIYE'));
    assert.equal(workById.get('WORK-I-SARAT-UL-I-CAZ')?.original_lang, 'ar');
    assert.equal(workById.get('WORK-I-SARAT-UL-I-CAZ')?.original_script, 'Arab');
    assert.equal(workById.get('WORK-TALIKAT')?.original_lang, 'ar');
    assert.equal(workById.get('WORK-TALIKAT')?.original_script, 'Arab');
    assert.equal(workById.get('WORK-BUYUK-CEVSEN')?.original_lang, 'ar');
    assert.equal(workById.get('WORK-BUYUK-CEVSEN')?.original_script, 'Arab');
    assert.equal(workById.get('WORK-CELCELUTIYE')?.original_lang, 'ar');
    assert.equal(workById.get('WORK-CELCELUTIYE')?.original_script, 'Arab');
    assert.equal(workById.get('WORK-MELAHIK-LAHIKALAR')?.original_lang, 'ar');
    assert.equal(workById.get('WORK-MELAHIK-LAHIKALAR')?.original_script, 'Arab');
    assert.equal(workById.get('WORK-GLEAMS-OF-TRUTH')?.original_lang, 'en');
    assert.equal(workById.get('WORK-GLEAMS-OF-TRUTH')?.original_script, 'Latn');

    // Cevsen alignment TR <-> AR exists
    assert.ok(
      full.passage_alignments?.some(
        (a) =>
          a.source_passage_id === 'TR-BUYUK-CEVSEN-00001' &&
          a.target_passage_id === 'AR-BUYUK-CEVSEN-00001',
      ),
    );

    // Truncated AR stub replaced (>1.5x rule)
    const arIsaratPassages = full.passages.filter(
      (p) => p.edition_id === 'ED-AR-I-SARAT-UL-I-CAZ-V3',
    );
    assert.ok(arIsaratPassages.length === 1);
    assert.ok(arIsaratPassages[0].original_text.includes('تفسير إشارات الإعجاز'));

    // Fuller existing AR sozler preserved (NOT replaced by shorter supplemental copy)
    const arSozlerPassages = full.passages.filter(
      (p) => p.edition_id === 'ED-AR-SOZLER-V3',
    );
    assert.equal(arSozlerPassages.length, 1);
    assert.ok(arSozlerPassages[0].original_text.includes('ومفتاح كل بركة'));

    // Fuller existing EN staff-of-moses preserved
    const enStaffPassages = full.passages.filter(
      (p) => p.edition_id === 'ED-EN-ASA-YI-MUSA-V3',
    );
    assert.equal(enStaffPassages.length, 1);
    assert.ok(enStaffPassages[0].original_text.includes('rich complete English'));

    // Oversized EN a-guide-for-youth upgraded and split into multiple <= 6000 char chunks
    const enGuidePassages = full.passages.filter(
      (p) => p.edition_id === 'ED-EN-GENCLIK-REHBERI-V3',
    );
    assert.ok(enGuidePassages.length >= 2);
    assert.ok(enGuidePassages.every((p) => p.original_text.length <= 6000));
  } finally {
    rmSync(workDir, { recursive: true, force: true });
  }
});
