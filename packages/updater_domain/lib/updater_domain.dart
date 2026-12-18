library;

import 'package:core_domain/core_domain.dart';

final class PackChunkDescriptor {
  const PackChunkDescriptor({
    required this.index,
    required this.relativeUrl,
    required this.sizeBytes,
    required this.sha256,
  });

  final int index;
  final String relativeUrl;
  final int sizeBytes;
  final Sha256Hex sha256;
}

final class SignedPackManifest {
  const SignedPackManifest({
    required this.manifestVersion,
    required this.packId,
    required this.langCode,
    required this.minAppVersion,
    required this.expiresAtUtc,
    required this.fullArtifactSha256,
    required this.chunks,
    required this.revokedCardIds,
    required this.signatureBase64,
  });

  final int manifestVersion;
  final String packId;
  final String langCode;
  final String minAppVersion;
  final DateTime expiresAtUtc;
  final Sha256Hex fullArtifactSha256;
  final List<PackChunkDescriptor> chunks;
  final List<String> revokedCardIds;
  final String signatureBase64;
}

abstract interface class SignatureVerifierPort {
  Future<Result<bool, DomainFailure>> verifyEd25519({
    required String canonicalPayloadJson,
    required String signatureBase64,
    required String embeddedPublicKeyPem,
  });
}

abstract interface class AtomicPackSwapPort {
  Future<Result<void, DomainFailure>> validateAndPromoteStagedPack({
    required String stagedSqlitePath,
    required Sha256Hex expectedSha256,
  });
}
