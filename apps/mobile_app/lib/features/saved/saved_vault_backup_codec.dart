import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:vault_domain/vault_domain.dart';

/// Encodes and restores the plaintext JSON payload stored inside an AES-256-GCM
/// E2EE vault envelope. Outer envelope `schema_version` MUST remain `1` for
/// sync-worker compatibility; payload evolution lives in `payload_version`.
final class SavedVaultBackupCodec {
  const SavedVaultBackupCodec._();

  static const int currentPayloadVersion = 2;

  static Future<String> encodeBackupPayload({
    required List<UserBookmark> bookmarks,
    required List<SavedBook> savedBooks,
    required List<SavedChatTurn> savedChatTurns,
    required List<SavedChatSession> savedChatSessions,
    ChatHistoryPort? chatHistoryPort,
  }) async {
    final sessionsPayload = <Map<String, Object?>>[];
    for (final session in savedChatSessions) {
      StoredChatSession? full;
      if (chatHistoryPort != null) {
        final loadRes = await chatHistoryPort.loadChatSession(session.sessionId);
        if (loadRes
            case Success<StoredChatSession?, DomainFailure>(:final value)) {
          full = value;
        }
      }
      final turns = full?.turns ?? const <StoredChatTurn>[];
      sessionsPayload.add(<String, Object?>{
        'session_id': session.sessionId,
        'title': full?.summary.title ?? session.title,
        'saved_at_utc': session.savedAtUtc.toUtc().toIso8601String(),
        'created_at_utc': (full?.summary.createdAtUtc ?? session.savedAtUtc)
            .toUtc()
            .toIso8601String(),
        'updated_at_utc':
            (full?.summary.updatedAtUtc ?? session.sessionUpdatedAtUtc)
                .toUtc()
                .toIso8601String(),
        'turns': turns
            .map(
              (t) => <String, Object?>{
                'turn_id': t.turnId,
                'session_id': t.sessionId,
                'turn_index': t.turnIndex,
                'question_text': t.questionText,
                'reply_text': t.replyText,
                'answer_kind': t.answerKind,
                'cited_passage_ids':
                    t.citedPassageIds.map((id) => id.value).toList(growable: false),
                'anchor_theme_codes': t.anchorThemeCodes,
                'anchor_user_text': t.anchorUserText,
                'shown_passage_ids':
                    t.shownPassageIds.map((id) => id.value).toList(growable: false),
                'shown_card_ids': t.shownCardIds,
                'continuation_pivot_passage_id':
                    t.continuationPivotPassageId?.value,
                'created_at_utc': t.createdAtUtc.toUtc().toIso8601String(),
              },
            )
            .toList(growable: false),
      });
    }

    return jsonEncode(<String, Object?>{
      'payload_version': currentPayloadVersion,
      'bookmarks': bookmarks
          .map(
            (b) => <String, Object?>{
              'bookmark_id': b.bookmarkId,
              'passage_id': b.passageId.value,
              'edition_id': b.editionId,
              'label': b.label,
              'created_at_utc': b.createdAtUtc.toUtc().toIso8601String(),
            },
          )
          .toList(growable: false),
      'saved_books': savedBooks
          .map(
            (b) => <String, Object?>{
              'book_bookmark_id': b.bookBookmarkId,
              'work_id': b.workId,
              'lang_code': b.langCode,
              'work_title': b.workTitle,
              'edition_id': b.editionId,
              'created_at_utc': b.createdAtUtc.toUtc().toIso8601String(),
            },
          )
          .toList(growable: false),
      'saved_chat_turns': savedChatTurns
          .map(
            (t) => <String, Object?>{
              'saved_turn_id': t.savedTurnId,
              'session_id': t.sessionId,
              'turn_index': t.turnIndex,
              'session_title': t.sessionTitle,
              'question_text': t.questionText,
              'reply_text': t.replyText,
              'answer_kind': t.answerKind,
              'cited_passage_ids':
                  t.citedPassageIds.map((id) => id.value).toList(growable: false),
              'saved_at_utc': t.savedAtUtc.toUtc().toIso8601String(),
            },
          )
          .toList(growable: false),
      'saved_chat_sessions': sessionsPayload,
    });
  }

  /// Restores both legacy v1 (`bookmarks` only) and v2 payloads into local vault.
  static Future<void> restoreBackupPayload(
    String plaintextJson, {
    required PersonalVaultPort vaultPort,
    ChatHistoryPort? chatHistoryPort,
  }) async {
    final decoded = jsonDecode(plaintextJson) as Map<String, Object?>;
    final nowUtc = DateTime.now().toUtc();

    // 1. Passages (v1 & v2)
    final bmList = (decoded['bookmarks'] as List<Object?>?) ?? const <Object?>[];
    for (final item in bmList) {
      final map = item as Map<String, Object?>;
      await vaultPort.saveBookmark(
        UserBookmark(
          bookmarkId: map['bookmark_id'] as String,
          passageId: PassageId(map['passage_id'] as String),
          editionId: map['edition_id'] as String,
          createdAtUtc: _parseDateOrFallback(map['created_at_utc'], nowUtc),
          label: map['label'] as String?,
        ),
      );
    }

    // 2. Whole books (v2)
    final bookList =
        (decoded['saved_books'] as List<Object?>?) ?? const <Object?>[];
    for (final item in bookList) {
      final map = item as Map<String, Object?>;
      await vaultPort.saveBook(
        SavedBook(
          bookBookmarkId: map['book_bookmark_id'] as String,
          workId: map['work_id'] as String,
          langCode: (map['lang_code'] as String?) ?? 'tr',
          workTitle: map['work_title'] as String,
          editionId: map['edition_id'] as String?,
          createdAtUtc: _parseDateOrFallback(map['created_at_utc'], nowUtc),
        ),
      );
    }

    // 3. Saved individual AI turns (v2)
    final turnList =
        (decoded['saved_chat_turns'] as List<Object?>?) ?? const <Object?>[];
    for (final item in turnList) {
      final map = item as Map<String, Object?>;
      final citedRaw =
          (map['cited_passage_ids'] as List<Object?>?) ?? const <Object?>[];
      await vaultPort.saveChatTurnBookmark(
        SavedChatTurn(
          savedTurnId: map['saved_turn_id'] as String,
          sessionId: map['session_id'] as String?,
          turnIndex: (map['turn_index'] as num?)?.toInt(),
          sessionTitle: map['session_title'] as String?,
          questionText: (map['question_text'] as String?) ?? '',
          replyText: (map['reply_text'] as String?) ?? '',
          answerKind: (map['answer_kind'] as String?) ?? 'verified_bridge',
          citedPassageIds: citedRaw
              .whereType<String>()
              .map(PassageId.new)
              .toList(growable: false),
          savedAtUtc: _parseDateOrFallback(map['saved_at_utc'], nowUtc),
        ),
      );
    }

    // 4. Saved whole AI chat sessions with turns (v2)
    if (chatHistoryPort != null) {
      final sessList =
          (decoded['saved_chat_sessions'] as List<Object?>?) ?? const <Object?>[];
      for (final item in sessList) {
        final map = item as Map<String, Object?>;
        final sessionId = map['session_id'] as String;
        final title = (map['title'] as String?) ?? 'Yeni Sohbet';
        final createdAt = _parseDateOrFallback(map['created_at_utc'], nowUtc);
        final updatedAt = _parseDateOrFallback(map['updated_at_utc'], createdAt);
        final savedAt = _parseDateOrFallback(map['saved_at_utc'], nowUtc);

        await chatHistoryPort.upsertChatSession(
          sessionId: sessionId,
          title: title,
          createdAtUtc: createdAt,
          updatedAtUtc: updatedAt,
        );

        final rawTurns =
            (map['turns'] as List<Object?>?) ?? const <Object?>[];
        for (final rawTurn in rawTurns) {
          final t = rawTurn as Map<String, Object?>;
          final citedRaw =
              (t['cited_passage_ids'] as List<Object?>?) ?? const <Object?>[];
          final themesRaw =
              (t['anchor_theme_codes'] as List<Object?>?) ?? const <Object?>[];
          final shownPassagesRaw =
              (t['shown_passage_ids'] as List<Object?>?) ?? const <Object?>[];
          final shownCardsRaw =
              (t['shown_card_ids'] as List<Object?>?) ?? const <Object?>[];
          final pivotRaw = t['continuation_pivot_passage_id'] as String?;

          await chatHistoryPort.saveChatTurn(
            StoredChatTurn(
              turnId: t['turn_id'] as String,
              sessionId: sessionId,
              turnIndex: (t['turn_index'] as num).toInt(),
              questionText: (t['question_text'] as String?) ?? '',
              replyText: (t['reply_text'] as String?) ?? '',
              answerKind: (t['answer_kind'] as String?) ?? 'verified_bridge',
              citedPassageIds: citedRaw
                  .whereType<String>()
                  .map(PassageId.new)
                  .toList(growable: false),
              anchorThemeCodes:
                  themesRaw.whereType<String>().toList(growable: false),
              anchorUserText: t['anchor_user_text'] as String?,
              shownPassageIds: shownPassagesRaw
                  .whereType<String>()
                  .map(PassageId.new)
                  .toList(growable: false),
              shownCardIds:
                  shownCardsRaw.whereType<String>().toList(growable: false),
              continuationPivotPassageId:
                  pivotRaw == null || pivotRaw.isEmpty
                      ? null
                      : PassageId(pivotRaw),
              createdAtUtc: _parseDateOrFallback(t['created_at_utc'], createdAt),
            ),
          );
        }

        await vaultPort.saveChatSessionBookmark(
          sessionId: sessionId,
          savedAtUtc: savedAt,
        );
      }
    }
  }

  static DateTime _parseDateOrFallback(Object? raw, DateTime fallback) {
    if (raw is String && raw.isNotEmpty) {
      return DateTime.tryParse(raw)?.toUtc() ?? fallback;
    }
    return fallback;
  }
}
