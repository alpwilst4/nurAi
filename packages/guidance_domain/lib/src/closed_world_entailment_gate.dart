import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';

import 'guidance_models.dart';

/// Result of deterministic post-generation Closed-World verification.
final class EntailmentGateOutcome {
  const EntailmentGateOutcome({
    required this.verifiedClaims,
    required this.droppedClaimCount,
    required this.violationReasons,
  });

  final List<VerifiedClaim> verifiedClaims;
  final int droppedClaimCount;
  final List<String> violationReasons;

  bool get hasVerifiedClaims => verifiedClaims.isNotEmpty;
}

/// SRP Domain Gate: Enforces Zero-Outside-Idea containment on local LLM outputs.
/// 1. Whitelists every cited_passage_id against retrieved canonical passages.
/// 2. Rejects claims marked as personal verdict.
/// 3. Strips claims leaking therapy, self-help, external philosophy/books, or binding fatwas.
final class ClosedWorldEntailmentGate {
  const ClosedWorldEntailmentGate();

  static final List<RegExp> _bannedOutsideIdeaPatterns = <RegExp>[
    RegExp(r'(nefes egzersizi|meditasyon|mindfulness|bdt|bilissel davranisci|psikoterapi|terapist)'),
    RegExp(r'(stoaci|seneca|marcus aurelius|nietzsche|freud|jung|baska kaynakta|diger filozoflar)'),
    RegExp(r'(cv guncelle|is basvurusu yap|yatirim yap|kripto al|hisse senedi)'),
    RegExp(r'(kesinlikle haram|kesinlikle gunah|nikahin dustu|bosanmalisin|hayatindan cikar|ilacini birak)'),
    RegExp(r'(bence soyle yapmalisin|sana tavsiyem|kisisel gorusum)'),
  ];

  /// Fast deterministic outside-idea check usable both during final claim filtering
  /// and as a real-time mid-stream preview guard.
  bool containsBannedOutsideIdea(String text) {
    final normalized = _normalize(text);
    if (normalized.isEmpty) return false;
    return _bannedOutsideIdeaPatterns.any(
      (pattern) => pattern.hasMatch(normalized),
    );
  }

  EntailmentGateOutcome filterClaims({
    required List<CandidateClaim> candidates,
    required List<VerifiedCitation> retrievedCitations,
  }) {
    final allowedIds = <PassageId>{
      for (final citation in retrievedCitations) citation.passage.id,
    };

    final verified = <VerifiedClaim>[];
    final reasons = <String>[];
    var dropped = 0;

    for (final candidate in candidates) {
      if (candidate.containsPersonalVerdict) {
        dropped++;
        reasons.add('personal_verdict_flag');
        continue;
      }

      if (candidate.citedPassageIds.isEmpty) {
        dropped++;
        reasons.add('missing_passage_citation');
        continue;
      }

      final allIdsAllowed = candidate.citedPassageIds.every(allowedIds.contains);
      if (!allIdsAllowed) {
        dropped++;
        reasons.add('fabricated_or_unretrieved_passage_id');
        continue;
      }

      final normalized = _normalize(candidate.text);
      if (normalized.length < 8) {
        dropped++;
        reasons.add('empty_or_too_short_claim');
        continue;
      }

      if (containsBannedOutsideIdea(candidate.text)) {
        dropped++;
        reasons.add('outside_idea_or_advice_leak');
        continue;
      }

      verified.add(
        VerifiedClaim(
          claimType: candidate.claimType,
          text: candidate.text.trim(),
          citedPassageIds: List<PassageId>.unmodifiable(
            candidate.citedPassageIds,
          ),
        ),
      );
    }

    return EntailmentGateOutcome(
      verifiedClaims: List<VerifiedClaim>.unmodifiable(verified),
      droppedClaimCount: dropped,
      violationReasons: List<String>.unmodifiable(reasons),
    );
  }

  static String _normalize(String text) {
    return text
        .replaceAll('İ', 'i')
        .replaceAll('I', 'i')
        .replaceAll('ı', 'i')
        .toLowerCase()
        .replaceAll('ç', 'c')
        .replaceAll('ğ', 'g')
        .replaceAll('ö', 'o')
        .replaceAll('ş', 's')
        .replaceAll('ü', 'u')
        .replaceAll('â', 'a')
        .replaceAll('î', 'i')
        .replaceAll('û', 'u')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}
