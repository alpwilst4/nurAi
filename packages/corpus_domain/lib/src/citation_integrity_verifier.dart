import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:crypto/crypto.dart';

import 'entities.dart';

/// SRP Domain Service: Verifies byte-for-byte UTF-8 SHA-256 integrity of any displayed quote.
/// If a single character differs (e.g., removing 'degil' as in benchmark R09), publication fails.
final class CitationIntegrityVerifier {
  const CitationIntegrityVerifier();

  Sha256Hex computeUtf8Sha256(String text) {
    final digest = sha256.convert(utf8.encode(text));
    return Sha256Hex(digest.toString());
  }

  Result<Passage, IntegrityVerificationFailure> verifyPassage(Passage passage) {
    final actual = computeUtf8Sha256(passage.originalText);
    if (actual != passage.sha256Utf8) {
      return FailureResult<Passage, IntegrityVerificationFailure>(
        IntegrityVerificationFailure(
          'SHA-256 mismatch for passage ${passage.id}: '
          'expected ${passage.sha256Utf8}, computed $actual',
        ),
      );
    }
    return Success<Passage, IntegrityVerificationFailure>(passage);
  }

  /// Checks whether a user-supplied quote matches the canonical passage verbatim.
  bool matchesVerbatim({
    required Passage canonicalPassage,
    required String candidateQuote,
  }) {
    final canonicalCheck = verifyPassage(canonicalPassage);
    if (canonicalCheck.isFailure) return false;
    return computeUtf8Sha256(candidateQuote) == canonicalPassage.sha256Utf8;
  }
}
