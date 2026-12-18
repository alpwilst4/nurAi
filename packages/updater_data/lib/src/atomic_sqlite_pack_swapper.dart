import 'dart:io';

import 'package:core_domain/core_domain.dart';
import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:updater_domain/updater_domain.dart';

/// Atomic blue-green SQLite pack promoter.
/// Verifies full SHA-256 + SQLite PRAGMA integrity_check + PRAGMA foreign_key_check
/// BEFORE atomically replacing activeCorpusPath. Existing active pack is never deleted on failure.
final class AtomicSqlitePackSwapper implements AtomicPackSwapPort {
  const AtomicSqlitePackSwapper({required this.activeCorpusPath});

  final String activeCorpusPath;

  @override
  Future<Result<void, DomainFailure>> validateAndPromoteStagedPack({
    required String stagedSqlitePath,
    required Sha256Hex expectedSha256,
  }) async {
    final stagedFile = File(stagedSqlitePath);
    if (!stagedFile.existsSync()) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Staged corpus pack missing: $stagedSqlitePath'),
      );
    }

    // 1. Full file SHA-256 verification
    final bytes = await stagedFile.readAsBytes();
    final actualSha = Sha256Hex(sha256.convert(bytes).toString());
    if (actualSha != expectedSha256) {
      return FailureResult<void, DomainFailure>(
        IntegrityVerificationFailure(
          'Staged corpus SHA-256 mismatch: expected $expectedSha256, got $actualSha',
        ),
      );
    }

    // 2. SQLite structural & foreign key verification in read-only mode
    Database? db;
    try {
      db = sqlite3.open(stagedSqlitePath, mode: OpenMode.readOnly);
      final integrity = db.select('PRAGMA integrity_check;');
      if (integrity.isEmpty || integrity.first.values.first != 'ok') {
        return const FailureResult<void, DomainFailure>(
          IntegrityVerificationFailure('SQLite PRAGMA integrity_check failed'),
        );
      }
      final fkCheck = db.select('PRAGMA foreign_key_check;');
      if (fkCheck.isNotEmpty) {
        return const FailureResult<void, DomainFailure>(
          IntegrityVerificationFailure('SQLite PRAGMA foreign_key_check failed'),
        );
      }
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        IntegrityVerificationFailure('Staged SQLite validation failed: $e'),
      );
    } finally {
      db?.dispose();
    }

    // 3. Atomic swap preserving active copy as rollback backup until promotion completes
    final activeFile = File(activeCorpusPath);
    final backupFile = File('$activeCorpusPath.bak');
    await activeFile.parent.create(recursive: true);

    if (activeFile.existsSync()) {
      await activeFile.copy(backupFile.path);
    }
    await stagedFile.rename(activeCorpusPath);
    return const Success<void, DomainFailure>(null);
  }
}
