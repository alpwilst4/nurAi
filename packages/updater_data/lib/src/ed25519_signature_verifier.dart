import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:cryptography/cryptography.dart';
import 'package:updater_domain/updater_domain.dart';

/// Pure Dart Ed25519 signature verifier interoperable with Node.js node:crypto SPKI PEM public keys.
final class Ed25519SignatureVerifier implements SignatureVerifierPort {
  Ed25519SignatureVerifier({Ed25519? algorithm})
      : _algorithm = algorithm ?? Ed25519();

  final Ed25519 _algorithm;

  @override
  Future<Result<bool, DomainFailure>> verifyEd25519({
    required String canonicalPayloadJson,
    required String signatureBase64,
    required String embeddedPublicKeyPem,
  }) async {
    try {
      final rawPubKeyBytes = _extractRawEd25519KeyFromSpkiPem(
        embeddedPublicKeyPem,
      );
      final publicKey = SimplePublicKey(
        rawPubKeyBytes,
        type: KeyPairType.ed25519,
      );
      final signatureBytes = base64Decode(signatureBase64.trim());
      final isValid = await _algorithm.verify(
        utf8.encode(canonicalPayloadJson),
        signature: Signature(signatureBytes, publicKey: publicKey),
      );
      return Success<bool, DomainFailure>(isValid);
    } catch (e) {
      return FailureResult<bool, DomainFailure>(
        PackageSignatureFailure('Ed25519 verification error: $e'),
      );
    }
  }

  /// Extracts the trailing 32-byte raw Ed25519 public key from a standard 44-byte DER SPKI PEM.
  List<int> _extractRawEd25519KeyFromSpkiPem(String pem) {
    final cleaned = pem
        .replaceAll('-----BEGIN PUBLIC KEY-----', '')
        .replaceAll('-----END PUBLIC KEY-----', '')
        .replaceAll(RegExp(r'\s+'), '');
    final derBytes = base64Decode(cleaned);
    if (derBytes.length == 32) {
      return derBytes;
    }
    if (derBytes.length == 44) {
      return derBytes.sublist(12);
    }
    throw FormatException(
      'Unexpected Ed25519 SPKI DER length: ${derBytes.length}',
    );
  }
}
