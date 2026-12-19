import 'dart:convert';
import 'dart:io';

import 'package:core_domain/core_domain.dart';
import 'package:http/http.dart' as http;
import 'package:updater_domain/updater_domain.dart';

import 'manifest_update_guard.dart';

final class ManifestFetchOutcome {
  const ManifestFetchOutcome({
    required this.notModified,
    this.manifest,
    this.etag,
  });

  final bool notModified;
  final SignedPackManifest? manifest;
  final String? etag;
}

final class RevocationSnapshot {
  const RevocationSnapshot({
    required this.revocationVersion,
    required this.revokedCardIds,
    required this.revokedPackIds,
    this.etag,
  });

  final int revocationVersion;
  final List<String> revokedCardIds;
  final List<String> revokedPackIds;
  final String? etag;
}

/// Real Cloudflare `catalog-manifest-worker` HTTP client with ETag 304 caching,
/// canonical Ed25519 payload reconstruction, and TUF anti-downgrade verification.
final class ManifestApiClient {
  ManifestApiClient({
    required this.manifestBaseUri,
    required ManifestUpdateGuard updateGuard,
    http.Client? client,
    this.requestTimeout = const Duration(seconds: 20),
  })  : _updateGuard = updateGuard,
        _client = client ?? http.Client();

  final Uri manifestBaseUri;
  final ManifestUpdateGuard _updateGuard;
  final http.Client _client;
  final Duration requestTimeout;

  Future<Result<ManifestFetchOutcome, DomainFailure>> fetchVerifiedManifest({
    required String channel,
    required String langCode,
    required String embeddedPublicKeyPem,
    required int currentInstalledVersion,
    String? cachedEtag,
    DateTime? nowUtc,
  }) {
    return _fetchSignedManifestAtPath(
      path: '/v1/manifest/$channel/$langCode',
      embeddedPublicKeyPem: embeddedPublicKeyPem,
      currentInstalledVersion: currentInstalledVersion,
      cachedEtag: cachedEtag,
      nowUtc: nowUtc,
    );
  }

  Future<Result<ManifestFetchOutcome, DomainFailure>>
      fetchVerifiedModelManifest({
    required String channel,
    required String langCode,
    required String embeddedPublicKeyPem,
    required int currentInstalledVersion,
    String? cachedEtag,
    DateTime? nowUtc,
  }) {
    return _fetchSignedManifestAtPath(
      path: '/v1/models/$channel/$langCode',
      embeddedPublicKeyPem: embeddedPublicKeyPem,
      currentInstalledVersion: currentInstalledVersion,
      cachedEtag: cachedEtag,
      nowUtc: nowUtc,
    );
  }

  Future<Result<ManifestFetchOutcome, DomainFailure>>
      _fetchSignedManifestAtPath({
    required String path,
    required String embeddedPublicKeyPem,
    required int currentInstalledVersion,
    String? cachedEtag,
    DateTime? nowUtc,
  }) async {
    try {
      final url = manifestBaseUri.resolve(path);
      final headers = <String, String>{
        HttpHeaders.acceptHeader: 'application/json',
      };
      if (cachedEtag != null && cachedEtag.isNotEmpty) {
        headers[HttpHeaders.ifNoneMatchHeader] = cachedEtag;
      }

      final response = await _client
          .get(url, headers: headers)
          .timeout(requestTimeout);

      if (response.statusCode == 304) {
        return Success<ManifestFetchOutcome, DomainFailure>(
          ManifestFetchOutcome(
            notModified: true,
            etag: response.headers['etag'] ?? cachedEtag,
          ),
        );
      }

      if (response.statusCode != 200) {
        return FailureResult<ManifestFetchOutcome, DomainFailure>(
          PackageSignatureFailure(
            'Manifest sunucusu beklenmeyen yanıt döndürdü: HTTP ${response.statusCode}',
          ),
        );
      }

      final rawJson = jsonDecode(response.body) as Map<String, Object?>;
      final parsed = parseSignedManifest(rawJson);
      final canonicalPayload = buildCanonicalManifestPayloadJson(rawJson);

      final verifiedRes = await _updateGuard.verifyUpdateCandidate(
        candidate: parsed,
        canonicalPayloadJson: canonicalPayload,
        embeddedPublicKeyPem: embeddedPublicKeyPem,
        currentInstalledVersion: currentInstalledVersion,
        nowUtc: nowUtc,
      );

      return verifiedRes.fold<Result<ManifestFetchOutcome, DomainFailure>>(
        onSuccess: (verified) => Success<ManifestFetchOutcome, DomainFailure>(
          ManifestFetchOutcome(
            notModified: false,
            manifest: verified,
            etag: response.headers['etag'],
          ),
        ),
        onFailure: FailureResult<ManifestFetchOutcome, DomainFailure>.new,
      );
    } catch (e) {
      return FailureResult<ManifestFetchOutcome, DomainFailure>(
        PackageSignatureFailure('Manifest ağ/doğrulama hatası: $e'),
      );
    }
  }

  Future<Result<RevocationSnapshot?, DomainFailure>> fetchRevocations({
    String? cachedEtag,
  }) async {
    try {
      final url = manifestBaseUri.resolve('/v1/revocations');
      final headers = <String, String>{
        HttpHeaders.acceptHeader: 'application/json',
      };
      if (cachedEtag != null && cachedEtag.isNotEmpty) {
        headers[HttpHeaders.ifNoneMatchHeader] = cachedEtag;
      }

      final response = await _client
          .get(url, headers: headers)
          .timeout(requestTimeout);

      if (response.statusCode == 304) {
        return const Success<RevocationSnapshot?, DomainFailure>(null);
      }
      if (response.statusCode != 200) {
        return FailureResult<RevocationSnapshot?, DomainFailure>(
          PackageSignatureFailure(
            'İptal listesi alınamadı: HTTP ${response.statusCode}',
          ),
        );
      }

      final raw = jsonDecode(response.body) as Map<String, Object?>;
      return Success<RevocationSnapshot?, DomainFailure>(
        RevocationSnapshot(
          revocationVersion: (raw['revocation_version'] as num?)?.toInt() ?? 0,
          revokedCardIds: ((raw['revoked_card_ids'] as List<Object?>?) ??
                  const <Object?>[])
              .map((e) => e.toString())
              .toList(growable: false),
          revokedPackIds: ((raw['revoked_pack_ids'] as List<Object?>?) ??
                  const <Object?>[])
              .map((e) => e.toString())
              .toList(growable: false),
          etag: response.headers['etag'],
        ),
      );
    } catch (e) {
      return FailureResult<RevocationSnapshot?, DomainFailure>(
        PackageSignatureFailure('İptal listesi ağ hatası: $e'),
      );
    }
  }

  static SignedPackManifest parseSignedManifest(Map<String, Object?> raw) {
    final chunksRaw =
        (raw['chunks'] as List<Object?>?) ?? const <Object?>[];
    final chunks = chunksRaw.map((item) {
      final map = item as Map<String, Object?>;
      return PackChunkDescriptor(
        index: (map['index'] as num).toInt(),
        relativeUrl: map['relative_url'] as String,
        sizeBytes: (map['size_bytes'] as num).toInt(),
        sha256: Sha256Hex(map['sha256'] as String),
      );
    }).toList(growable: false);

    return SignedPackManifest(
      manifestVersion: (raw['manifest_version'] as num).toInt(),
      packId: raw['pack_id'] as String,
      langCode: raw['lang_code'] as String,
      minAppVersion: raw['min_app_version'] as String,
      expiresAtUtc: DateTime.parse(raw['expires_at_utc'] as String).toUtc(),
      fullArtifactSha256: Sha256Hex(raw['full_artifact_sha256'] as String),
      chunks: chunks,
      revokedCardIds:
          ((raw['revoked_card_ids'] as List<Object?>?) ?? const <Object?>[])
              .map((e) => e.toString())
              .toList(growable: false),
      signatureBase64: raw['signature_base64'] as String,
    );
  }

  /// Deterministic canonical JSON string matching `corpus-packager/src/domain/ed25519_signer.ts`.
  static String buildCanonicalManifestPayloadJson(Map<String, Object?> raw) {
    final ordered = <String, Object?>{
      'manifest_version': raw['manifest_version'],
      'pack_id': raw['pack_id'],
      'channel': raw['channel'],
      'lang_code': raw['lang_code'],
      'min_app_version': raw['min_app_version'],
      'issued_at_utc': raw['issued_at_utc'],
      'expires_at_utc': raw['expires_at_utc'],
      'full_artifact_sha256': raw['full_artifact_sha256'],
      'chunks': raw['chunks'],
      'revoked_card_ids': raw['revoked_card_ids'],
      'revoked_pack_ids': raw['revoked_pack_ids'],
    };
    return jsonEncode(ordered);
  }

  void close() => _client.close();
}
