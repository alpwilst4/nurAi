import 'dart:convert';
import 'dart:io';

import 'package:core_domain/core_domain.dart';
import 'package:http/http.dart' as http;
import 'package:vault_domain/vault_domain.dart';

final class FeedbackSubmissionResult {
  const FeedbackSubmissionResult({
    required this.sentToServer,
    required this.message,
  });

  final bool sentToServer;
  final String message;
}

abstract interface class ZeroPiiFeedbackClientPort {
  Future<Result<FeedbackSubmissionResult, DomainFailure>> submitFeedback({
    required String editionId,
    required String passageId,
    required String issueCategory,
    required String shortTechnicalNote,
    required String appVersion,
  });
}

/// Real Cloudflare `feedback-intake-worker` HTTP client with offline local queue fallback.
final class HttpZeroPiiFeedbackClient implements ZeroPiiFeedbackClientPort {
  HttpZeroPiiFeedbackClient({
    this.feedbackBaseUri,
    this.localQueueFile,
    http.Client? client,
  }) : _client = client ?? http.Client();

  final Uri? feedbackBaseUri;
  final File? localQueueFile;
  final http.Client _client;

  @override
  Future<Result<FeedbackSubmissionResult, DomainFailure>> submitFeedback({
    required String editionId,
    required String passageId,
    required String issueCategory,
    required String shortTechnicalNote,
    required String appVersion,
  }) async {
    final payload = <String, String>{
      'edition_id': editionId,
      'passage_id': passageId,
      'issue_category': issueCategory,
      'short_technical_note': shortTechnicalNote.trim(),
      'app_version': appVersion,
    };

    final uri = feedbackBaseUri?.resolve('/v1/feedback');
    if (uri != null) {
      try {
        final response = await _client
            .post(
              uri,
              headers: const <String, String>{
                'Content-Type': 'application/json; charset=UTF-8',
                'Accept': 'application/json',
              },
              body: jsonEncode(payload),
            )
            .timeout(const Duration(seconds: 15));

        if (response.statusCode == 200 ||
            response.statusCode == 201 ||
            response.statusCode == 202) {
          return Success<FeedbackSubmissionResult, DomainFailure>(
            FeedbackSubmissionResult(
              sentToServer: true,
              message:
                  'Kişisel verisiz hata bildirimi sunucuya iletildi ($passageId).',
            ),
          );
        }
        return FailureResult<FeedbackSubmissionResult, DomainFailure>(
          IntegrityVerificationFailure(
            'Bildirim reddedildi (HTTP ${response.statusCode}).',
          ),
        );
      } catch (_) {
        // Fall through to offline local queue so the user's report isn't lost.
      }
    }

    if (localQueueFile != null) {
      await localQueueFile!.parent.create(recursive: true);
      await localQueueFile!.writeAsString(
        '${jsonEncode(payload)}\n',
        mode: FileMode.append,
      );
    }

    return Success<FeedbackSubmissionResult, DomainFailure>(
      FeedbackSubmissionResult(
        sentToServer: false,
        message:
            'Kişisel verisiz hata kaydı yerel kuyruğa alındı ($passageId).',
      ),
    );
  }
}

final class VaultSyncUploadResult {
  const VaultSyncUploadResult({
    required this.uploadedToCloud,
    required this.etag,
    required this.message,
  });

  final bool uploadedToCloud;
  final String? etag;
  final String message;
}

abstract interface class E2eeSyncClientPort {
  bool get isConfigured;

  Future<Result<VaultSyncUploadResult, DomainFailure>> uploadEncryptedEnvelope({
    required EncryptedVaultEnvelope envelope,
    String? ifMatchEtag,
  });

  Future<Result<EncryptedVaultEnvelope, DomainFailure>>
      downloadEncryptedEnvelope({
    required String vaultId,
  });
}

/// Real Cloudflare `e2ee-sync-worker` HTTP client enforcing zero-plaintext blind uploads
/// and optimistic concurrency (`If-Match` / `409 Conflict`).
final class HttpE2eeSyncClient implements E2eeSyncClientPort {
  HttpE2eeSyncClient({
    this.syncBaseUri,
    http.Client? client,
  }) : _client = client ?? http.Client();

  final Uri? syncBaseUri;
  final http.Client _client;

  @override
  bool get isConfigured => syncBaseUri != null;

  @override
  Future<Result<VaultSyncUploadResult, DomainFailure>> uploadEncryptedEnvelope({
    required EncryptedVaultEnvelope envelope,
    String? ifMatchEtag,
  }) async {
    final base = syncBaseUri;
    if (base == null) {
      return const Success<VaultSyncUploadResult, DomainFailure>(
        VaultSyncUploadResult(
          uploadedToCloud: false,
          etag: null,
          message:
              'Şifreli yedek yerel olarak oluşturuldu (eşleme sunucusu yapılandırılmadı).',
        ),
      );
    }

    try {
      final url = base.resolve('/v1/vault/${Uri.encodeComponent(envelope.vaultId)}');
      final headers = <String, String>{
        'Content-Type': 'application/json; charset=UTF-8',
        'Accept': 'application/json',
      };
      if (ifMatchEtag != null && ifMatchEtag.isNotEmpty) {
        headers[HttpHeaders.ifMatchHeader] = ifMatchEtag;
      }

      final body = jsonEncode(<String, Object?>{
        'vault_id': envelope.vaultId,
        'expected_revision': envelope.revision - 1,
        'schema_version': envelope.schemaVersion,
        'salt_base64': envelope.saltBase64,
        'nonce_base64': envelope.nonceBase64,
        'ciphertext_base64': envelope.ciphertextBase64,
        'mac_base64': envelope.macBase64,
      });

      final response = await _client
          .put(url, headers: headers, body: body)
          .timeout(const Duration(seconds: 20));

      if (response.statusCode == 200 || response.statusCode == 201) {
        return Success<VaultSyncUploadResult, DomainFailure>(
          VaultSyncUploadResult(
            uploadedToCloud: true,
            etag: response.headers['etag'],
            message: 'Şifreli kasa buluta kör olarak yedeklendi.',
          ),
        );
      }
      if (response.statusCode == 409) {
        return const FailureResult<VaultSyncUploadResult, DomainFailure>(
          IntegrityVerificationFailure(
            'Eşleme çakışması (HTTP 409): Önce son şifreli yedeği indirip birleştirin.',
          ),
        );
      }
      return FailureResult<VaultSyncUploadResult, DomainFailure>(
        IntegrityVerificationFailure(
          'Şifreli yedek yüklenemedi (HTTP ${response.statusCode}).',
        ),
      );
    } catch (e) {
      return FailureResult<VaultSyncUploadResult, DomainFailure>(
        IntegrityVerificationFailure('Şifreli yedek ağ hatası: $e'),
      );
    }
  }

  @override
  Future<Result<EncryptedVaultEnvelope, DomainFailure>>
      downloadEncryptedEnvelope({
    required String vaultId,
  }) async {
    final base = syncBaseUri;
    if (base == null) {
      return const FailureResult<EncryptedVaultEnvelope, DomainFailure>(
        CorpusNotFoundFailure('Eşleme sunucusu adresi yapılandırılmamış.'),
      );
    }

    try {
      final url = base.resolve('/v1/vault/${Uri.encodeComponent(vaultId)}');
      final response = await _client
          .get(url, headers: const <String, String>{'Accept': 'application/json'})
          .timeout(const Duration(seconds: 20));

      if (response.statusCode != 200) {
        return FailureResult<EncryptedVaultEnvelope, DomainFailure>(
          CorpusNotFoundFailure(
            'Şifreli yedek bulunamadı (HTTP ${response.statusCode}).',
          ),
        );
      }

      final raw = jsonDecode(response.body) as Map<String, Object?>;
      return Success<EncryptedVaultEnvelope, DomainFailure>(
        EncryptedVaultEnvelope(
          vaultId: (raw['vault_id'] as String?) ?? vaultId,
          revision: (raw['revision'] as num?)?.toInt() ?? 1,
          schemaVersion: (raw['schema_version'] as num?)?.toInt() ?? 1,
          saltBase64: raw['salt_base64'] as String,
          nonceBase64: raw['nonce_base64'] as String,
          ciphertextBase64: raw['ciphertext_base64'] as String,
          macBase64: raw['mac_base64'] as String,
        ),
      );
    } catch (e) {
      return FailureResult<EncryptedVaultEnvelope, DomainFailure>(
        IntegrityVerificationFailure('Şifreli yedek indirme hatası: $e'),
      );
    }
  }
}
