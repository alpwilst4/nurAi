import 'package:core_domain/core_domain.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:vault_domain/vault_domain.dart';

/// Isolated local SQLite vault implementation (user_vault.db).
/// Never touched during corpus_pack.db atomic blue-green package updates.
final class SqlitePersonalVaultRepository implements PersonalVaultPort {
  SqlitePersonalVaultRepository._(this._db) {
    _initializeSchema();
  }

  factory SqlitePersonalVaultRepository.openFile(String path) {
    return SqlitePersonalVaultRepository._(sqlite3.open(path));
  }

  factory SqlitePersonalVaultRepository.inMemory() {
    return SqlitePersonalVaultRepository._(sqlite3.openInMemory());
  }

  final Database _db;

  void close() => _db.dispose();

  void _initializeSchema() {
    _db.execute('''
      PRAGMA foreign_keys = ON;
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
    ''');
  }

  @override
  Future<Result<List<UserBookmark>, DomainFailure>> listBookmarks() async {
    try {
      final rows = _db.select(
        'SELECT * FROM bookmarks WHERE is_deleted = 0 ORDER BY created_at_utc DESC',
      );
      final bookmarks = rows
          .map(
            (row) => UserBookmark(
              bookmarkId: row['bookmark_id'] as String,
              passageId: PassageId(row['passage_id'] as String),
              editionId: row['edition_id'] as String,
              createdAtUtc: DateTime.parse(row['created_at_utc'] as String),
              label: row['label'] as String?,
            ),
          )
          .toList(growable: false);
      return Success<List<UserBookmark>, DomainFailure>(bookmarks);
    } catch (e) {
      return FailureResult<List<UserBookmark>, DomainFailure>(
        CorpusNotFoundFailure('Failed to read local bookmarks: $e'),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> saveBookmark(UserBookmark bookmark) async {
    try {
      final iso = bookmark.createdAtUtc.toUtc().toIso8601String();
      _db.execute(
        '''
        INSERT INTO bookmarks(bookmark_id, passage_id, edition_id, label, created_at_utc, updated_at_utc, is_deleted)
        VALUES (?, ?, ?, ?, ?, ?, 0)
        ON CONFLICT(bookmark_id) DO UPDATE SET
          label = excluded.label,
          updated_at_utc = excluded.updated_at_utc,
          is_deleted = 0
        ''',
        <Object?>[
          bookmark.bookmarkId,
          bookmark.passageId.value,
          bookmark.editionId,
          bookmark.label,
          iso,
          iso,
        ],
      );
      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to save bookmark: $e'),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> deleteBookmark(String bookmarkId) async {
    try {
      _db.execute(
        'UPDATE bookmarks SET is_deleted = 1, updated_at_utc = ? WHERE bookmark_id = ?',
        <Object?>[DateTime.now().toUtc().toIso8601String(), bookmarkId],
      );
      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to delete bookmark: $e'),
      );
    }
  }

  @override
  Future<Result<List<UserNote>, DomainFailure>> listNotesForPassage(
    PassageId passageId,
  ) async {
    try {
      final rows = _db.select(
        'SELECT * FROM user_notes WHERE passage_id = ? AND is_deleted = 0 ORDER BY updated_at_utc DESC',
        <Object?>[passageId.value],
      );
      final notes = rows
          .map(
            (row) => UserNote(
              noteId: row['note_id'] as String,
              passageId: PassageId(row['passage_id'] as String),
              editionId: row['edition_id'] as String,
              body: row['body'] as String,
              updatedAtUtc: DateTime.parse(row['updated_at_utc'] as String),
            ),
          )
          .toList(growable: false);
      return Success<List<UserNote>, DomainFailure>(notes);
    } catch (e) {
      return FailureResult<List<UserNote>, DomainFailure>(
        CorpusNotFoundFailure('Failed to read passage notes: $e'),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> saveNote(UserNote note) async {
    try {
      final iso = note.updatedAtUtc.toUtc().toIso8601String();
      _db.execute(
        '''
        INSERT INTO user_notes(note_id, passage_id, edition_id, body, created_at_utc, updated_at_utc, is_deleted)
        VALUES (?, ?, ?, ?, ?, ?, 0)
        ON CONFLICT(note_id) DO UPDATE SET
          body = excluded.body,
          updated_at_utc = excluded.updated_at_utc,
          is_deleted = 0
        ''',
        <Object?>[
          note.noteId,
          note.passageId.value,
          note.editionId,
          note.body,
          iso,
          iso,
        ],
      );
      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to save note: $e'),
      );
    }
  }
}
