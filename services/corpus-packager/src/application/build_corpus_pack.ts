import { mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import type {
  ReleaseChannel,
  SignedPackManifest,
} from '@nurai/shared-contracts';
import {
  sha256Hex,
  signPackManifest,
} from '../domain/ed25519_signer.ts';
import {
  assertEditionRightsCompliant,
  type EditionRightsInput,
} from '../domain/rights_gate.ts';
import { normalizeForSearch } from '../domain/turkish_normalizer.ts';

export interface CorpusSourceBundle {
  readonly pack_id: string;
  readonly manifest_version: number;
  readonly channel: ReleaseChannel;
  readonly lang_code: string;
  readonly min_app_version: string;
  readonly works: ReadonlyArray<{
    readonly work_id: string;
    readonly canonical_title: string;
    readonly original_lang: string;
    readonly original_script: string;
    readonly author_name: string;
    readonly sort_order: number;
  }>;
  readonly editions: ReadonlyArray<{
    readonly edition_id: string;
    readonly work_id: string;
    readonly lang_code: string;
    readonly script_code: string;
    readonly publisher_name: string;
    readonly publication_year: number;
    readonly is_canonical: boolean;
  }>;
  readonly rights: ReadonlyArray<EditionRightsInput>;
  readonly passages: ReadonlyArray<{
    readonly passage_id: string;
    readonly edition_id: string;
    readonly work_id: string;
    readonly chapter_path: string;
    readonly seq_no: number;
    readonly page_ref: string;
    readonly original_text: string;
    readonly speaker_role: string;
    readonly speaker_name: string;
    readonly duplicate_cluster_id?: string | null;
  }>;
  readonly lexicon: ReadonlyArray<{
    readonly entry_id: string;
    readonly headword: string;
    readonly ottoman_script: string;
    readonly root_origin: string;
    readonly short_gloss: string;
    readonly source_license: string;
    readonly synonyms: readonly string[];
  }>;
  readonly situation_themes: ReadonlyArray<{
    readonly theme_code: string;
    readonly parent_category: string;
    readonly display_title_tr: string;
    readonly risale_concepts_csv: string;
    readonly trigger_keywords: readonly string[];
    readonly sensitivity_level?: 'standard' | 'sensitive_pastoral' | 'requires_medical_disclaimer';
    readonly passage_links: ReadonlyArray<{
      readonly passage_id: string;
      readonly relevance_rank: number;
      readonly editorial_rationale: string;
      readonly approved_by: string;
    }>;
  }>;
  readonly bridge_cards: ReadonlyArray<{
    readonly card_id: string;
    readonly theme_code: string;
    readonly title_tr: string;
    readonly summary_strict_tr: string;
    readonly cited_passage_ids: readonly string[];
    readonly reviewer_1_id: string;
    readonly reviewer_2_id: string;
  }>;
  readonly audio_tracks?: ReadonlyArray<{
    readonly track_id: string;
    readonly edition_id: string;
    readonly chapter_path: string;
    readonly narrator_name: string;
    readonly source_type: 'human_licensed' | 'tts_verified';
    readonly bitrate_kbps: number;
    readonly duration_ms: number;
    readonly r2_object_key: string;
  }>;
  readonly audio_segments?: ReadonlyArray<{
    readonly segment_id: string;
    readonly track_id: string;
    readonly passage_id: string;
    readonly start_ms: number;
    readonly end_ms: number;
    readonly sacred_text_verified: boolean;
  }>;
  readonly passage_alignments?: ReadonlyArray<{
    readonly alignment_id: string;
    readonly source_passage_id: string;
    readonly target_passage_id: string;
    readonly relation_type: '1:1' | '1:n' | 'n:m' | 'approximate';
    readonly confidence_score: number;
    readonly approval_status: 'approved' | 'candidate' | 'rejected';
    readonly reviewer_id: string;
  }>;
}

export interface BuildPackResult {
  readonly sqlitePath: string;
  readonly manifestPath: string;
  readonly manifest: SignedPackManifest;
  readonly passageCount: number;
}

export function computeHashedTrigramInt8(normalizedText: string): Int8Array {
  const accum = new Float64Array(256);
  const padded = ` ${normalizedText} `;
  if (padded.length >= 3) {
    for (let i = 0; i <= padded.length - 3; i++) {
      let hash = 0x811c9dc5;
      for (let j = 0; j < 3; j++) {
        hash ^= padded.charCodeAt(i + j);
        hash = Math.imul(hash, 0x01000193) >>> 0;
      }
      const bucket = hash & 0xff;
      const sign = ((hash >>> 8) & 1) === 0 ? 1 : -1;
      accum[bucket] += sign;
    }
  }

  let sumSq = 0;
  for (let i = 0; i < 256; i++) {
    sumSq += accum[i]! * accum[i]!;
  }
  const norm = Math.sqrt(sumSq);
  const out = new Int8Array(256);
  if (norm === 0) return out;
  for (let i = 0; i < 256; i++) {
    out[i] = Math.max(-127, Math.min(127, Math.round((accum[i]! / norm) * 127)));
  }
  return out;
}

export interface PrecomputedEmbeddingsInput {
  readonly embedding_model_rev: string;
  readonly dimensions: number;
  readonly vectors_b64: Readonly<Record<string, string>>;
}

export function buildSignedCorpusPack(params: {
  readonly bundle: CorpusSourceBundle;
  readonly schemaSqlPath: string;
  readonly outDir: string;
  readonly privateKeyPem: string;
  readonly keyId: string;
  readonly precomputedEmbeddings?: PrecomputedEmbeddingsInput;
}): BuildPackResult {
  const {
    bundle,
    schemaSqlPath,
    outDir,
    privateKeyPem,
    keyId,
    precomputedEmbeddings,
  } = params;

  // 1. Rights Compliance Gate BEFORE creating any artifact
  const rightsByEdition = new Map<string, EditionRightsInput>();
  for (const r of bundle.rights) {
    rightsByEdition.set(r.edition_id, r);
  }
  for (const ed of bundle.editions) {
    assertEditionRightsCompliant(rightsByEdition.get(ed.edition_id), ed.edition_id);
  }

  mkdirSync(outDir, { recursive: true });
  const sqlitePath = join(outDir, `${bundle.pack_id}.db`);
  rmSync(sqlitePath, { force: true });

  const schemaSql = readFileSync(schemaSqlPath, 'utf8');
  const db = new DatabaseSync(sqlitePath);

  try {
    db.exec(schemaSql);
    db.exec('BEGIN TRANSACTION;');

    const insertMeta = db.prepare(
      'INSERT INTO pack_metadata(key, value) VALUES (?, ?)',
    );
    insertMeta.run('pack_id', bundle.pack_id);
    insertMeta.run('manifest_version', String(bundle.manifest_version));
    insertMeta.run('lang_code', bundle.lang_code);

    const insertWork = db.prepare(
      'INSERT INTO works(work_id, canonical_title, original_lang, original_script, author_name, sort_order) VALUES (?, ?, ?, ?, ?, ?)',
    );
    for (const w of bundle.works) {
      insertWork.run(
        w.work_id,
        w.canonical_title,
        w.original_lang,
        w.original_script,
        w.author_name,
        w.sort_order,
      );
    }

    const insertEdition = db.prepare(
      'INSERT INTO editions(edition_id, work_id, lang_code, script_code, publisher_name, publication_year, source_file_sha256, is_canonical) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
    );
    for (const ed of bundle.editions) {
      insertEdition.run(
        ed.edition_id,
        ed.work_id,
        ed.lang_code,
        ed.script_code,
        ed.publisher_name,
        ed.publication_year,
        sha256Hex(JSON.stringify(ed)),
        ed.is_canonical ? 1 : 0,
      );
    }

    const insertRights = db.prepare(
      `INSERT INTO rights_matrix(
        rights_id, edition_id, license_doc_ref, jurisdiction_scope, valid_until_utc,
        allow_display, allow_offline_copy, allow_share_excerpt, allow_fts_index,
        allow_vector_index, allow_model_training, allow_audio_synthesis, max_share_chars
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    );
    for (const r of bundle.rights) {
      insertRights.run(
        r.rights_id,
        r.edition_id,
        r.license_doc_ref,
        r.jurisdiction_scope,
        r.valid_until_utc,
        r.allow_display ? 1 : 0,
        r.allow_offline_copy ? 1 : 0,
        r.allow_share_excerpt ? 1 : 0,
        r.allow_fts_index ? 1 : 0,
        r.allow_vector_index ? 1 : 0,
        r.allow_model_training ? 1 : 0,
        r.allow_audio_synthesis ? 1 : 0,
        r.max_share_chars,
      );
    }

    const insertPassage = db.prepare(
      `INSERT INTO passages(
        passage_id, edition_id, work_id, chapter_path, seq_no, page_ref,
        original_text, normalized_search_text, sha256_utf8, speaker_role, speaker_name,
        duplicate_cluster_id
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    );
    const insertFts = db.prepare(
      'INSERT INTO passages_fts(passage_id, chapter_path, normalized_search_text) VALUES (?, ?, ?)',
    );
    const insertVec = db.prepare(
      'INSERT INTO passage_vectors_meta(passage_id, embedding_model_rev, dimensions, quantization, vector_blob) VALUES (?, ?, ?, ?, ?)',
    );

    for (const p of bundle.passages) {
      const norm = normalizeForSearch(p.original_text);
      const digest = sha256Hex(p.original_text);
      insertPassage.run(
        p.passage_id,
        p.edition_id,
        p.work_id,
        p.chapter_path,
        p.seq_no,
        p.page_ref,
        p.original_text,
        norm,
        digest,
        p.speaker_role,
        p.speaker_name,
        p.duplicate_cluster_id ?? null,
      );
      insertFts.run(p.passage_id, normalizeForSearch(p.chapter_path), norm);

      const editionRights = rightsByEdition.get(p.edition_id);
      if (editionRights?.allow_vector_index) {
        const precomputedB64 =
          precomputedEmbeddings?.vectors_b64[p.passage_id];
        if (precomputedEmbeddings && precomputedB64) {
          const rawBytes = new Uint8Array(Buffer.from(precomputedB64, 'base64'));
          if (rawBytes.byteLength !== precomputedEmbeddings.dimensions) {
            throw new Error(
              `Embedding dim mismatch for ${p.passage_id}: expected ${precomputedEmbeddings.dimensions}, got ${rawBytes.byteLength}`,
            );
          }
          insertVec.run(
            p.passage_id,
            precomputedEmbeddings.embedding_model_rev,
            precomputedEmbeddings.dimensions,
            'int8',
            rawBytes,
          );
        } else {
          const vec = computeHashedTrigramInt8(
            `${normalizeForSearch(p.chapter_path)} ${norm}`,
          );
          insertVec.run(
            p.passage_id,
            'hashed-trigram-int8-v1',
            256,
            'int8',
            new Uint8Array(vec.buffer, vec.byteOffset, vec.byteLength),
          );
        }
      }
    }

    const insertLex = db.prepare(
      'INSERT INTO lexicon_entries(entry_id, headword, normalized_headword, ottoman_script, root_origin, short_gloss, source_license) VALUES (?, ?, ?, ?, ?, ?, ?)',
    );
    const insertSyn = db.prepare(
      'INSERT INTO lexicon_synonyms(synonym_normalized, entry_id, weight) VALUES (?, ?, 1.0)',
    );
    for (const lex of bundle.lexicon) {
      insertLex.run(
        lex.entry_id,
        lex.headword,
        normalizeForSearch(lex.headword),
        lex.ottoman_script,
        lex.root_origin,
        lex.short_gloss,
        lex.source_license,
      );
      const seenSyns = new Set<string>();
      for (const syn of lex.synonyms) {
        const normSyn = normalizeForSearch(syn);
        if (!normSyn || seenSyns.has(normSyn)) continue;
        seenSyns.add(normSyn);
        insertSyn.run(normSyn, lex.entry_id);
      }
    }

    const insertTheme = db.prepare(
      'INSERT INTO situation_themes(theme_code, parent_category, display_title_tr, risale_concepts_csv, trigger_keywords_normalized, sensitivity_level) VALUES (?, ?, ?, ?, ?, ?)',
    );
    const insertLink = db.prepare(
      'INSERT INTO situation_passage_links(theme_code, passage_id, relevance_rank, editorial_rationale, approved_by) VALUES (?, ?, ?, ?, ?)',
    );
    for (const t of bundle.situation_themes) {
      insertTheme.run(
        t.theme_code,
        t.parent_category,
        t.display_title_tr,
        t.risale_concepts_csv,
        t.trigger_keywords.map(normalizeForSearch).join(','),
        t.sensitivity_level ?? 'standard',
      );
      for (const l of t.passage_links) {
        insertLink.run(
          t.theme_code,
          l.passage_id,
          l.relevance_rank,
          l.editorial_rationale,
          l.approved_by,
        );
      }
    }

    const insertCard = db.prepare(
      `INSERT INTO verified_bridge_cards(
        card_id, theme_code, title_tr, summary_strict_tr,
        cited_passage_ids_json, reviewer_1_id, reviewer_2_id, approved_at_utc, is_revoked
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0)`,
    );
    const nowIso = new Date().toISOString();
    for (const c of bundle.bridge_cards) {
      insertCard.run(
        c.card_id,
        c.theme_code,
        c.title_tr,
        c.summary_strict_tr,
        JSON.stringify(c.cited_passage_ids),
        c.reviewer_1_id,
        c.reviewer_2_id,
        nowIso,
      );
    }

    if (bundle.audio_tracks && bundle.audio_tracks.length > 0) {
      const insertTrack = db.prepare(
        `INSERT INTO audio_tracks(
          track_id, edition_id, chapter_path, narrator_name, source_type,
          codec, bitrate_kbps, duration_ms, file_sha256, r2_object_key
        ) VALUES (?, ?, ?, ?, ?, 'aac_lc_m4a', ?, ?, ?, ?)`,
      );
      for (const t of bundle.audio_tracks) {
        insertTrack.run(
          t.track_id,
          t.edition_id,
          t.chapter_path,
          t.narrator_name,
          t.source_type,
          t.bitrate_kbps,
          t.duration_ms,
          sha256Hex(t.r2_object_key),
          t.r2_object_key,
        );
      }
    }

    if (bundle.audio_segments && bundle.audio_segments.length > 0) {
      const insertSeg = db.prepare(
        `INSERT INTO audio_segments(
          segment_id, track_id, passage_id, start_ms, end_ms,
          alignment_granularity, sacred_text_verified
        ) VALUES (?, ?, ?, ?, ?, 'sentence', ?)`,
      );
      for (const s of bundle.audio_segments) {
        insertSeg.run(
          s.segment_id,
          s.track_id,
          s.passage_id,
          s.start_ms,
          s.end_ms,
          s.sacred_text_verified ? 1 : 0,
        );
      }
    }

    if (bundle.passage_alignments && bundle.passage_alignments.length > 0) {
      const passageById = new Map(bundle.passages.map((p) => [p.passage_id, p]));
      const editionById = new Map(bundle.editions.map((e) => [e.edition_id, e]));
      const insertAln = db.prepare(
        `INSERT INTO passage_alignments(
          alignment_id, source_passage_id, target_passage_id, relation_type,
          confidence_score, approval_status, reviewer_id
        ) VALUES (?, ?, ?, ?, ?, ?, ?)`,
      );
      for (const a of bundle.passage_alignments) {
        const sp = passageById.get(a.source_passage_id);
        const tp = passageById.get(a.target_passage_id);
        if (!sp || !tp) {
          throw new Error(`Alignment ${a.alignment_id} references unknown passage`);
        }
        const se = editionById.get(sp.edition_id);
        const te = editionById.get(tp.edition_id);
        // R47 Guard: Prevent cross-language Turkish fallback copy from ever being marked approved
        if (
          a.approval_status === 'approved' &&
          se &&
          te &&
          se.lang_code !== te.lang_code &&
          sha256Hex(sp.original_text) === sha256Hex(tp.original_text)
        ) {
          throw new Error(
            `R47 violation: alignment ${a.alignment_id} marks identical fallback text as approved translation`,
          );
        }
        insertAln.run(
          a.alignment_id,
          a.source_passage_id,
          a.target_passage_id,
          a.relation_type,
          a.confidence_score,
          a.approval_status,
          a.reviewer_id,
        );
      }
    }

    db.exec('COMMIT;');

    const integrityRow = db.prepare('PRAGMA integrity_check;').get() as {
      integrity_check: string;
    };
    if (integrityRow.integrity_check !== 'ok') {
      throw new Error(`SQLite integrity check failed: ${integrityRow.integrity_check}`);
    }
    const fkRows = db.prepare('PRAGMA foreign_key_check;').all();
    if (fkRows.length > 0) {
      throw new Error(`SQLite foreign_key_check failed with ${fkRows.length} rows`);
    }
  } finally {
    db.close();
  }

  const dbBytes = readFileSync(sqlitePath);
  const fullSha = sha256Hex(dbBytes);
  const issuedAt = new Date();
  const expiresAt = new Date(issuedAt.getTime() + 90 * 24 * 60 * 60 * 1000);

  const manifest = signPackManifest({
    keyId,
    privateKey: privateKeyPem,
    payload: {
      manifest_version: bundle.manifest_version,
      pack_id: bundle.pack_id,
      channel: bundle.channel,
      lang_code: bundle.lang_code,
      min_app_version: bundle.min_app_version,
      issued_at_utc: issuedAt.toISOString(),
      expires_at_utc: expiresAt.toISOString(),
      full_artifact_sha256: fullSha,
      chunks: [
        {
          index: 0,
          relative_url: `packs/${bundle.pack_id}/${bundle.pack_id}.db`,
          size_bytes: dbBytes.byteLength,
          sha256: fullSha,
        },
      ],
      revoked_card_ids: [],
      revoked_pack_ids: [],
    },
  });

  const manifestPath = join(dirname(sqlitePath), 'manifest.json');
  writeFileSync(manifestPath, `${JSON.stringify(manifest, null, 2)}\n`, 'utf8');

  return {
    sqlitePath,
    manifestPath,
    manifest,
    passageCount: bundle.passages.length,
  };
}
