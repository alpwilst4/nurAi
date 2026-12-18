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

/// Strictly isolated local vault port: never merged into AI prompt context or corpus packs.
abstract interface class PersonalVaultPort {
  Future<Result<List<UserBookmark>, DomainFailure>> listBookmarks();
  Future<Result<void, DomainFailure>> saveBookmark(UserBookmark bookmark);
  Future<Result<void, DomainFailure>> deleteBookmark(String bookmarkId);
  Future<Result<List<UserNote>, DomainFailure>> listNotesForPassage(
    PassageId passageId,
  );
  Future<Result<void, DomainFailure>> saveNote(UserNote note);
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
