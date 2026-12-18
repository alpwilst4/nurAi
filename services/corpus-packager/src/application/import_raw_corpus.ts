import { readdirSync, readFileSync } from 'node:fs';
import { basename, extname, join } from 'node:path';
import type { CorpusSourceBundle } from './build_corpus_pack.ts';

export interface ImportRawBooksParams {
  readonly inputDir: string;
  readonly packId: string;
  readonly manifestVersion: number;
  readonly langCode: string;
  readonly publisherName: string;
  readonly publicationYear: number;
  readonly licenseDocRef: string;
  readonly validUntilUtc: string;
  readonly authorName?: string;
  readonly allowModelTraining?: boolean;
  readonly allowAudioSynthesis?: boolean;
}

/// Converts a folder of author-supplied `.txt` or `.md` book files (one file per book,
/// chapters separated by `## ` headings, paragraphs separated by blank lines) into a
/// rights-compliant `CorpusSourceBundle` ready for `buildSignedCorpusPack`.
export function importRawTextDirectoryToBundle(
  params: ImportRawBooksParams,
): CorpusSourceBundle {
  const files = readdirSync(params.inputDir)
    .filter((f) => {
      const ext = extname(f).toLowerCase();
      return ext === '.txt' || ext === '.md';
    })
    .sort((a, b) => a.localeCompare(b));

  if (files.length === 0) {
    throw new Error(`No .txt or .md corpus files found in ${params.inputDir}`);
  }

  const works: Array<CorpusSourceBundle['works'][number]> = [];
  const editions: Array<CorpusSourceBundle['editions'][number]> = [];
  const rights: Array<CorpusSourceBundle['rights'][number]> = [];
  const passages: Array<CorpusSourceBundle['passages'][number]> = [];

  for (let fileIdx = 0; fileIdx < files.length; fileIdx++) {
    const fileName = files[fileIdx]!;
    const rawContent = readFileSync(join(params.inputDir, fileName), 'utf8');
    const baseName = basename(fileName, extname(fileName));
    const slug = baseName
      .toUpperCase()
      .replace(/[^A-Z0-9]+/g, '-')
      .replace(/^-+|-+$/g, '') || `BOOK-${fileIdx + 1}`;

    const workId = `WORK-${slug}`;
    const editionId = `ED-${params.langCode.toUpperCase()}-${slug}-V${params.manifestVersion}`;
    const canonicalTitle = baseName.replace(/[_-]+/g, ' ').trim();

    works.push({
      work_id: workId,
      canonical_title: canonicalTitle,
      original_lang: params.langCode,
      original_script: params.langCode === 'ar' ? 'Arab' : 'Latn',
      author_name: params.authorName ?? 'Bediüzzaman Said Nursî',
      sort_order: fileIdx + 1,
    });

    editions.push({
      edition_id: editionId,
      work_id: workId,
      lang_code: params.langCode,
      script_code: params.langCode === 'ar' ? 'Arab' : 'Latn',
      publisher_name: params.publisherName,
      publication_year: params.publicationYear,
      is_canonical: true,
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

    let currentChapter = 'Giriş';
    let seqNo = 0;

    // Split on blank lines while tracking `## Chapter` headings
    const blocks = rawContent
      .replace(/\r\n/g, '\n')
      .split(/\n{2,}/)
      .map((b) => b.trim())
      .filter(Boolean);

    for (const block of blocks) {
      if (block.startsWith('#')) {
        currentChapter = block.replace(/^#+\s*/, '').trim() || currentChapter;
        continue;
      }

      seqNo++;
      const passageId = `${params.langCode.toUpperCase()}-${slug}-${String(seqNo).padStart(5, '0')}`;
      passages.push({
        passage_id: passageId,
        edition_id: editionId,
        work_id: workId,
        chapter_path: currentChapter,
        seq_no: seqNo,
        page_ref: `Bölüm ${seqNo}`,
        original_text: block,
        speaker_role: 'author',
        speaker_name: params.authorName ?? 'Bediüzzaman Said Nursî',
      });
    }
  }

  return {
    pack_id: params.packId,
    manifest_version: params.manifestVersion,
    channel: 'stable',
    lang_code: params.langCode,
    min_app_version: '1.0.0',
    works,
    editions,
    rights,
    passages,
    lexicon: [],
    situation_themes: [],
    bridge_cards: [],
  };
}
