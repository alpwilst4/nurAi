import 'package:core_domain/core_domain.dart';
import 'package:updater_domain/updater_domain.dart';

/// Enforces TUF-style manifest freshness, anti-downgrade, and Ed25519 authenticity.
final class ManifestUpdateGuard {
  const ManifestUpdateGuard({required SignatureVerifierPort signatureVerifier})
      : _signatureVerifier = signatureVerifier;

  final SignatureVerifierPort _signatureVerifier;

  Future<Result<SignedPackManifest, DomainFailure>> verifyUpdateCandidate({
    required SignedPackManifest candidate,
    required String canonicalPayloadJson,
    required String embeddedPublicKeyPem,
    required int currentInstalledVersion,
    DateTime? nowUtc,
  }) async {
    final now = (nowUtc ?? DateTime.now()).toUtc();
    if (!candidate.expiresAtUtc.toUtc().isAfter(now)) {
      return const FailureResult<SignedPackManifest, DomainFailure>(
        PackageSignatureFailure('Manifest expired; refusing update'),
      );
    }

    if (candidate.manifestVersion <= currentInstalledVersion) {
      return FailureResult<SignedPackManifest, DomainFailure>(
        PackageSignatureFailure(
          'Anti-downgrade rejection: candidate ${candidate.manifestVersion} '
          '<= installed $currentInstalledVersion',
        ),
      );
    }

    final sigRes = await _signatureVerifier.verifyEd25519(
      canonicalPayloadJson: canonicalPayloadJson,
      signatureBase64: candidate.signatureBase64,
      embeddedPublicKeyPem: embeddedPublicKeyPem,
    );

    return sigRes.fold(
      onSuccess: (valid) {
        if (!valid) {
          return const FailureResult<SignedPackManifest, DomainFailure>(
            PackageSignatureFailure('Invalid Ed25519 manifest signature'),
          );
        }
        return Success<SignedPackManifest, DomainFailure>(candidate);
      },
      onFailure: FailureResult<SignedPackManifest, DomainFailure>.new,
    );
  }
}
