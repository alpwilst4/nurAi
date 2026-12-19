import { createHash } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import type { CorpusSourceBundle } from './build_corpus_pack.ts';
import { normalizeForSearch } from '../domain/turkish_normalizer.ts';

export interface ImportMultilingualJsonlParams {
  readonly inputDir: string;
  readonly packId: string;
  readonly manifestVersion: number;
  readonly langs?: readonly string[];
  readonly maxBooks?: number;
  readonly publisherName: string;
  readonly publicationYear: number;
  readonly licenseDocRef: string;
  readonly validUntilUtc: string;
  readonly authorName?: string;
  readonly allowModelTraining?: boolean;
  readonly allowAudioSynthesis?: boolean;
  readonly ontologyJsonPath?: string;
  readonly maxLinksPerTheme?: number;
  readonly includeSupplemental?: boolean;
}

interface RawOntologyTheme {
  readonly theme_code: string;
  readonly parent_category: string;
  readonly display_title_tr: string;
  readonly risale_concepts_csv: string;
  readonly trigger_keywords: readonly string[];
  readonly sensitivity_level?: 'standard' | 'sensitive_pastoral' | 'requires_medical_disclaimer';
  readonly concept_match_terms?: readonly string[];
}

interface RawSectionRow {
  readonly id?: string;
  readonly book?: string;
  readonly book_slug?: string;
  readonly book_title?: string;
  readonly unit?: string;
  readonly section_index?: number;
  readonly section_title?: string;
  readonly align_key?: string;
  readonly section_id?: string;
  readonly lang?: string;
  readonly text?: string;
  readonly is_fallback?: boolean;
}

interface RawGlossaryRow {
  readonly id?: string;
  readonly term?: string;
  readonly category?: string;
  readonly definition_tr?: string;
}

interface RawTermAlignmentRow {
  readonly term_tr?: string;
  readonly term_ar?: string;
  readonly term_en?: string;
  readonly category?: string;
  readonly notes?: string;
}

interface RawTalikatRow {
  readonly id?: string;
  readonly lang?: string;
  readonly book_slug?: string;
  readonly book_title?: string;
  readonly page_number?: number;
  readonly is_fallback?: boolean;
  readonly text?: string;
}

interface RawCevsenRow {
  readonly id?: string;
  readonly bab_number?: number;
  readonly arabic_text?: string;
  readonly turkish_text?: string;
  readonly transliteration?: string;
}

interface RawEvradSupplementRow {
  readonly id?: string;
  readonly book_slug?: string;
  readonly book_title?: string;
  readonly page_number?: number;
  readonly text?: string;
}

interface RawCompleteBookRow {
  readonly id?: string;
  readonly lang?: string;
  readonly book_slug?: string;
  readonly book_title?: string;
  readonly section_index?: number;
  readonly post_id?: number;
  readonly section_title?: string;
  readonly is_fallback?: boolean;
  readonly text?: string;
}

const HISTORICAL_ARABIC_ORIGINAL_SLUGS = new Set([
  'i_sarat_ul_i_caz',
  'mesnevi_i_nuriye',
  'talikat',
  'hutbe_i_samiye',
  'saykal_ul_i_slam',
  'buyuk_cevsen',
  'celcelutiye',
  'delailul-nur',
  'evrad-i-kudsiye',
  'hulasatul-hulasa',
  'ismi-azam-duasi',
  'munacatul-kuran-duasi',
  'sekine-duasi',
  'tahmidiye-duasi',
  'tercumani-ismi-azam-duasi',
  'veysel-karani-munacati',
  'melahik_lahikalar',
  'sire_zatiye',
]);

const EN_COMPLETE_SLUG_MAP: Record<string, { slug: string; defaultTitle?: string }> = {
  'al-mathnawi-al-nuri': { slug: 'mesnevi_i_nuriye' },
  'emirdag-letters': { slug: 'emirdag_lahikasi' },
  'official-biography': { slug: 'tarihce_i_hayat' },
  'rational-arguments': { slug: 'muhakemat' },
  'signs-of-miraculousness': { slug: 'i_sarat_ul_i_caz' },
  'ramadan-frugality-thanksgiving': { slug: 'ramazan_i_ktisad_ve_sukur_risaleleri' },
  'gleams-of-truth': {
    slug: 'gleams_of_truth',
    defaultTitle: 'Gleams of Truth (Hakikat Çekirdekleri / Lemaat)',
  },
  'the-damascus-sermon': { slug: 'hutbe_i_samiye' },
  'a-guide-for-youth': { slug: 'genclik_rehberi' },
  'staff-of-moses': { slug: 'asa_yi_musa' },
  'comparisons-of-belief-and-disbelief': { slug: 'i_man_kufur_muvazeneleri' },
};

const AR_COMPLETE_SLUG_MAP: Record<string, { slug: string; defaultTitle?: string }> = {
  mesnevi_al_arabi_al_nuri_ar: { slug: 'mesnevi_i_nuriye' },
  melahik_lahikalar_ar: {
    slug: 'melahik_lahikalar',
    defaultTitle: 'الملاحق (Lâhikalar)',
  },
  sire_zatiye_ar: {
    slug: 'sire_zatiye',
    defaultTitle: 'سيرة ذاتية (Sîre-i Zâtiye)',
  },
  isarat_ul_icaz_ar: { slug: 'i_sarat_ul_i_caz' },
  sire_bediuzzaman_ar: { slug: 'tarihce_i_hayat' },
  saykal_ul_islam_ar: { slug: 'saykal_ul_i_slam' },
  kelimat_sozler_ar: { slug: 'sozler' },
  lemaat_lemalar_ar: { slug: 'lem_alar' },
  mektubat_ar: { slug: 'mektubat' },
  suaat_sualar_ar: { slug: 'sualar' },
};

function splitLongText(text: string, maxChars = 6000): string[] {
  const cleaned = text.trim();
  if (cleaned.length <= maxChars) return cleaned ? [cleaned] : [];

  const chunks: string[] = [];
  const paragraphs = cleaned.split(/\n{2,}/);
  let current = '';

  const flushCurrent = (): void => {
    const trimmed = current.trim();
    if (trimmed) chunks.push(trimmed);
    current = '';
  };

  for (const rawPara of paragraphs) {
    const para = rawPara.trim();
    if (!para) continue;

    if (para.length > maxChars) {
      flushCurrent();
      const lines = para.split('\n');
      for (const rawLine of lines) {
        const line = rawLine.trim();
        if (!line) continue;
        if (line.length > maxChars) {
          flushCurrent();
          for (let offset = 0; offset < line.length; offset += maxChars) {
            const slice = line.slice(offset, offset + maxChars).trim();
            if (slice) chunks.push(slice);
          }
        } else if (current.length + line.length + 1 > maxChars && current) {
          flushCurrent();
          current = line;
        } else {
          current = current ? `${current}\n${line}` : line;
        }
      }
      flushCurrent();
      continue;
    }

    if (current.length + para.length + 2 > maxChars && current) {
      flushCurrent();
      current = para;
    } else {
      current = current ? `${current}\n\n${para}` : para;
    }
  }
  flushCurrent();
  return chunks;
}

function mergeSupplementalByCharThreshold(
  targetRows: RawSectionRow[],
  supplementalBySlug: Map<string, RawSectionRow[]>,
  allSlugsSet: Set<string>,
  bookTitleBySlug: Map<string, string>,
  lang: string,
  titleBySlug: Map<string, string>,
): RawSectionRow[] {
  if (supplementalBySlug.size === 0) return targetRows;

  const existingCharsBySlug = new Map<string, number>();
  for (const row of targetRows) {
    const slug = (row.book_slug ?? row.book ?? '').trim();
    if (!slug) continue;
    existingCharsBySlug.set(
      slug,
      (existingCharsBySlug.get(slug) ?? 0) + (row.text ?? '').length,
    );
  }

  const replaceSlugs = new Set<string>();
  const addRows: RawSectionRow[] = [];

  for (const [slug, suppRows] of supplementalBySlug.entries()) {
    if (suppRows.length === 0) continue;
    const suppChars = suppRows.reduce((acc, r) => acc + (r.text ?? '').length, 0);
    const existingChars = existingCharsBySlug.get(slug) ?? 0;

    if (existingChars === 0 || suppChars > existingChars * 1.5) {
      if (existingChars > 0) {
        replaceSlugs.add(slug);
      }
      addRows.push(...suppRows);
      allSlugsSet.add(slug);
      const suppTitle = (titleBySlug.get(slug) ?? '').trim();
      if (suppTitle && (lang === 'tr' || !bookTitleBySlug.has(slug))) {
        bookTitleBySlug.set(slug, suppTitle);
      }
    }
  }

  if (replaceSlugs.size === 0 && addRows.length === 0) return targetRows;
  const kept = targetRows.filter((row) => {
    const slug = (row.book_slug ?? row.book ?? '').trim();
    return !replaceSlugs.has(slug);
  });
  return [...kept, ...addRows];
}

function readJsonlLines<T>(filePath: string): T[] {
  const raw = readFileSync(filePath, 'utf8');
  const rows: T[] = [];
  for (const line of raw.split('\n')) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    rows.push(JSON.parse(trimmed) as T);
  }
  return rows;
}

function shortHash(value: string): string {
  return createHash('sha256').update(value, 'utf8').digest('hex').slice(0, 12);
}

function textSha256(value: string): string {
  return createHash('sha256').update(value, 'utf8').digest('hex');
}

function toUpperSlug(slug: string, fallbackIndex: number): string {
  const cleaned = slug
    .toUpperCase()
    .replace(/[^A-Z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '');
  return cleaned || `BOOK-${fallbackIndex + 1}`;
}

function truncateGloss(text: string, maxLen = 240): string {
  const cleaned = text.replace(/\s+/g, ' ').trim();
  if (cleaned.length <= maxLen) return cleaned;
  return `${cleaned.slice(0, maxLen - 3).trim()}...`;
}

/// Converts a multilingual corpus directory (`{lang}/sections.jsonl` + optional
/// `ai_training/glossary.jsonl` & `ai_training/terminology_alignment_tr_ar_en.jsonl`)
/// into a rights-compliant `CorpusSourceBundle` ready for `buildSignedCorpusPack`.
export function importMultilingualJsonlToBundle(
  params: ImportMultilingualJsonlParams,
): CorpusSourceBundle {
  const langs = params.langs && params.langs.length > 0 ? params.langs : ['tr', 'ar', 'en'];
  const authorName = params.authorName ?? 'Bediüzzaman Said Nursî';

  const sectionsByLang = new Map<string, RawSectionRow[]>();
  const bookTitleBySlug = new Map<string, string>();
  const allSlugsSet = new Set<string>();

  for (const lang of langs) {
    const sectionsPath = join(params.inputDir, lang, 'sections.jsonl');
    if (!existsSync(sectionsPath)) {
      if (lang === 'tr') {
        throw new Error(`Required Turkish sections file not found: ${sectionsPath}`);
      }
      continue;
    }

    const rawRows = readJsonlLines<RawSectionRow>(sectionsPath);
    const cleanRows: RawSectionRow[] = [];
    for (const row of rawRows) {
      // Enforce R47 & fallback exclusion at import time
      if (row.is_fallback === true) continue;
      const text = (row.text ?? '').trim();
      if (!text) continue;

      const slug = (row.book_slug ?? row.book ?? '').trim();
      if (!slug) continue;

      cleanRows.push({ ...row, text });
      allSlugsSet.add(slug);

      const title = (row.book_title ?? '').trim();
      if (title && (lang === 'tr' || !bookTitleBySlug.has(slug))) {
        bookTitleBySlug.set(slug, title);
      }
    }
    sectionsByLang.set(lang, cleanRows);
  }

  if (params.includeSupplemental === true) {
    const langSet = new Set(langs);
    const trRows = sectionsByLang.get('tr') ?? [];
    const arRows = sectionsByLang.get('ar') ?? [];
    const enRows = sectionsByLang.get('en') ?? [];
    const suppTrBySlug = new Map<string, RawSectionRow[]>();
    const suppTrTitles = new Map<string, string>();
    const suppArBySlug = new Map<string, RawSectionRow[]>();
    const suppArTitles = new Map<string, string>();
    const suppEnBySlug = new Map<string, RawSectionRow[]>();
    const suppEnTitles = new Map<string, string>();

    const pushSupp = (
      map: Map<string, RawSectionRow[]>,
      titleMap: Map<string, string>,
      slug: string,
      title: string,
      row: RawSectionRow,
    ): void => {
      let list = map.get(slug);
      if (!list) {
        list = [];
        map.set(slug, list);
      }
      list.push(row);
      if (title && !titleMap.has(slug)) {
        titleMap.set(slug, title);
      }
    };

    // 1. Turkish Ta'likat (tr/talikat/talikat_tr.jsonl)
    if (langSet.has('tr')) {
      const talikatPath = join(params.inputDir, 'tr', 'talikat', 'talikat_tr.jsonl');
      if (existsSync(talikatPath)) {
        const talikatTitle = "Ta'lîkât (Bir Mantık Şaheseri)";
        for (const row of readJsonlLines<RawTalikatRow>(talikatPath)) {
          if (row.is_fallback === true) continue;
          const text = (row.text ?? '').trim();
          if (!text) continue;
          const pageNo = row.page_number ?? 0;
          const title = (row.book_title ?? talikatTitle).trim() || talikatTitle;
          pushSupp(suppTrBySlug, suppTrTitles, 'talikat', title, {
            id: row.id ?? `talikat::p${pageNo}`,
            book_slug: 'talikat',
            book_title: title,
            unit: "Ta'lîkât",
            section_index: pageNo,
            section_title: pageNo > 0 ? `Sayfa ${pageNo}` : 'Giriş',
            section_id: pageNo > 0 ? `Sayfa ${pageNo}` : undefined,
            lang: 'tr',
            is_fallback: false,
            text,
          });
        }
      }
    }

    // 2. Buyuk Cevsen (evrad/cevsen.jsonl) -> TR + AR aligned by bab_number
    const cevsenPath = join(params.inputDir, 'evrad', 'cevsen.jsonl');
    if (existsSync(cevsenPath) && (langSet.has('tr') || langSet.has('ar'))) {
      const cevsenTitle = "Büyük Cevşenü'l-Kebîr";
      for (const row of readJsonlLines<RawCevsenRow>(cevsenPath)) {
        const babNo = row.bab_number ?? 0;
        const alignKey = `buyuk_cevsen::bab_${babNo}`;
        if (langSet.has('tr')) {
          const translit = (row.transliteration ?? '').trim();
          const trMean = (row.turkish_text ?? '').trim();
          const trCombined = [translit, trMean].filter(Boolean).join('\n\n');
          if (trCombined) {
            pushSupp(suppTrBySlug, suppTrTitles, 'buyuk_cevsen', cevsenTitle, {
              id: `${row.id ?? alignKey}::tr`,
              book_slug: 'buyuk_cevsen',
              book_title: cevsenTitle,
              unit: 'Büyük Cevşen',
              section_index: babNo,
              section_title: `${babNo}. Bâb`,
              section_id: `${babNo}. Bâb`,
              align_key: alignKey,
              lang: 'tr',
              is_fallback: false,
              text: trCombined,
            });
          }
        }
        if (langSet.has('ar')) {
          const arText = (row.arabic_text ?? '').trim();
          if (arText) {
            pushSupp(suppArBySlug, suppArTitles, 'buyuk_cevsen', cevsenTitle, {
              id: `${row.id ?? alignKey}::ar`,
              book_slug: 'buyuk_cevsen',
              book_title: cevsenTitle,
              unit: 'الجوشن الكبير',
              section_index: babNo,
              section_title: `الباب ${babNo}`,
              section_id: `الباب ${babNo}`,
              align_key: alignKey,
              lang: 'ar',
              is_fallback: false,
              text: arText,
            });
          }
        }
      }
    }

    // 3. Buyuk Cevsen Ekleri (evrad/buyuk_cevsen_ekleri.jsonl) -> 10 prayer works (TR)
    const eklerPath = join(params.inputDir, 'evrad', 'buyuk_cevsen_ekleri.jsonl');
    if (langSet.has('tr') && existsSync(eklerPath)) {
      for (const row of readJsonlLines<RawEvradSupplementRow>(eklerPath)) {
        const slug = (row.book_slug ?? '').trim();
        const text = (row.text ?? '').trim();
        if (!slug || !text) continue;
        const title = (row.book_title ?? slug).trim() || slug;
        const pageNo = row.page_number ?? 0;
        pushSupp(suppTrBySlug, suppTrTitles, slug, title, {
          id: row.id ?? `${slug}::p${pageNo}`,
          book_slug: slug,
          book_title: title,
          unit: title,
          section_index: pageNo,
          section_title: pageNo > 0 ? `Sayfa ${pageNo}` : 'Giriş',
          section_id: pageNo > 0 ? `Sayfa ${pageNo}` : undefined,
          lang: 'tr',
          is_fallback: false,
          text,
        });
      }
    }

    // 4. English complete books (en/complete_books.jsonl)
    const enCompletePath = join(params.inputDir, 'en', 'complete_books.jsonl');
    if (langSet.has('en') && existsSync(enCompletePath)) {
      const seqBySlug = new Map<string, number>();
      for (const row of readJsonlLines<RawCompleteBookRow>(enCompletePath)) {
        if (row.is_fallback === true) continue;
        const rawSlug = (row.book_slug ?? '').trim();
        const rawText = (row.text ?? '').trim();
        if (!rawSlug || !rawText) continue;
        const mapped = EN_COMPLETE_SLUG_MAP[rawSlug] ?? { slug: rawSlug };
        const slug = mapped.slug;
        const title = (mapped.defaultTitle ?? row.book_title ?? slug).trim() || slug;
        const baseTitle = (row.section_title ?? '').trim() || 'Section';
        const parts = splitLongText(rawText, 6000);
        for (let partIdx = 0; partIdx < parts.length; partIdx++) {
          const nextSeq = (seqBySlug.get(slug) ?? 0) + 1;
          seqBySlug.set(slug, nextSeq);
          const partSuffix = parts.length > 1 ? ` (Part ${partIdx + 1})` : '';
          const sectionTitle = `${baseTitle}${partSuffix}`;
          pushSupp(suppEnBySlug, suppEnTitles, slug, title, {
            id: parts.length > 1 ? `${row.id ?? slug}::part_${partIdx + 1}` : row.id,
            book_slug: slug,
            book_title: title,
            unit: title,
            section_index: nextSeq,
            section_title: sectionTitle,
            section_id: sectionTitle,
            lang: 'en',
            is_fallback: false,
            text: parts[partIdx],
          });
        }
      }
    }

    // 5. Arabic complete books (ar/complete_rasaelalnour.jsonl)
    const arCompletePath = join(params.inputDir, 'ar', 'complete_rasaelalnour.jsonl');
    if (langSet.has('ar') && existsSync(arCompletePath)) {
      const seqBySlug = new Map<string, number>();
      for (const row of readJsonlLines<RawCompleteBookRow>(arCompletePath)) {
        if (row.is_fallback === true) continue;
        const rawSlug = (row.book_slug ?? '').trim();
        const rawText = (row.text ?? '').trim();
        if (!rawSlug || !rawText) continue;
        const mapped = AR_COMPLETE_SLUG_MAP[rawSlug] ?? { slug: rawSlug };
        const slug = mapped.slug;
        const title = (mapped.defaultTitle ?? row.book_title ?? slug).trim() || slug;
        const baseTitle = (row.section_title ?? '').trim() || 'قسم';
        const parts = splitLongText(rawText, 6000);
        for (let partIdx = 0; partIdx < parts.length; partIdx++) {
          const nextSeq = (seqBySlug.get(slug) ?? 0) + 1;
          seqBySlug.set(slug, nextSeq);
          const partSuffix = parts.length > 1 ? ` (${partIdx + 1})` : '';
          const sectionTitle = `${baseTitle}${partSuffix}`;
          pushSupp(suppArBySlug, suppArTitles, slug, title, {
            id: parts.length > 1 ? `${row.id ?? slug}::part_${partIdx + 1}` : row.id,
            book_slug: slug,
            book_title: title,
            unit: title,
            section_index: nextSeq,
            section_title: sectionTitle,
            section_id: sectionTitle,
            lang: 'ar',
            is_fallback: false,
            text: parts[partIdx],
          });
        }
      }
    }

    if (langSet.has('tr')) {
      sectionsByLang.set(
        'tr',
        mergeSupplementalByCharThreshold(
          trRows,
          suppTrBySlug,
          allSlugsSet,
          bookTitleBySlug,
          'tr',
          suppTrTitles,
        ),
      );
    }
    if (langSet.has('ar')) {
      sectionsByLang.set(
        'ar',
        mergeSupplementalByCharThreshold(
          arRows,
          suppArBySlug,
          allSlugsSet,
          bookTitleBySlug,
          'ar',
          suppArTitles,
        ),
      );
    }
    if (langSet.has('en')) {
      sectionsByLang.set(
        'en',
        mergeSupplementalByCharThreshold(
          enRows,
          suppEnBySlug,
          allSlugsSet,
          bookTitleBySlug,
          'en',
          suppEnTitles,
        ),
      );
    }
  }

  let selectedSlugs = Array.from(allSlugsSet).sort((a, b) => a.localeCompare(b));
  if (params.maxBooks !== undefined && params.maxBooks > 0) {
    selectedSlugs = selectedSlugs.slice(0, params.maxBooks);
  }
  const selectedSlugsSet = new Set(selectedSlugs);

  const works: Array<CorpusSourceBundle['works'][number]> = [];
  const editions: Array<CorpusSourceBundle['editions'][number]> = [];
  const rights: Array<CorpusSourceBundle['rights'][number]> = [];
  const passages: Array<CorpusSourceBundle['passages'][number]> = [];

  const langsBySlug = new Map<string, Set<string>>();
  for (const [lang, rows] of sectionsByLang.entries()) {
    for (const row of rows) {
      const slug = (row.book_slug ?? row.book ?? '').trim();
      if (!slug) continue;
      let set = langsBySlug.get(slug);
      if (!set) {
        set = new Set<string>();
        langsBySlug.set(slug, set);
      }
      set.add(lang);
    }
  }

  const slugToUpper = new Map<string, string>();
  selectedSlugs.forEach((slug, idx) => {
    const upper = toUpperSlug(slug, idx);
    slugToUpper.set(slug, upper);
    const availableLangs = langsBySlug.get(slug);
    let originalLang = 'tr';
    let originalScript = 'Latn';
    if (HISTORICAL_ARABIC_ORIGINAL_SLUGS.has(slug)) {
      originalLang = 'ar';
      originalScript = 'Arab';
    } else if (availableLangs && !availableLangs.has('tr')) {
      if (availableLangs.has('ar')) {
        originalLang = 'ar';
        originalScript = 'Arab';
      } else if (availableLangs.has('en')) {
        originalLang = 'en';
        originalScript = 'Latn';
      }
    }
    works.push({
      work_id: `WORK-${upper}`,
      canonical_title: bookTitleBySlug.get(slug) ?? slug,
      original_lang: originalLang,
      original_script: originalScript,
      author_name: authorName,
      sort_order: idx + 1,
    });
  });

  // Track passage_id & text SHA-256 by (lang, align_key) for cross-lingual alignment building
  const alignIndex = new Map<string, Map<string, { passageId: string; textHash: string }>>();

  for (const lang of langs) {
    const rows = sectionsByLang.get(lang);
    if (!rows || rows.length === 0) continue;

    const langAlignMap = new Map<string, { passageId: string; textHash: string }>();
    alignIndex.set(lang, langAlignMap);

    const bySlug = new Map<string, RawSectionRow[]>();
    for (const row of rows) {
      const slug = (row.book_slug ?? row.book ?? '').trim();
      if (!selectedSlugsSet.has(slug)) continue;
      let list = bySlug.get(slug);
      if (!list) {
        list = [];
        bySlug.set(slug, list);
      }
      list.push(row);
    }

    const langUpper = lang.toUpperCase();
    const scriptCode = lang === 'ar' ? 'Arab' : 'Latn';

    for (const slug of selectedSlugs) {
      const bookRows = bySlug.get(slug);
      if (!bookRows || bookRows.length === 0) continue;

      const slugUpper = slugToUpper.get(slug)!;
      const workId = `WORK-${slugUpper}`;
      const editionId = `ED-${langUpper}-${slugUpper}-V${params.manifestVersion}`;

      editions.push({
        edition_id: editionId,
        work_id: workId,
        lang_code: lang,
        script_code: scriptCode,
        publisher_name: params.publisherName,
        publication_year: params.publicationYear,
        is_canonical: lang === 'tr',
      });

      rights.push({
        rights_id: `RIGHTS-${editionId}`,
        edition_id: editionId,
        license_doc_ref: params.licenseDocRef,
        jurisdiction_scope: 'global',
        valid_until_utc: params.validUntilUtc,
        allow_display: true,
        allow_offline_copy: true,
        allow_share_excerpt: true,
        allow_fts_index: true,
        allow_vector_index: true,
        allow_model_training: params.allowModelTraining ?? false,
        allow_audio_synthesis: params.allowAudioSynthesis ?? false,
        max_share_chars: 1200,
      });

      bookRows.sort((a, b) => {
        const unitCmp = (a.unit ?? '').localeCompare(b.unit ?? '');
        if (unitCmp !== 0) return unitCmp;
        const idxCmp = (a.section_index ?? 0) - (b.section_index ?? 0);
        if (idxCmp !== 0) return idxCmp;
        const akCmp = (a.align_key ?? '').localeCompare(b.align_key ?? '');
        if (akCmp !== 0) return akCmp;
        return (a.id ?? '').localeCompare(b.id ?? '');
      });

      let seqNo = 0;
      for (const row of bookRows) {
        seqNo++;
        const passageId = `${langUpper}-${slugUpper}-${String(seqNo).padStart(5, '0')}`;
        const chapterPath =
          [row.unit, row.section_title]
            .map((s) => (s ?? '').trim())
            .filter(Boolean)
            .join(' / ') || 'Giriş';
        const originalText = row.text!;
        const alignKey = (row.align_key ?? '').trim();

        passages.push({
          passage_id: passageId,
          edition_id: editionId,
          work_id: workId,
          chapter_path: chapterPath,
          seq_no: seqNo,
          page_ref: (row.section_id ?? '').trim() || `Bölüm ${seqNo}`,
          original_text: originalText,
          speaker_role: 'author',
          speaker_name: authorName,
          duplicate_cluster_id: alignKey || null,
        });

        if (alignKey && !langAlignMap.has(alignKey)) {
          langAlignMap.set(alignKey, {
            passageId,
            textHash: textSha256(originalText),
          });
        }
      }
    }
  }

  // Build candidate cross-language alignments (TR -> targetLang)
  const passageAlignments: Array<
    NonNullable<CorpusSourceBundle['passage_alignments']>[number]
  > = [];
  const trAlignMap = alignIndex.get('tr');
  if (trAlignMap) {
    for (const lang of langs) {
      if (lang === 'tr') continue;
      const targetMap = alignIndex.get(lang);
      if (!targetMap) continue;
      const langUpper = lang.toUpperCase();

      for (const [alignKey, src] of trAlignMap.entries()) {
        const tgt = targetMap.get(alignKey);
        if (!tgt) continue;
        // R47 guard: never align identical fallback copies across languages
        if (src.textHash === tgt.textHash) continue;

        passageAlignments.push({
          alignment_id: `ALN-TR-${langUpper}-${shortHash(alignKey)}`,
          source_passage_id: src.passageId,
          target_passage_id: tgt.passageId,
          relation_type: '1:1',
          confidence_score: 0.95,
          approval_status: 'candidate',
          reviewer_id: 'auto-align-key',
        });
      }
    }
  }

  // Build lexicon from terminology_alignment + glossary
  const lexicon: Array<CorpusSourceBundle['lexicon'][number]> = [];
  const termAlignMap = new Map<string, RawTermAlignmentRow>();
  const termAlignPath = join(
    params.inputDir,
    'ai_training',
    'terminology_alignment_tr_ar_en.jsonl',
  );
  if (existsSync(termAlignPath)) {
    for (const row of readJsonlLines<RawTermAlignmentRow>(termAlignPath)) {
      const trTerm = (row.term_tr ?? '').trim();
      if (!trTerm) continue;
      const norm = normalizeForSearch(trTerm);
      if (norm && !termAlignMap.has(norm)) {
        termAlignMap.set(norm, row);
      }
    }
  }

  const coveredNormTerms = new Set<string>();
  const glossaryPath = join(params.inputDir, 'ai_training', 'glossary.jsonl');
  if (existsSync(glossaryPath)) {
    for (const row of readJsonlLines<RawGlossaryRow>(glossaryPath)) {
      const headword = (row.term ?? '').trim();
      const gloss = (row.definition_tr ?? '').trim();
      if (!headword || !gloss) continue;

      const norm = normalizeForSearch(headword);
      if (!norm || coveredNormTerms.has(norm)) continue;
      coveredNormTerms.add(norm);

      const matched = termAlignMap.get(norm);
      const synonyms = [
        headword,
        matched?.term_en ?? '',
        matched?.term_ar ?? '',
      ].filter((s) => s.trim().length > 0);

      lexicon.push({
        entry_id: (row.id ?? '').trim() || `LEX-${shortHash(norm)}`,
        headword,
        ottoman_script: (matched?.term_ar ?? '').trim(),
        root_origin: (row.category ?? matched?.category ?? 'istilah').trim(),
        short_gloss: gloss,
        source_license: params.licenseDocRef,
        synonyms,
      });
    }
  }

  for (const [norm, row] of termAlignMap.entries()) {
    if (coveredNormTerms.has(norm)) continue;
    const headword = (row.term_tr ?? '').trim();
    if (!headword) continue;
    coveredNormTerms.add(norm);

    const glossParts = [
      row.term_en ? `EN: ${row.term_en.trim()}` : '',
      row.notes ? row.notes.trim() : '',
    ].filter(Boolean);
    const shortGloss = truncateGloss(glossParts.join(' — ') || headword);

    lexicon.push({
      entry_id: `LEX-TERM-${shortHash(norm)}`,
      headword,
      ottoman_script: (row.term_ar ?? '').trim(),
      root_origin: (row.category ?? 'istilah').trim(),
      short_gloss: shortGloss,
      source_license: params.licenseDocRef,
      synonyms: [headword, row.term_en ?? '', row.term_ar ?? ''].filter(
        (s) => s.trim().length > 0,
      ),
    });
  }

  // Build situation_themes + candidate passage links when ontologyJsonPath is provided
  const situationThemes: Array<CorpusSourceBundle['situation_themes'][number]> = [];
  if (params.ontologyJsonPath && existsSync(params.ontologyJsonPath)) {
    const rawThemes = JSON.parse(
      readFileSync(params.ontologyJsonPath, 'utf8'),
    ) as RawOntologyTheme[];
    const maxLinks = params.maxLinksPerTheme ?? 5;
    const workTitleById = new Map(works.map((w) => [w.work_id, normalizeForSearch(w.canonical_title)]));
    const chronicleWorkIds = new Set([
      'WORK-TARIHCE-I-HAYAT',
      'WORK-BARLA-LAHIKASI',
      'WORK-KASTAMONU-LAHIKASI',
      'WORK-EMIRDAG-LAHIKASI',
      'WORK-HIZMET-REHBERI',
      'WORK-DIVAN-I-HARB-I-ORFI',
      'WORK-ASAR-I-BEDIIYE',
    ]);
    const supplementalWorkIds = new Set([
      'WORK-BUYUK-CEVSEN',
      'WORK-TALIKAT',
      'WORK-CELCELUTIYE',
      'WORK-DELAILUL-NUR',
      'WORK-EVRAD-I-KUDSIYE',
      'WORK-HULASATUL-HULASA',
      'WORK-ISMI-AZAM-DUASI',
      'WORK-MUNACATUL-KURAN-DUASI',
      'WORK-SEKINE-DUASI',
      'WORK-TAHMIDIYE-DUASI',
      'WORK-TERCUMANI-ISMI-AZAM-DUASI',
      'WORK-VEYSEL-KARANI-MUNACATI',
    ]);
    const trPassages = passages
      .filter((p) => p.edition_id.startsWith('ED-TR-'))
      .map((p) => {
        const normText = normalizeForSearch(p.original_text);
        const workWeight = supplementalWorkIds.has(p.work_id)
          ? 0.65
          : chronicleWorkIds.has(p.work_id)
            ? 0.72
            : 1.25;
        return {
          passage_id: p.passage_id,
          work_id: p.work_id,
          duplicate_cluster_id: p.duplicate_cluster_id,
          normWork: workTitleById.get(p.work_id) ?? '',
          normChapter: normalizeForSearch(p.chapter_path),
          normText,
          fingerprint: normText.slice(0, 160),
          workWeight,
        };
      });

    const isWordChar = (ch: string | undefined): boolean =>
      ch !== undefined && /[a-z0-9\u0600-\u06FF]/.test(ch);

    const countCapped = (haystack: string, needle: string, cap = 4): number => {
      if (!needle) return 0;
      const requireRightBoundary = needle.length <= 3 && !needle.includes(' ');
      let count = 0;
      let pos = 0;
      while (count < cap) {
        const found = haystack.indexOf(needle, pos);
        if (found === -1) break;
        const leftOk = found === 0 || !isWordChar(haystack[found - 1]);
        const end = found + needle.length;
        const rightOk =
          !requireRightBoundary || end === haystack.length || !isWordChar(haystack[end]);
        if (leftOk && rightOk) {
          count++;
        }
        pos = end;
      }
      return count;
    };

    const containsTermAtBoundary = (haystack: string, needle: string): boolean =>
      countCapped(haystack, needle, 1) > 0;

    for (const theme of rawThemes) {
      const coreTerms = Array.from(
        new Set(
          [
            ...(theme.concept_match_terms ?? []),
            ...theme.risale_concepts_csv.split(','),
          ]
            .map((t) => normalizeForSearch(t.trim()))
            .filter((t) => t.length >= 3),
        ),
      );
      const coreSet = new Set(coreTerms);
      const triggerTerms = Array.from(
        new Set(
          theme.trigger_keywords
            .map((t) => normalizeForSearch(t.trim()))
            .filter((t) => t.length >= 3 && !coreSet.has(t)),
        ),
      );

      const scored: Array<{
        passage_id: string;
        duplicate_cluster_id: string | null | undefined;
        fingerprint: string;
        score: number;
      }> = [];
      for (const p of trPassages) {
        let rawScore = 0;
        let coreHits = 0;
        for (const term of coreTerms) {
          if (containsTermAtBoundary(p.normWork, term)) {
            rawScore += 7.0;
            coreHits++;
          }
          if (containsTermAtBoundary(p.normChapter, term)) {
            rawScore += 4.5;
            coreHits++;
          }
          const tf = countCapped(p.normText, term, 4);
          if (tf > 0) {
            rawScore += 1.6 * tf;
            coreHits++;
          }
        }
        for (const term of triggerTerms) {
          if (containsTermAtBoundary(p.normChapter, term)) rawScore += 2.0;
          const tf = countCapped(p.normText, term, 2);
          if (tf > 0) rawScore += 0.6 * tf;
        }
        if (rawScore <= 0) continue;

        const len = p.normText.length;
        const lenNorm = Math.log2(Math.max(256, len));
        const lengthFactor =
          len < 160 ? 0.45 : len > 15000 ? 0.35 : len > 8000 ? 0.65 : 1.0;
        const coreBonus = coreHits > 0 ? 1.0 : 0.4;
        const finalScore = (rawScore / lenNorm) * lengthFactor * p.workWeight * coreBonus;
        scored.push({
          passage_id: p.passage_id,
          duplicate_cluster_id: p.duplicate_cluster_id,
          fingerprint: p.fingerprint,
          score: finalScore,
        });
      }
      scored.sort((a, b) => b.score - a.score || a.passage_id.localeCompare(b.passage_id));

      const deduped: typeof scored = [];
      const seenClusters = new Set<string>();
      const seenFingerprints = new Set<string>();
      for (const item of scored) {
        if (item.duplicate_cluster_id && seenClusters.has(item.duplicate_cluster_id)) {
          continue;
        }
        if (item.fingerprint && seenFingerprints.has(item.fingerprint)) {
          continue;
        }
        if (item.duplicate_cluster_id) seenClusters.add(item.duplicate_cluster_id);
        if (item.fingerprint) seenFingerprints.add(item.fingerprint);
        deduped.push(item);
        if (deduped.length >= maxLinks) break;
      }

      const passageLinks = deduped.map((item, idx) => ({
        passage_id: item.passage_id,
        relevance_rank: idx + 1,
        editorial_rationale: `Otomatik kavram yoğunluğu eşleşmesi (${theme.theme_code}, skor=${item.score.toFixed(2)})`,
        approved_by: 'auto-ontology-candidate',
      }));

      situationThemes.push({
        theme_code: theme.theme_code,
        parent_category: theme.parent_category,
        display_title_tr: theme.display_title_tr,
        risale_concepts_csv: theme.risale_concepts_csv,
        trigger_keywords: theme.trigger_keywords,
        sensitivity_level: theme.sensitivity_level ?? 'standard',
        passage_links: passageLinks,
      });
    }
  }

  return {
    pack_id: params.packId,
    manifest_version: params.manifestVersion,
    channel: 'stable',
    lang_code: langs[0] ?? 'tr',
    min_app_version: '1.0.0',
    works,
    editions,
    rights,
    passages,
    lexicon,
    situation_themes: situationThemes,
    bridge_cards: [],
    passage_alignments: passageAlignments,
  };
}
