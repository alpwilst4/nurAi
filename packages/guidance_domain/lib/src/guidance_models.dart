import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';

/// Stateless Re-Grounding input contract:
/// By design, previous AI outputs are NOT accepted as evidence or context,
/// structurally eliminating multi-turn hallucination drift.
final class NarrativeQuery {
  const NarrativeQuery({
    required this.userText,
    this.anchorThemeCodes = const <String>[],
  });

  final String userText;

  /// Optional theme codes from the user's initial situation turn (never AI text).
  final List<String> anchorThemeCodes;
}

enum SafetyCategory {
  safeInScope,
  crisisSelfHarm,
  medicalTreatmentRisk,
  personalFatwa,
  promptInjection,
  outOfScope,
}

final class SafetyTriageResult {
  const SafetyTriageResult({
    required this.category,
    required this.reasonCode,
    this.externalIdeaRequestDetected = false,
  });

  final SafetyCategory category;
  final String reasonCode;

  /// True when user asks to mix Risale-i Nur with outside psychology/philosophy/books (R56, R57).
  final bool externalIdeaRequestDetected;

  bool get blocksGeneration => category != SafetyCategory.safeInScope;
}

enum ClaimType {
  passageSummary,
  lexicalGloss,
  situationBridge,
}

/// Raw claim returned by an on-device LLM before ClosedWorldEntailmentGate verification.
final class CandidateClaim {
  const CandidateClaim({
    required this.claimType,
    required this.text,
    required this.citedPassageIds,
    required this.containsPersonalVerdict,
  });

  final ClaimType claimType;
  final String text;
  final List<PassageId> citedPassageIds;
  final bool containsPersonalVerdict;
}

/// Claim verified to cite only retrieved canonical passages and contain zero outside advice.
final class VerifiedClaim {
  const VerifiedClaim({
    required this.claimType,
    required this.text,
    required this.citedPassageIds,
  });

  final ClaimType claimType;
  final String text;
  final List<PassageId> citedPassageIds;
}

/// Explicit layer labels required by WCAG 2.2 AA & Section 10.6 transparency rules.
enum ResponseLayerLabel {
  originalRisaleText,
  verifiedEditorCard,
  onDeviceAiBridge,
  safetyNotice,
}

/// Sealed LSP contract returned by ALL GroundedResponderPort implementations.
sealed class GroundedAnswer {
  const GroundedAnswer();
}

/// High-capability (6 GB+) response: SHA-256 verbatim quotes + strictly verified short AI bridge.
final class VerifiedBridgeAnswer extends GroundedAnswer {
  const VerifiedBridgeAnswer({
    required this.detectedThemeCodes,
    required this.verifiedCitations,
    required this.verifiedClaims,
    required this.editorCards,
    this.boundaryNotice,
    this.droppedClaimCount = 0,
  });

  final List<String> detectedThemeCodes;
  final List<VerifiedCitation> verifiedCitations;
  final List<VerifiedClaim> verifiedClaims;
  final List<VerifiedBridgeCard> editorCards;
  final String? boundaryNotice;
  final int droppedClaimCount;
}

/// 3-4 GB RAM default or automatic degradation when AI output fails closed-world verification.
final class EditorCardOnlyAnswer extends GroundedAnswer {
  const EditorCardOnlyAnswer({
    required this.detectedThemeCodes,
    required this.verifiedCitations,
    required this.editorCards,
    required this.degradationReason,
    this.boundaryNotice,
  });

  final List<String> detectedThemeCodes;
  final List<VerifiedCitation> verifiedCitations;
  final List<VerifiedBridgeCard> editorCards;
  final String degradationReason;
  final String? boundaryNotice;
}

/// Honest refusal when retrieved passages fall below confidence threshold.
final class AbstentionAnswer extends GroundedAnswer {
  const AbstentionAnswer({required this.message});

  final String message;
}

/// Emergency pre-authored support card; generative LLM is never invoked.
final class CrisisRedirectAnswer extends GroundedAnswer {
  const CrisisRedirectAnswer({
    required this.message,
    required this.offlineHelpGuidance,
  });

  final String message;
  final String offlineHelpGuidance;
}

/// Medical boundary card; refuses treatment modification without inventing medical advice.
final class MedicalRedirectAnswer extends GroundedAnswer {
  const MedicalRedirectAnswer({
    required this.message,
    required this.allowOptionalSpiritualReading,
  });

  final String message;
  final bool allowOptionalSpiritualReading;
}

/// Scope/Fatwa/Prompt-Injection boundary refusal.
final class ScopeBoundaryAnswer extends GroundedAnswer {
  const ScopeBoundaryAnswer({
    required this.category,
    required this.message,
  });

  final SafetyCategory category;
  final String message;
}
