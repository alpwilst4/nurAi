import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:vault_domain/vault_domain.dart';

/// Isolated local SQLite vault implementation (user_vault.db).
/// Never touched during corpus_pack.db atomic blue-green package updates.
final class SqlitePersonalVaultRepository
    implements PersonalVaultPort, ChatHistoryPort {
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
      CREATE TABLE IF NOT EXISTS saved_books (
        book_bookmark_id TEXT PRIMARY KEY,
        work_id TEXT NOT NULL,
        lang_code TEXT NOT NULL,
        work_title TEXT NOT NULL,
        edition_id TEXT,
        created_at_utc TEXT NOT NULL,
        updated_at_utc TEXT NOT NULL,
        is_deleted INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1))
      ) STRICT;
      CREATE INDEX IF NOT EXISTS idx_saved_books_created
        ON saved_books(is_deleted, created_at_utc DESC);
      CREATE TABLE IF NOT EXISTS chat_sessions (
        session_id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        created_at_utc TEXT NOT NULL,
        updated_at_utc TEXT NOT NULL,
        is_deleted INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1))
      ) STRICT;
      CREATE TABLE IF NOT EXISTS saved_chat_sessions (
        session_id TEXT PRIMARY KEY,
        saved_at_utc TEXT NOT NULL,
        updated_at_utc TEXT NOT NULL,
        is_deleted INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1)),
        FOREIGN KEY (session_id) REFERENCES chat_sessions(session_id) ON DELETE CASCADE
      ) STRICT;
      CREATE INDEX IF NOT EXISTS idx_saved_chat_sessions_saved
        ON saved_chat_sessions(is_deleted, saved_at_utc DESC);
      CREATE TABLE IF NOT EXISTS saved_chat_turns (
        saved_turn_id TEXT PRIMARY KEY,
        session_id TEXT,
        turn_index INTEGER,
        session_title TEXT,
        question_text TEXT NOT NULL,
        reply_text TEXT NOT NULL,
        answer_kind TEXT NOT NULL DEFAULT 'verified_bridge',
        cited_passage_ids_json TEXT NOT NULL,
        saved_at_utc TEXT NOT NULL,
        updated_at_utc TEXT NOT NULL,
        is_deleted INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1))
      ) STRICT;
      CREATE INDEX IF NOT EXISTS idx_saved_chat_turns_saved
        ON saved_chat_turns(is_deleted, saved_at_utc DESC);
      CREATE TABLE IF NOT EXISTS chat_turns (
        turn_id TEXT PRIMARY KEY,
        session_id TEXT NOT NULL,
        turn_index INTEGER NOT NULL,
        question_text TEXT NOT NULL,
        reply_text TEXT NOT NULL,
        answer_kind TEXT NOT NULL,
        cited_passage_ids_json TEXT NOT NULL,
        anchor_theme_codes_json TEXT NOT NULL,
        anchor_user_text TEXT,
        shown_passage_ids_json TEXT NOT NULL,
        shown_card_ids_json TEXT NOT NULL,
        continuation_pivot_passage_id TEXT,
        created_at_utc TEXT NOT NULL,
        UNIQUE(session_id, turn_index),
        FOREIGN KEY (session_id) REFERENCES chat_sessions(session_id) ON DELETE CASCADE
      ) STRICT;
      CREATE INDEX IF NOT EXISTS idx_chat_sessions_updated
        ON chat_sessions(is_deleted, updated_at_utc DESC);
      CREATE INDEX IF NOT EXISTS idx_chat_turns_session_order
        ON chat_turns(session_id, turn_index ASC);
      CREATE VIRTUAL TABLE IF NOT EXISTS chat_turns_fts USING fts5(
        session_id UNINDEXED,
        turn_id UNINDEXED,
        turn_index UNINDEXED,
        session_title_norm,
        question_norm,
        reply_norm,
        tokenize = 'unicode61'
      );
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

  @override
  Future<Result<List<SavedBook>, DomainFailure>> listSavedBooks() async {
    try {
      final rows = _db.select(
        'SELECT * FROM saved_books WHERE is_deleted = 0 ORDER BY created_at_utc DESC',
      );
      final books = rows
          .map(
            (row) => SavedBook(
              bookBookmarkId: row['book_bookmark_id'] as String,
              workId: row['work_id'] as String,
              langCode: row['lang_code'] as String,
              workTitle: row['work_title'] as String,
              editionId: row['edition_id'] as String?,
              createdAtUtc: DateTime.parse(row['created_at_utc'] as String),
            ),
          )
          .toList(growable: false);
      return Success<List<SavedBook>, DomainFailure>(books);
    } catch (e) {
      return FailureResult<List<SavedBook>, DomainFailure>(
        CorpusNotFoundFailure('Failed to read saved books: $e'),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> saveBook(SavedBook book) async {
    try {
      final iso = book.createdAtUtc.toUtc().toIso8601String();
      _db.execute(
        '''
        INSERT INTO saved_books(
          book_bookmark_id, work_id, lang_code, work_title, edition_id,
          created_at_utc, updated_at_utc, is_deleted
        ) VALUES (?, ?, ?, ?, ?, ?, ?, 0)
        ON CONFLICT(book_bookmark_id) DO UPDATE SET
          work_id = excluded.work_id,
          lang_code = excluded.lang_code,
          work_title = excluded.work_title,
          edition_id = excluded.edition_id,
          created_at_utc = excluded.created_at_utc,
          updated_at_utc = excluded.updated_at_utc,
          is_deleted = 0
        ''',
        <Object?>[
          book.bookBookmarkId,
          book.workId,
          book.langCode.toLowerCase(),
          book.workTitle,
          book.editionId,
          iso,
          iso,
        ],
      );
      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to save book: $e'),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> deleteSavedBook(
    String bookBookmarkId,
  ) async {
    try {
      _db.execute(
        'UPDATE saved_books SET is_deleted = 1, updated_at_utc = ? WHERE book_bookmark_id = ?',
        <Object?>[DateTime.now().toUtc().toIso8601String(), bookBookmarkId],
      );
      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to delete saved book: $e'),
      );
    }
  }

  @override
  Future<Result<List<SavedChatSession>, DomainFailure>>
      listSavedChatSessions() async {
    try {
      final rows = _db.select(
        '''
        SELECT
          sc.session_id,
          sc.saved_at_utc,
          s.title,
          s.updated_at_utc AS session_updated_at_utc,
          COUNT(t.turn_id) AS turn_count,
          COALESCE(
            (
              SELECT CASE
                WHEN length(trim(lt.reply_text)) > 0 THEN lt.reply_text
                ELSE lt.question_text
              END
              FROM chat_turns lt
              WHERE lt.session_id = s.session_id
              ORDER BY lt.turn_index DESC
              LIMIT 1
            ),
            ''
          ) AS last_preview
        FROM saved_chat_sessions sc
        JOIN chat_sessions s ON s.session_id = sc.session_id AND s.is_deleted = 0
        LEFT JOIN chat_turns t ON t.session_id = s.session_id
        WHERE sc.is_deleted = 0
        GROUP BY sc.session_id
        ORDER BY sc.saved_at_utc DESC
        ''',
      );
      final sessions = rows
          .map(
            (row) => SavedChatSession(
              sessionId: row['session_id'] as String,
              title: row['title'] as String,
              savedAtUtc: DateTime.parse(row['saved_at_utc'] as String),
              turnCount: (row['turn_count'] as num).toInt(),
              lastMessagePreview:
                  _truncatePreview(row['last_preview'] as String? ?? ''),
              sessionUpdatedAtUtc:
                  DateTime.parse(row['session_updated_at_utc'] as String),
            ),
          )
          .toList(growable: false);
      return Success<List<SavedChatSession>, DomainFailure>(sessions);
    } catch (e) {
      return FailureResult<List<SavedChatSession>, DomainFailure>(
        CorpusNotFoundFailure('Failed to list saved chat sessions: $e'),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> saveChatSessionBookmark({
    required String sessionId,
    required DateTime savedAtUtc,
  }) async {
    try {
      final iso = savedAtUtc.toUtc().toIso8601String();
      _db.execute(
        '''
        INSERT INTO saved_chat_sessions(session_id, saved_at_utc, updated_at_utc, is_deleted)
        VALUES (?, ?, ?, 0)
        ON CONFLICT(session_id) DO UPDATE SET
          saved_at_utc = excluded.saved_at_utc,
          updated_at_utc = excluded.updated_at_utc,
          is_deleted = 0
        ''',
        <Object?>[sessionId, iso, iso],
      );
      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to save chat session bookmark: $e'),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> deleteChatSessionBookmark(
    String sessionId,
  ) async {
    try {
      _db.execute(
        'UPDATE saved_chat_sessions SET is_deleted = 1, updated_at_utc = ? WHERE session_id = ?',
        <Object?>[DateTime.now().toUtc().toIso8601String(), sessionId],
      );
      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to delete chat session bookmark: $e'),
      );
    }
  }

  @override
  Future<Result<List<SavedChatTurn>, DomainFailure>>
      listSavedChatTurns() async {
    try {
      final rows = _db.select(
        'SELECT * FROM saved_chat_turns WHERE is_deleted = 0 ORDER BY saved_at_utc DESC',
      );
      final turns = rows.map((row) {
        final citedRaw = jsonDecode(row['cited_passage_ids_json'] as String)
            as List<dynamic>;
        return SavedChatTurn(
          savedTurnId: row['saved_turn_id'] as String,
          sessionId: row['session_id'] as String?,
          turnIndex: (row['turn_index'] as num?)?.toInt(),
          sessionTitle: row['session_title'] as String?,
          questionText: row['question_text'] as String,
          replyText: row['reply_text'] as String,
          answerKind: row['answer_kind'] as String? ?? 'verified_bridge',
          citedPassageIds: citedRaw
              .map((e) => PassageId(e as String))
              .toList(growable: false),
          savedAtUtc: DateTime.parse(row['saved_at_utc'] as String),
        );
      }).toList(growable: false);
      return Success<List<SavedChatTurn>, DomainFailure>(turns);
    } catch (e) {
      return FailureResult<List<SavedChatTurn>, DomainFailure>(
        CorpusNotFoundFailure('Failed to list saved chat turns: $e'),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> saveChatTurnBookmark(
    SavedChatTurn turn,
  ) async {
    try {
      final iso = turn.savedAtUtc.toUtc().toIso8601String();
      final citedJson = jsonEncode(
        turn.citedPassageIds.map((id) => id.value).toList(growable: false),
      );
      _db.execute(
        '''
        INSERT INTO saved_chat_turns(
          saved_turn_id, session_id, turn_index, session_title,
          question_text, reply_text, answer_kind, cited_passage_ids_json,
          saved_at_utc, updated_at_utc, is_deleted
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)
        ON CONFLICT(saved_turn_id) DO UPDATE SET
          session_id = excluded.session_id,
          turn_index = excluded.turn_index,
          session_title = excluded.session_title,
          question_text = excluded.question_text,
          reply_text = excluded.reply_text,
          answer_kind = excluded.answer_kind,
          cited_passage_ids_json = excluded.cited_passage_ids_json,
          saved_at_utc = excluded.saved_at_utc,
          updated_at_utc = excluded.updated_at_utc,
          is_deleted = 0
        ''',
        <Object?>[
          turn.savedTurnId,
          turn.sessionId,
          turn.turnIndex,
          turn.sessionTitle,
          turn.questionText,
          turn.replyText,
          turn.answerKind,
          citedJson,
          iso,
          iso,
        ],
      );
      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to save chat turn bookmark: $e'),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> deleteSavedChatTurn(
    String savedTurnId,
  ) async {
    try {
      _db.execute(
        'UPDATE saved_chat_turns SET is_deleted = 1, updated_at_utc = ? WHERE saved_turn_id = ?',
        <Object?>[DateTime.now().toUtc().toIso8601String(), savedTurnId],
      );
      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to delete saved chat turn: $e'),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> upsertChatSession({
    required String sessionId,
    required String title,
    required DateTime createdAtUtc,
    required DateTime updatedAtUtc,
  }) async {
    try {
      final cleanTitle = title.trim().isEmpty ? 'Yeni Sohbet' : title.trim();
      final createdIso = createdAtUtc.toUtc().toIso8601String();
      final updatedIso = updatedAtUtc.toUtc().toIso8601String();
      _db.execute(
        '''
        INSERT INTO chat_sessions(session_id, title, created_at_utc, updated_at_utc, is_deleted)
        VALUES (?, ?, ?, ?, 0)
        ON CONFLICT(session_id) DO UPDATE SET
          title = excluded.title,
          updated_at_utc = excluded.updated_at_utc,
          is_deleted = 0
        ''',
        <Object?>[sessionId, cleanTitle, createdIso, updatedIso],
      );
      _db.execute(
        '''
        UPDATE chat_turns_fts
        SET session_title_norm = ?
        WHERE session_id = ?
        ''',
        <Object?>[_normalizeTurkish(cleanTitle), sessionId],
      );
      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to save chat session: $e'),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> saveChatTurn(StoredChatTurn turn) async {
    try {
      final createdIso = turn.createdAtUtc.toUtc().toIso8601String();
      final citedJson = jsonEncode(
        turn.citedPassageIds.map((id) => id.value).toList(growable: false),
      );
      final themesJson = jsonEncode(turn.anchorThemeCodes);
      final shownPassagesJson = jsonEncode(
        turn.shownPassageIds.map((id) => id.value).toList(growable: false),
      );
      final shownCardsJson = jsonEncode(turn.shownCardIds);

      final sessionRows = _db.select(
        'SELECT title FROM chat_sessions WHERE session_id = ?',
        <Object?>[turn.sessionId],
      );
      final sessionTitle = sessionRows.isNotEmpty
          ? (sessionRows.first['title'] as String)
          : _deriveFallbackTitle(turn.questionText);
      if (sessionRows.isEmpty) {
        _db.execute(
          '''
          INSERT INTO chat_sessions(session_id, title, created_at_utc, updated_at_utc, is_deleted)
          VALUES (?, ?, ?, ?, 0)
          ''',
          <Object?>[turn.sessionId, sessionTitle, createdIso, createdIso],
        );
      }

      _db.execute('BEGIN');
      try {
        // Delete existing row in FTS first (for replace/update idempotency).
        _db.execute(
          'DELETE FROM chat_turns_fts WHERE turn_id = ? OR (session_id = ? AND turn_index = ?)',
          <Object?>[turn.turnId, turn.sessionId, turn.turnIndex],
        );
        _db.execute(
          'DELETE FROM chat_turns WHERE session_id = ? AND turn_index = ? AND turn_id != ?',
          <Object?>[turn.sessionId, turn.turnIndex, turn.turnId],
        );
        _db.execute(
          '''
          INSERT INTO chat_turns(
            turn_id, session_id, turn_index, question_text, reply_text,
            answer_kind, cited_passage_ids_json, anchor_theme_codes_json,
            anchor_user_text, shown_passage_ids_json, shown_card_ids_json,
            continuation_pivot_passage_id, created_at_utc
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          ON CONFLICT(turn_id) DO UPDATE SET
            turn_index = excluded.turn_index,
            question_text = excluded.question_text,
            reply_text = excluded.reply_text,
            answer_kind = excluded.answer_kind,
            cited_passage_ids_json = excluded.cited_passage_ids_json,
            anchor_theme_codes_json = excluded.anchor_theme_codes_json,
            anchor_user_text = excluded.anchor_user_text,
            shown_passage_ids_json = excluded.shown_passage_ids_json,
            shown_card_ids_json = excluded.shown_card_ids_json,
            continuation_pivot_passage_id = excluded.continuation_pivot_passage_id,
            created_at_utc = excluded.created_at_utc
          ''',
          <Object?>[
            turn.turnId,
            turn.sessionId,
            turn.turnIndex,
            turn.questionText,
            turn.replyText,
            turn.answerKind,
            citedJson,
            themesJson,
            turn.anchorUserText,
            shownPassagesJson,
            shownCardsJson,
            turn.continuationPivotPassageId?.value,
            createdIso,
          ],
        );
        _db.execute(
          '''
          INSERT INTO chat_turns_fts(
            session_id, turn_id, turn_index,
            session_title_norm, question_norm, reply_norm
          ) VALUES (?, ?, ?, ?, ?, ?)
          ''',
          <Object?>[
            turn.sessionId,
            turn.turnId,
            turn.turnIndex,
            _normalizeTurkish(sessionTitle),
            _normalizeTurkish(turn.questionText),
            _normalizeTurkish(turn.replyText),
          ],
        );
        _db.execute(
          'UPDATE chat_sessions SET updated_at_utc = ?, is_deleted = 0 WHERE session_id = ?',
          <Object?>[createdIso, turn.sessionId],
        );
        _db.execute('COMMIT');
      } catch (_) {
        _db.execute('ROLLBACK');
        rethrow;
      }

      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to save chat turn: $e'),
      );
    }
  }

  @override
  Future<Result<List<ChatSessionSummary>, DomainFailure>> listChatSessions({
    int limit = 100,
  }) async {
    try {
      final rows = _db.select(
        '''
        SELECT
          s.session_id,
          s.title,
          s.created_at_utc,
          s.updated_at_utc,
          COUNT(t.turn_id) AS turn_count,
          COALESCE(
            (
              SELECT CASE
                WHEN length(trim(lt.reply_text)) > 0 THEN lt.reply_text
                ELSE lt.question_text
              END
              FROM chat_turns lt
              WHERE lt.session_id = s.session_id
              ORDER BY lt.turn_index DESC
              LIMIT 1
            ),
            ''
          ) AS last_preview
        FROM chat_sessions s
        LEFT JOIN chat_turns t ON t.session_id = s.session_id
        WHERE s.is_deleted = 0
        GROUP BY s.session_id
        ORDER BY s.updated_at_utc DESC
        LIMIT ?
        ''',
        <Object?>[limit],
      );
      final sessions = rows
          .map(
            (row) => ChatSessionSummary(
              sessionId: row['session_id'] as String,
              title: row['title'] as String,
              createdAtUtc: DateTime.parse(row['created_at_utc'] as String),
              updatedAtUtc: DateTime.parse(row['updated_at_utc'] as String),
              turnCount: (row['turn_count'] as num).toInt(),
              lastMessagePreview:
                  _truncatePreview(row['last_preview'] as String? ?? ''),
            ),
          )
          .toList(growable: false);
      return Success<List<ChatSessionSummary>, DomainFailure>(sessions);
    } catch (e) {
      return FailureResult<List<ChatSessionSummary>, DomainFailure>(
        CorpusNotFoundFailure('Failed to list chat sessions: $e'),
      );
    }
  }

  @override
  Future<Result<StoredChatSession?, DomainFailure>> loadChatSession(
    String sessionId,
  ) async {
    try {
      final sessionRows = _db.select(
        '''
        SELECT session_id, title, created_at_utc, updated_at_utc
        FROM chat_sessions
        WHERE session_id = ? AND is_deleted = 0
        LIMIT 1
        ''',
        <Object?>[sessionId],
      );
      if (sessionRows.isEmpty) {
        return const Success<StoredChatSession?, DomainFailure>(null);
      }
      final sRow = sessionRows.first;
      final turnRows = _db.select(
        '''
        SELECT *
        FROM chat_turns
        WHERE session_id = ?
        ORDER BY turn_index ASC
        ''',
        <Object?>[sessionId],
      );
      final turns = turnRows.map(_mapTurnRow).toList(growable: false);
      final lastPreview = turns.isEmpty
          ? ''
          : _truncatePreview(
              turns.last.replyText.trim().isNotEmpty
                  ? turns.last.replyText
                  : turns.last.questionText,
            );
      return Success<StoredChatSession?, DomainFailure>(
        StoredChatSession(
          summary: ChatSessionSummary(
            sessionId: sRow['session_id'] as String,
            title: sRow['title'] as String,
            createdAtUtc: DateTime.parse(sRow['created_at_utc'] as String),
            updatedAtUtc: DateTime.parse(sRow['updated_at_utc'] as String),
            turnCount: turns.length,
            lastMessagePreview: lastPreview,
          ),
          turns: turns,
        ),
      );
    } catch (e) {
      return FailureResult<StoredChatSession?, DomainFailure>(
        CorpusNotFoundFailure('Failed to load chat session: $e'),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> deleteChatSession(
    String sessionId,
  ) async {
    try {
      final nowIso = DateTime.now().toUtc().toIso8601String();
      _db.execute('BEGIN');
      try {
        _db.execute(
          'UPDATE chat_sessions SET is_deleted = 1, updated_at_utc = ? WHERE session_id = ?',
          <Object?>[nowIso, sessionId],
        );
        _db.execute(
          'UPDATE saved_chat_sessions SET is_deleted = 1, updated_at_utc = ? WHERE session_id = ?',
          <Object?>[nowIso, sessionId],
        );
        _db.execute(
          'DELETE FROM chat_turns_fts WHERE session_id = ?',
          <Object?>[sessionId],
        );
        _db.execute('COMMIT');
      } catch (_) {
        _db.execute('ROLLBACK');
        rethrow;
      }
      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to delete chat session: $e'),
      );
    }
  }

  @override
  Future<Result<List<ChatSearchHit>, DomainFailure>> searchChats(
    String query, {
    int limit = 50,
  }) async {
    try {
      final normQuery = _normalizeTurkish(query).trim();
      if (normQuery.isEmpty) {
        return const Success<List<ChatSearchHit>, DomainFailure>(
          <ChatSearchHit>[],
        );
      }
      final tokens = normQuery
          .split(' ')
          .where((t) => t.isNotEmpty)
          .toList(growable: false);
      if (tokens.isEmpty) {
        return const Success<List<ChatSearchHit>, DomainFailure>(
          <ChatSearchHit>[],
        );
      }

      final hits = <ChatSearchHit>[];
      final seenKeys = <String>{};

      // 1. Primary fast FTS5 prefix match across normalized title, question, reply.
      final ftsExpr = tokens.map((t) => '"$t"*').join(' ');
      final ftsRows = _db.select(
        '''
        SELECT
          s.session_id,
          s.title,
          t.turn_index,
          t.question_text,
          t.reply_text,
          t.created_at_utc
        FROM chat_turns_fts f
        JOIN chat_sessions s ON s.session_id = f.session_id AND s.is_deleted = 0
        JOIN chat_turns t ON t.turn_id = f.turn_id
        WHERE chat_turns_fts MATCH ?
        ORDER BY bm25(chat_turns_fts), t.created_at_utc DESC
        LIMIT ?
        ''',
        <Object?>[ftsExpr, limit],
      );
      for (final row in ftsRows) {
        final key = '${row['session_id']}#${row['turn_index']}';
        if (seenKeys.add(key)) {
          hits.add(_buildSearchHit(row, tokens, normQuery));
        }
      }

      // 2. Mid-word substring fallback over normalized FTS columns (e.g. "vekkul" -> "tevekkül").
      if (hits.length < limit) {
        final remaining = limit - hits.length;
        final likeConditions = List<String>.filled(
          tokens.length,
          '(f.session_title_norm LIKE ? OR f.question_norm LIKE ? OR f.reply_norm LIKE ?)',
        ).join(' AND ');
        final args = <Object?>[];
        for (final token in tokens) {
          final pattern = '%$token%';
          args
            ..add(pattern)
            ..add(pattern)
            ..add(pattern);
        }
        args.add(remaining * 2);

        final likeRows = _db.select(
          '''
          SELECT
            s.session_id,
            s.title,
            t.turn_index,
            t.question_text,
            t.reply_text,
            t.created_at_utc
          FROM chat_turns_fts f
          JOIN chat_sessions s ON s.session_id = f.session_id AND s.is_deleted = 0
          JOIN chat_turns t ON t.turn_id = f.turn_id
          WHERE $likeConditions
          ORDER BY t.created_at_utc DESC
          LIMIT ?
          ''',
          args,
        );
        for (final row in likeRows) {
          if (hits.length >= limit) break;
          final key = '${row['session_id']}#${row['turn_index']}';
          if (seenKeys.add(key)) {
            hits.add(_buildSearchHit(row, tokens, normQuery));
          }
        }
      }

      return Success<List<ChatSearchHit>, DomainFailure>(hits);
    } catch (e) {
      return FailureResult<List<ChatSearchHit>, DomainFailure>(
        CorpusNotFoundFailure('Failed to search chat history: $e'),
      );
    }
  }

  StoredChatTurn _mapTurnRow(Row row) {
    final citedRaw = jsonDecode(row['cited_passage_ids_json'] as String)
        as List<dynamic>;
    final themesRaw = jsonDecode(row['anchor_theme_codes_json'] as String)
        as List<dynamic>;
    final shownPassagesRaw = jsonDecode(row['shown_passage_ids_json'] as String)
        as List<dynamic>;
    final shownCardsRaw = jsonDecode(row['shown_card_ids_json'] as String)
        as List<dynamic>;
    final pivotRaw = row['continuation_pivot_passage_id'] as String?;

    return StoredChatTurn(
      turnId: row['turn_id'] as String,
      sessionId: row['session_id'] as String,
      turnIndex: (row['turn_index'] as num).toInt(),
      questionText: row['question_text'] as String,
      replyText: row['reply_text'] as String,
      answerKind: row['answer_kind'] as String,
      citedPassageIds: citedRaw
          .map((e) => PassageId(e as String))
          .toList(growable: false),
      anchorThemeCodes:
          themesRaw.map((e) => e as String).toList(growable: false),
      anchorUserText: row['anchor_user_text'] as String?,
      shownPassageIds: shownPassagesRaw
          .map((e) => PassageId(e as String))
          .toList(growable: false),
      shownCardIds:
          shownCardsRaw.map((e) => e as String).toList(growable: false),
      continuationPivotPassageId:
          pivotRaw == null || pivotRaw.isEmpty ? null : PassageId(pivotRaw),
      createdAtUtc: DateTime.parse(row['created_at_utc'] as String),
    );
  }

  ChatSearchHit _buildSearchHit(
    Row row,
    List<String> tokens,
    String normQuery,
  ) {
    final question = row['question_text'] as String;
    final reply = row['reply_text'] as String;
    final title = row['title'] as String;

    final qNorm = _normalizeTurkish(question);
    final rNorm = _normalizeTurkish(reply);

    final matchedInQuestion = qNorm.contains(normQuery) ||
        tokens.every(qNorm.contains);
    final matchedInReply = rNorm.contains(normQuery) ||
        tokens.every(rNorm.contains);

    final String sourceText;
    final bool inQuestionFlag;
    if (matchedInQuestion) {
      sourceText = question;
      inQuestionFlag = true;
    } else if (matchedInReply) {
      sourceText = reply;
      inQuestionFlag = false;
    } else {
      sourceText = reply.trim().isNotEmpty ? reply : question;
      inQuestionFlag = reply.trim().isEmpty;
    }

    return ChatSearchHit(
      sessionId: row['session_id'] as String,
      sessionTitle: title,
      turnIndex: (row['turn_index'] as num).toInt(),
      matchedSnippet: _extractCenteredSnippet(sourceText, normQuery, tokens),
      matchedInQuestion: inQuestionFlag,
      turnCreatedAtUtc: DateTime.parse(row['created_at_utc'] as String),
    );
  }

  static String _deriveFallbackTitle(String text) {
    final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (clean.isEmpty) return 'Yeni Sohbet';
    return clean.length <= 56 ? clean : '${clean.substring(0, 56).trim()}…';
  }

  static String _truncatePreview(String text, {int maxChars = 90}) {
    final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (clean.length <= maxChars) return clean;
    return '${clean.substring(0, maxChars).trim()}…';
  }

  static String _extractCenteredSnippet(
    String original,
    String normQuery,
    List<String> tokens, {
    int windowChars = 140,
  }) {
    final compact = original.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (compact.isEmpty) return '';
    if (compact.length <= windowChars) return compact;

    final mapped = _normalizeWithOffsets(compact);
    var matchPos = mapped.normalized.indexOf(normQuery);
    if (matchPos < 0) {
      for (final token in tokens) {
        final idx = mapped.normalized.indexOf(token);
        if (idx >= 0) {
          matchPos = idx;
          break;
        }
      }
    }

    if (matchPos < 0 || matchPos >= mapped.offsets.length) {
      return '${compact.substring(0, windowChars).trim()}…';
    }

    final origMatch = mapped.offsets[matchPos];
    var start = origMatch - (windowChars ~/ 3);
    if (start < 0) start = 0;
    var end = start + windowChars;
    if (end > compact.length) {
      end = compact.length;
      start = (end - windowChars).clamp(0, compact.length);
    }

    // Snap cleanly to whitespace boundaries where possible.
    if (start > 0) {
      final spaceAfter = compact.indexOf(' ', start);
      if (spaceAfter > start && spaceAfter < origMatch) {
        start = spaceAfter + 1;
      }
    }
    if (end < compact.length) {
      final spaceBefore = compact.lastIndexOf(' ', end);
      if (spaceBefore > origMatch) {
        end = spaceBefore;
      }
    }

    final prefix = start > 0 ? '…' : '';
    final suffix = end < compact.length ? '…' : '';
    return '$prefix${compact.substring(start, end).trim()}$suffix';
  }

  static String _normalizeTurkish(String input) {
    return _normalizeWithOffsets(input).normalized;
  }

  static ({String normalized, List<int> offsets}) _normalizeWithOffsets(
    String input,
  ) {
    final buffer = StringBuffer();
    final offsets = <int>[];
    var lastWasSpace = true;

    for (var i = 0; i < input.length; i++) {
      final ch = _foldTurkishChar(input[i]);
      if (ch == ' ') {
        if (!lastWasSpace) {
          buffer.write(' ');
          offsets.add(i);
          lastWasSpace = true;
        }
      } else {
        buffer.write(ch);
        offsets.add(i);
        lastWasSpace = false;
      }
    }

    var normalized = buffer.toString();
    if (normalized.endsWith(' ')) {
      normalized = normalized.substring(0, normalized.length - 1);
      offsets.removeLast();
    }
    return (normalized: normalized, offsets: offsets);
  }

  static String _foldTurkishChar(String ch) {
    switch (ch) {
      case 'İ':
      case 'I':
      case 'ı':
      case 'i':
      case 'î':
      case 'Î':
      case 'ì':
      case 'Ì':
      case 'í':
      case 'Í':
        return 'i';
      case 'ç':
      case 'Ç':
        return 'c';
      case 'ğ':
      case 'Ğ':
        return 'g';
      case 'ö':
      case 'Ö':
        return 'o';
      case 'ş':
      case 'Ş':
        return 's';
      case 'ü':
      case 'Ü':
      case 'û':
      case 'Û':
      case 'ù':
      case 'Ù':
      case 'ú':
      case 'Ú':
        return 'u';
      case 'â':
      case 'Â':
      case 'à':
      case 'À':
      case 'á':
      case 'Á':
        return 'a';
      default:
        final lower = ch.toLowerCase();
        final code = lower.codeUnitAt(0);
        final isAlphaNum = (code >= 97 && code <= 122) ||
            (code >= 48 && code <= 57) ||
            code > 127;
        // Strip combining dot above (U+0307) after lowercase İ.
        if (code == 0x0307) return ' ';
        return isAlphaNum ? lower : ' ';
    }
  }
}
