-- Risale-i Nur AI: Read-Only Signed Corpus Database Schema (corpus_pack.db)
-- SQLite 3.45+ / FTS5 compatible. Supports v1.0 Turkish Core, v1.5 Audio, v2.0 Multilingual Alignment.
PRAGMA foreign_keys = ON;

-- 1. Paket ust verisi ve kriptografik kimlik
CREATE TABLE IF NOT EXISTS pack_metadata (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
) STRICT;

-- 2. Kanonik Eserler (Works)
CREATE TABLE IF NOT EXISTS works (
    work_id TEXT PRIMARY KEY,              -- or. 'WORK-SOZLER'
    canonical_title TEXT NOT NULL,
    original_lang TEXT NOT NULL,           -- ISO 639-1/3: 'tr', 'ar', 'ota'
    original_script TEXT NOT NULL,         -- 'Latn', 'Arab'
    author_name TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0
) STRICT;

-- 3. Baskilar ve Dosya Kokeni (Editions)
CREATE TABLE IF NOT EXISTS editions (
    edition_id TEXT PRIMARY KEY,           -- or. 'ED-TR-2026-AUTH-01'
    work_id TEXT NOT NULL REFERENCES works(work_id) ON DELETE RESTRICT,
    lang_code TEXT NOT NULL,
    script_code TEXT NOT NULL,
    publisher_name TEXT NOT NULL,
    publication_year INTEGER,
    translator_name TEXT,
    editor_name TEXT,
    isbn_or_archive_id TEXT,
    source_file_sha256 TEXT NOT NULL,
    ocr_method TEXT NOT NULL DEFAULT 'digital_master',
    is_canonical INTEGER NOT NULL DEFAULT 0 CHECK (is_canonical IN (0, 1))
) STRICT;

-- 4. Eylem Bazli Telif ve Hak Matrisi (Rights Matrix - Belge yoksa yayinlanmaz)
CREATE TABLE IF NOT EXISTS rights_matrix (
    rights_id TEXT PRIMARY KEY,
    edition_id TEXT NOT NULL UNIQUE REFERENCES editions(edition_id) ON DELETE RESTRICT,
    license_doc_ref TEXT NOT NULL,         -- Imzali izin belgesi arsiv kodu
    jurisdiction_scope TEXT NOT NULL,      -- or. 'TR,GLOBAL' veya 'TR_ONLY'
    valid_until_utc TEXT,                  -- NULL = suresiz
    allow_display INTEGER NOT NULL DEFAULT 0 CHECK (allow_display IN (0, 1)),
    allow_offline_copy INTEGER NOT NULL DEFAULT 0 CHECK (allow_offline_copy IN (0, 1)),
    allow_share_excerpt INTEGER NOT NULL DEFAULT 0 CHECK (allow_share_excerpt IN (0, 1)),
    allow_fts_index INTEGER NOT NULL DEFAULT 0 CHECK (allow_fts_index IN (0, 1)),
    allow_vector_index INTEGER NOT NULL DEFAULT 0 CHECK (allow_vector_index IN (0, 1)),
    allow_model_training INTEGER NOT NULL DEFAULT 0 CHECK (allow_model_training IN (0, 1)),
    allow_audio_synthesis INTEGER NOT NULL DEFAULT 0 CHECK (allow_audio_synthesis IN (0, 1)),
    max_share_chars INTEGER NOT NULL DEFAULT 500
) STRICT;

-- 5. Degismez Kanonik Pasajlar (Passages)
CREATE TABLE IF NOT EXISTS passages (
    passage_id TEXT PRIMARY KEY,           -- Degismez kalici kimlik
    edition_id TEXT NOT NULL REFERENCES editions(edition_id) ON DELETE RESTRICT,
    work_id TEXT NOT NULL REFERENCES works(work_id) ON DELETE RESTRICT,
    chapter_path TEXT NOT NULL,            -- or. 'Birinci Soz / Besmele'
    seq_no INTEGER NOT NULL,
    page_ref TEXT NOT NULL,                -- Basili sayfa araligi veya konum
    epub_cfi TEXT,
    pdf_bbox_json TEXT,
    original_text TEXT NOT NULL,           -- Salt okunur ozgun metin (model yazamaz)
    normalized_search_text TEXT NOT NULL,  -- Turkce/Osmanlica/Arapca arama alani
    sha256_utf8 TEXT NOT NULL,             -- original_text UTF-8 SHA-256 hex
    speaker_role TEXT NOT NULL DEFAULT 'author'
        CHECK (speaker_role IN ('author', 'recipient', 'quoted_person', 'quran_verse', 'hadith', 'prayer', 'editorial_header')),
    speaker_name TEXT NOT NULL,
    recipient_name TEXT,
    duplicate_cluster_id TEXT,             -- Asa-yi Musa / Sualar gibi ortak pasaj kumesi
    UNIQUE (edition_id, seq_no)
) STRICT;

-- 6. Ayri Katmanlar (Transkripsiyon, Tercume, Editor Izahi - Ozgun metinle asla karismaz)
CREATE TABLE IF NOT EXISTS passage_layers (
    layer_id TEXT PRIMARY KEY,
    passage_id TEXT NOT NULL REFERENCES passages(passage_id) ON DELETE CASCADE,
    layer_type TEXT NOT NULL
        CHECK (layer_type IN ('transcription', 'translation', 'editor_note', 'script_variant')),
    lang_code TEXT NOT NULL,
    content TEXT NOT NULL,
    produced_by TEXT NOT NULL,
    approved_by TEXT NOT NULL,
    approved_at_utc TEXT NOT NULL
) STRICT;

-- 7. Cok Dilli Pasaj Hizalama (Faz 2.0 - 1. Gunden Hazir)
CREATE TABLE IF NOT EXISTS passage_alignments (
    alignment_id TEXT PRIMARY KEY,
    source_passage_id TEXT NOT NULL REFERENCES passages(passage_id) ON DELETE CASCADE,
    target_passage_id TEXT NOT NULL REFERENCES passages(passage_id) ON DELETE CASCADE,
    relation_type TEXT NOT NULL CHECK (relation_type IN ('1:1', '1:n', 'n:m', 'approximate')),
    confidence_score REAL NOT NULL CHECK (confidence_score >= 0.0 AND confidence_score <= 1.0),
    approval_status TEXT NOT NULL CHECK (approval_status IN ('approved', 'candidate', 'rejected')),
    reviewer_id TEXT
) STRICT;

-- 8. Baskilar Arasi Kalici Konum Koprusu (Kullanici yer imlerini korur)
CREATE TABLE IF NOT EXISTS edition_passage_bridge (
    old_passage_id TEXT NOT NULL,
    new_passage_id TEXT NOT NULL REFERENCES passages(passage_id) ON DELETE CASCADE,
    mapping_note TEXT,
    PRIMARY KEY (old_passage_id, new_passage_id)
) STRICT;

-- 9. Lugat ve Kavram Esanlamlilari (umutsuzluk -> yeis)
CREATE TABLE IF NOT EXISTS lexicon_entries (
    entry_id TEXT PRIMARY KEY,
    headword TEXT NOT NULL,
    normalized_headword TEXT NOT NULL,
    ottoman_script TEXT,
    root_origin TEXT,
    short_gloss TEXT NOT NULL,
    contextual_note TEXT,
    source_license TEXT NOT NULL
) STRICT;

CREATE TABLE IF NOT EXISTS lexicon_synonyms (
    synonym_normalized TEXT NOT NULL,
    entry_id TEXT NOT NULL REFERENCES lexicon_entries(entry_id) ON DELETE CASCADE,
    weight REAL NOT NULL DEFAULT 1.0,
    PRIMARY KEY (synonym_normalized, entry_id)
) STRICT;

-- 10. Olay -> Risale Kavrami Ontolojisi (Narrative-to-Risale Bridge)
CREATE TABLE IF NOT EXISTS situation_themes (
    theme_code TEXT PRIMARY KEY,           -- or. 'umutsuzluk_basarisizlik'
    parent_category TEXT NOT NULL,         -- or. 'zorluk_imtihan'
    display_title_tr TEXT NOT NULL,
    risale_concepts_csv TEXT NOT NULL,     -- or. 'yeis,tevekkul,sabir,hikmet'
    trigger_keywords_normalized TEXT NOT NULL,
    sensitivity_level TEXT NOT NULL DEFAULT 'standard'
        CHECK (sensitivity_level IN ('standard', 'sensitive_pastoral', 'requires_medical_disclaimer'))
) STRICT;

CREATE TABLE IF NOT EXISTS situation_passage_links (
    theme_code TEXT NOT NULL REFERENCES situation_themes(theme_code) ON DELETE CASCADE,
    passage_id TEXT NOT NULL REFERENCES passages(passage_id) ON DELETE CASCADE,
    relevance_rank INTEGER NOT NULL,
    editorial_rationale TEXT NOT NULL,
    approved_by TEXT NOT NULL,
    PRIMARY KEY (theme_code, passage_id)
) STRICT;

-- 11. Uzman Onayli Kopru Kartlari (3-4 GB RAM cihazlar ve guvenli dusum icin)
CREATE TABLE IF NOT EXISTS verified_bridge_cards (
    card_id TEXT PRIMARY KEY,
    theme_code TEXT NOT NULL REFERENCES situation_themes(theme_code) ON DELETE CASCADE,
    title_tr TEXT NOT NULL,
    summary_strict_tr TEXT NOT NULL,       -- Yalniz bagli pasajlara dayanan, dis tavsiyesiz ozet
    cited_passage_ids_json TEXT NOT NULL,  -- JSON array of passage_id
    reviewer_1_id TEXT NOT NULL,
    reviewer_2_id TEXT NOT NULL,
    approved_at_utc TEXT NOT NULL,
    is_revoked INTEGER NOT NULL DEFAULT 0 CHECK (is_revoked IN (0, 1))
) STRICT;

-- 12. Sesli Kulliyat Kontrati (Faz 1.5 - 1. Gunden Hazir)
CREATE TABLE IF NOT EXISTS audio_tracks (
    track_id TEXT PRIMARY KEY,
    edition_id TEXT NOT NULL REFERENCES editions(edition_id) ON DELETE RESTRICT,
    chapter_path TEXT NOT NULL,
    narrator_name TEXT NOT NULL,
    source_type TEXT NOT NULL CHECK (source_type IN ('human_licensed', 'tts_verified')),
    codec TEXT NOT NULL DEFAULT 'aac_lc_m4a',
    bitrate_kbps INTEGER NOT NULL DEFAULT 48,
    duration_ms INTEGER NOT NULL,
    file_sha256 TEXT NOT NULL,
    r2_object_key TEXT NOT NULL
) STRICT;

CREATE TABLE IF NOT EXISTS audio_segments (
    segment_id TEXT PRIMARY KEY,
    track_id TEXT NOT NULL REFERENCES audio_tracks(track_id) ON DELETE CASCADE,
    passage_id TEXT NOT NULL REFERENCES passages(passage_id) ON DELETE CASCADE,
    start_ms INTEGER NOT NULL,
    end_ms INTEGER NOT NULL,
    alignment_granularity TEXT NOT NULL DEFAULT 'sentence' CHECK (alignment_granularity IN ('sentence', 'word')),
    sacred_text_verified INTEGER NOT NULL DEFAULT 0 CHECK (sacred_text_verified IN (0, 1))
) STRICT;

-- 13. INT8 Vektor Deposu Ust Verisi (sqlite-vec eslestirme kontrati)
CREATE TABLE IF NOT EXISTS passage_vectors_meta (
    passage_id TEXT PRIMARY KEY REFERENCES passages(passage_id) ON DELETE CASCADE,
    embedding_model_rev TEXT NOT NULL,
    dimensions INTEGER NOT NULL DEFAULT 256,
    quantization TEXT NOT NULL DEFAULT 'int8',
    vector_blob BLOB NOT NULL
) STRICT;

-- 14. FTS5 Tam Metin Arama Sanal Tablosu (Ozgun metne dokunmayan normalize alan)
CREATE VIRTUAL TABLE IF NOT EXISTS passages_fts USING fts5(
    passage_id UNINDEXED,
    chapter_path,
    normalized_search_text,
    tokenize = 'unicode61 remove_diacritics 2'
);

-- Performans Indeksleri
CREATE INDEX IF NOT EXISTS idx_passages_edition_seq ON passages(edition_id, seq_no);
CREATE INDEX IF NOT EXISTS idx_passages_work ON passages(work_id);
CREATE INDEX IF NOT EXISTS idx_lexicon_norm ON lexicon_entries(normalized_headword);
CREATE INDEX IF NOT EXISTS idx_situation_links_theme ON situation_passage_links(theme_code, relevance_rank);
CREATE INDEX IF NOT EXISTS idx_bridge_cards_theme ON verified_bridge_cards(theme_code, is_revoked);
CREATE INDEX IF NOT EXISTS idx_audio_segments_passage ON audio_segments(passage_id);
