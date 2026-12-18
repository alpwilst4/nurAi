-- Risale-i Nur AI: Isolated Local User Personal Vault Schema (user_vault.db)
-- Tamamen cihaz icinde saklanir; corpus_pack.db atomik guncellemelerinden bagimsizdir.
PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS vault_meta (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
) STRICT;

CREATE TABLE IF NOT EXISTS bookmarks (
    bookmark_id TEXT PRIMARY KEY,
    passage_id TEXT NOT NULL,
    edition_id TEXT NOT NULL,
    label TEXT,
    created_at_utc TEXT NOT NULL,
    updated_at_utc TEXT NOT NULL,
    is_deleted INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1))
) STRICT;

CREATE TABLE IF NOT EXISTS user_notes (
    note_id TEXT PRIMARY KEY,
    passage_id TEXT NOT NULL,
    edition_id TEXT NOT NULL,
    body TEXT NOT NULL,
    created_at_utc TEXT NOT NULL,
    updated_at_utc TEXT NOT NULL,
    is_deleted INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1))
) STRICT;

CREATE TABLE IF NOT EXISTS highlights (
    highlight_id TEXT PRIMARY KEY,
    passage_id TEXT NOT NULL,
    edition_id TEXT NOT NULL,
    start_utf16 INTEGER NOT NULL CHECK (start_utf16 >= 0),
    end_utf16 INTEGER NOT NULL CHECK (end_utf16 > start_utf16),
    color_token TEXT NOT NULL DEFAULT 'amber',
    created_at_utc TEXT NOT NULL,
    is_deleted INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1))
) STRICT;

CREATE TABLE IF NOT EXISTS reading_positions (
    work_id TEXT PRIMARY KEY,
    edition_id TEXT NOT NULL,
    last_passage_id TEXT NOT NULL,
    audio_position_ms INTEGER NOT NULL DEFAULT 0,
    updated_at_utc TEXT NOT NULL
) STRICT;

-- Varsayilan olarak soru gecmisi kapali; yalniz kullanici acikca acarsa yerelde saklanir
CREATE TABLE IF NOT EXISTS local_preferences (
    pref_key TEXT PRIMARY KEY,
    pref_value TEXT NOT NULL
) STRICT;

CREATE INDEX IF NOT EXISTS idx_bookmarks_passage ON bookmarks(passage_id);
CREATE INDEX IF NOT EXISTS idx_notes_passage ON user_notes(passage_id);
CREATE INDEX IF NOT EXISTS idx_highlights_passage ON highlights(passage_id);
