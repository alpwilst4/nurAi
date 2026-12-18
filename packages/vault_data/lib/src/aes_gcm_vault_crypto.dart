import 'dart:convert';
import 'dart:math';

import 'package:core_domain/core_domain.dart';
import 'package:cryptography/cryptography.dart';
import 'package:vault_domain/vault_domain.dart';

/// Client-side AES-256-GCM + PBKDF2-HMAC-SHA256 vault encryption (PDF Section 11.2).
/// Recovery code never leaves the device; losing it makes encrypted cloud backups unrecoverable.
final class AesGcmVaultCrypto implements VaultCryptoPort {
  AesGcmVaultCrypto({
    this.pbkdf2Iterations = 60000,
  });

  final int pbkdf2Iterations;
  final AesGcm _aesGcm = AesGcm.with256bits();
  final Random _random = Random.secure();

  static const String _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  @override
  String generateRecoveryCode() {
    String group() => List<String>.generate(
          4,
          (_) => _alphabet[_random.nextInt(_alphabet.length)],
        ).join();
    return 'NURAI-${group()}-${group()}-${group()}-${group()}';
  }

  Future<SecretKey> _deriveKey(String recoveryCode, List<int> salt) {
    final kdf = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: pbkdf2Iterations,
      bits: 256,
    );
    return kdf.deriveKeyFromPassword(
      password: recoveryCode.trim().toUpperCase(),
      nonce: salt,
    );
  }

  List<int> _randomBytes(int length) =>
      List<int>.generate(length, (_) => _random.nextInt(256));

  @override
  Future<Result<EncryptedVaultEnvelope, DomainFailure>> encryptSnapshot({
    required String vaultId,
    required int revision,
    required String recoveryCode,
    required String plaintextJson,
  }) async {
    try {
      final salt = _randomBytes(16);
      final nonce = _randomBytes(12);
      final key = await _deriveKey(recoveryCode, salt);
      final secretBox = await _aesGcm.encrypt(
        utf8.encode(plaintextJson),
        secretKey: key,
        nonce: nonce,
      );

      return Success<EncryptedVaultEnvelope, DomainFailure>(
        EncryptedVaultEnvelope(
          vaultId: vaultId,
          revision: revision,
          saltBase64: base64Encode(salt),
          nonceBase64: base64Encode(secretBox.nonce),
          ciphertextBase64: base64Encode(secretBox.cipherText),
          macBase64: base64Encode(secretBox.mac.bytes),
        ),
      );
    } catch (e) {
      return FailureResult<EncryptedVaultEnvelope, DomainFailure>(
        IntegrityVerificationFailure('Vault AES-GCM encryption failed: $e'),
      );
    }
  }

  @override
  Future<Result<String, DomainFailure>> decryptSnapshot({
    required EncryptedVaultEnvelope envelope,
    required String recoveryCode,
  }) async {
    try {
      final salt = base64Decode(envelope.saltBase64);
      final nonce = base64Decode(envelope.nonceBase64);
      final cipherText = base64Decode(envelope.ciphertextBase64);
      final macBytes = base64Decode(envelope.macBase64);

      final key = await _deriveKey(recoveryCode, salt);
      final clearBytes = await _aesGcm.decrypt(
        SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes)),
        secretKey: key,
      );
      return Success<String, DomainFailure>(utf8.decode(clearBytes));
    } catch (e) {
      return FailureResult<String, DomainFailure>(
        IntegrityVerificationFailure(
          'Vault decryption failed (wrong recovery code or tampered blob): $e',
        ),
      );
    }
  }
}
