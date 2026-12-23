library;

import 'package:core_domain/core_domain.dart';

final class UserBookmark {
  const UserBookmark({
    required this.bookmarkId,
    required this.passageId,
    required this.editionId,
    required this.createdAtUtc,
    this.label,
  });

  final String bookmarkId;
  final PassageId passageId;
  final String editionId;
  final DateTime createdAtUtc;
  final String? label;
}

final class UserNote {
  const UserNote({
    required this.noteId,
    required this.passageId,
    required this.editionId,
    required this.body,
    required this.updatedAtUtc,
  });

  final String noteId;
  final PassageId passageId;
  final String editionId;
  final String body;
  final DateTime updatedAtUtc;
}

/// Opaque client-encrypted E2EE vault envelope (AES-256-GCM + PBKDF2).
/// Server stores only this blind envelope and can NEVER decrypt user notes or bookmarks.
final class EncryptedVaultEnvelope {
  const EncryptedVaultEnvelope({
    required this.vaultId,
    required this.revision,
    required this.saltBase64,
    required this.nonceBase64,
    required this.ciphertextBase64,
    required this.macBase64,
    this.schemaVersion = 1,
  });

  final String vaultId;
  final int revision;
  final String saltBase64;
  final String nonceBase64;
  final String ciphertextBase64;
  final String macBase64;
  final int schemaVersion;
}

final class SavedBook {
  const SavedBook({
    required this.bookBookmarkId,
    required this.workId,
    required this.langCode,
    required this.workTitle,
    required this.createdAtUtc,
    this.editionId,
  });

  final String bookBookmarkId;
  final String workId;
  final String langCode;
  final String workTitle;
  final DateTime createdAtUtc;
  final String? editionId;
}

final class SavedChatSession {
  const SavedChatSession({
    required this.sessionId,
    required this.title,
    required this.savedAtUtc,
    required this.turnCount,
    required this.lastMessagePreview,
    required this.sessionUpdatedAtUtc,
  });

  final String sessionId;
  final String title;
  final DateTime savedAtUtc;
  final int turnCount;
  final String lastMessagePreview;
  final DateTime sessionUpdatedAtUtc;
}

/// Independent snapshot of a saved AI Q&A turn.
/// Survives deletion of the source session from chat history.
final class SavedChatTurn {
  const SavedChatTurn({
    required this.savedTurnId,
    required this.questionText,
    required this.replyText,
    required this.citedPassageIds,
    required this.savedAtUtc,
    this.sessionId,
    this.turnIndex,
    this.sessionTitle,
    this.answerKind = 'verified_bridge',
  });

  final String savedTurnId;
  final String questionText;
  final String replyText;
  final List<PassageId> citedPassageIds;
  final DateTime savedAtUtc;
  final String? sessionId;
  final int? turnIndex;
  final String? sessionTitle;
  final String answerKind;
}

/// Strictly isolated local vault port: never merged into AI prompt context or corpus packs.
abstract interface class PersonalVaultPort {
  Future<Result<List<UserBookmark>, DomainFailure>> listBookmarks();
  Future<Result<void, DomainFailure>> saveBookmark(UserBookmark bookmark);
  Future<Result<void, DomainFailure>> deleteBookmark(String bookmarkId);
  Future<Result<List<UserNote>, DomainFailure>> listNotesForPassage(
    PassageId passageId,
  );
  Future<Result<void, DomainFailure>> saveNote(UserNote note);

  Future<Result<List<SavedBook>, DomainFailure>> listSavedBooks();
  Future<Result<void, DomainFailure>> saveBook(SavedBook book);
  Future<Result<void, DomainFailure>> deleteSavedBook(String bookBookmarkId);

  Future<Result<List<SavedChatSession>, DomainFailure>>
      listSavedChatSessions();
  Future<Result<void, DomainFailure>> saveChatSessionBookmark({
    required String sessionId,
    required DateTime savedAtUtc,
  });
  Future<Result<void, DomainFailure>> deleteChatSessionBookmark(
    String sessionId,
  );

  Future<Result<List<SavedChatTurn>, DomainFailure>> listSavedChatTurns();
  Future<Result<void, DomainFailure>> saveChatTurnBookmark(SavedChatTurn turn);
  Future<Result<void, DomainFailure>> deleteSavedChatTurn(String savedTurnId);
}

/// ISP Port: Client-side E2EE vault encryption using user-held recovery code (PDF Section 11.2).
abstract interface class VaultCryptoPort {
  String generateRecoveryCode();

  Future<Result<EncryptedVaultEnvelope, DomainFailure>> encryptSnapshot({
    required String vaultId,
    required int revision,
    required String recoveryCode,
    required String plaintextJson,
  });

  Future<Result<String, DomainFailure>> decryptSnapshot({
    required EncryptedVaultEnvelope envelope,
    required String recoveryCode,
  });
}

/// Summary metadata for a locally stored chat session in `user_vault.db`.
final class ChatSessionSummary {
  const ChatSessionSummary({
    required this.sessionId,
    required this.title,
    required this.createdAtUtc,
    required this.updatedAtUtc,
    required this.turnCount,
    required this.lastMessagePreview,
  });

  final String sessionId;
  final String title;
  final DateTime createdAtUtc;
  final DateTime updatedAtUtc;
  final int turnCount;
  final String lastMessagePreview;
}

/// Single persisted Q&A turn belonging to a local chat session.
/// Stores Stateless Re-Grounding metadata only (never sent back as AI prose prompt).
final class StoredChatTurn {
  const StoredChatTurn({
    required this.turnId,
    required this.sessionId,
    required this.turnIndex,
    required this.questionText,
    required this.replyText,
    required this.answerKind,
    required this.citedPassageIds,
    required this.anchorThemeCodes,
    required this.shownPassageIds,
    required this.shownCardIds,
    required this.createdAtUtc,
    this.anchorUserText,
    this.continuationPivotPassageId,
  });

  final String turnId;
  final String sessionId;
  final int turnIndex;
  final String questionText;
  final String replyText;
  final String answerKind;
  final List<PassageId> citedPassageIds;
  final List<String> anchorThemeCodes;
  final String? anchorUserText;
  final List<PassageId> shownPassageIds;
  final List<String> shownCardIds;
  final PassageId? continuationPivotPassageId;
  final DateTime createdAtUtc;
}

/// Full local chat session with ordered turns.
final class StoredChatSession {
  const StoredChatSession({
    required this.summary,
    required this.turns,
  });

  final ChatSessionSummary summary;
  final List<StoredChatTurn> turns;
}

/// Search match across all locally saved chat sessions and turns.
final class ChatSearchHit {
  const ChatSearchHit({
    required this.sessionId,
    required this.sessionTitle,
    required this.turnIndex,
    required this.matchedSnippet,
    required this.matchedInQuestion,
    required this.turnCreatedAtUtc,
  });

  final String sessionId;
  final String sessionTitle;
  final int turnIndex;
  final String matchedSnippet;
  final bool matchedInQuestion;
  final DateTime turnCreatedAtUtc;
}

/// Strictly local, zero-account chat history & full-text search port (`user_vault.db`).
abstract interface class ChatHistoryPort {
  Future<Result<void, DomainFailure>> upsertChatSession({
    required String sessionId,
    required String title,
    required DateTime createdAtUtc,
    required DateTime updatedAtUtc,
  });

  Future<Result<void, DomainFailure>> saveChatTurn(StoredChatTurn turn);

  Future<Result<List<ChatSessionSummary>, DomainFailure>> listChatSessions({
    int limit = 100,
  });

  Future<Result<StoredChatSession?, DomainFailure>> loadChatSession(
    String sessionId,
  );

  Future<Result<void, DomainFailure>> deleteChatSession(String sessionId);

  Future<Result<List<ChatSearchHit>, DomainFailure>> searchChats(
    String query, {
    int limit = 50,
  });
}
