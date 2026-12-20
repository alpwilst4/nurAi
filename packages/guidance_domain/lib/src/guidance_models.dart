import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';

/// User-selected speed/depth profile mapped from chat model tiers.
/// Retrieval ALWAYS searches the full 13,197-passage corpus regardless of profile;
/// this only tunes downstream prompt context size and output token budget.
enum ResponseSpeedProfile {
  instant,
  medium,
  high,
}

/// High-level rhetorical & structural archetype of a grounded response.
/// Prevents forcing a repetitive emotional-counseling template onto anthology,
/// chapter-study, clarification, or direct conceptual queries.
enum QueryResponseArchetype {
  /// Personal struggle, grief, anxiety, fatigue, or life situation requiring warm empathy.
  emotionalCompanion,

  /// Direct conceptual/theological inquiry without personal distress ("Tevekkül nedir?").
  conceptInquiry,

  /// Count-based curated or mixed passage selection ("bu kitapta en güzel 3 tane", "karışık 3 tane ver").
  curatedSelection,

  /// Study of a specific work or numbered treatise/chapter ("2. Mektup'tan anlat", "16. Mektup 1. Nokta").
  chapterOrWorkStudy,

  /// Explanation/simplification of an unclear passage, quote, metaphor, or Ottoman term ("anlamadım", "buradaki ... ne demek?").
  passageClarification,

  /// Pure greeting, how-are-you, gratitude, farewell, or identity turn answered instantly
  /// with zero corpus/vector/LLM latency and zero citations.
  socialGreeting,

  /// Broader everyday life, wisdom, or reflection question answered directly in living
  /// Said Nursî hitabet anchored to Risale-i Nur passages instead of abstaining.
  everydayConversation,
}

/// Intent of the current user turn within a Stateless Re-Grounding conversation.
enum FollowUpIntent {
  /// Standard fresh question or specific topical follow-up.
  standard,

  /// User asked for deeper explanation / continuation ("daha detaylı açıklar mısın", "biraz daha aç").
  elaborate,

  /// User asked for different/additional unseen passages ("başka pasaj var mı", "farklı eserden").
  moreSources,

  /// User asked to simplify the current passage in plain everyday Turkish ("anlamadım", "daha sade anlat").
  simplify,
}

/// Stateless Re-Grounding input contract:
/// By design, previous AI outputs are NOT accepted as evidence or context,
/// structurally eliminating multi-turn hallucination drift.
final class NarrativeQuery {
  const NarrativeQuery({
    required this.userText,
    this.anchorThemeCodes = const <String>[],
    this.anchorUserText,
    this.alreadyShownPassageIds = const <PassageId>[],
    this.lastTurnPassageIds = const <PassageId>[],
    this.alreadyShownCardIds = const <String>[],
    this.continuationPivotPassageId,
    this.explicitIntent,
    this.speedProfile = ResponseSpeedProfile.medium,
    this.turnCount = 0,
  });

  final String userText;

  /// Optional theme codes from the user's initial situation turn (never AI text).
  final List<String> anchorThemeCodes;

  /// Optional raw original user prompt for topic continuity (never AI text).
  final String? anchorUserText;

  /// Canonical DB passage IDs already displayed earlier in this chat (never AI text).
  final List<PassageId> alreadyShownPassageIds;

  /// Canonical DB passage IDs displayed in the immediately preceding turn
  /// (enables "2. pasajı anlamadım" or "bu kitapta en güzel 3 tane" scoping).
  final List<PassageId> lastTurnPassageIds;

  /// Editorial bridge card IDs already displayed earlier in this chat so they are not repeated.
  final List<String> alreadyShownCardIds;

  /// Canonical passage ID from which sequential chapter continuation advances on "elaborate".
  final PassageId? continuationPivotPassageId;

  /// Optional explicit intent selected by a 1-tap quick follow-up chip.
  final FollowUpIntent? explicitIntent;

  /// Speed/depth profile tuning prompt context size & token budget (full corpus always searched).
  final ResponseSpeedProfile speedProfile;

  /// Zero-based index of the current turn in the active conversation (rotates opening styles).
  final int turnCount;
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

/// High-capability (6 GB+) response: SHA-256 verbatim quotes + warm verified companion reply / claims.
final class VerifiedBridgeAnswer extends GroundedAnswer {
  const VerifiedBridgeAnswer({
    required this.detectedThemeCodes,
    required this.verifiedCitations,
    required this.verifiedClaims,
    required this.editorCards,
    this.companionReply,
    this.boundaryNotice,
    this.droppedClaimCount = 0,
    this.responseIntent = FollowUpIntent.standard,
    this.responseArchetype = QueryResponseArchetype.emotionalCompanion,
  });

  final List<String> detectedThemeCodes;
  final List<VerifiedCitation> verifiedCitations;
  final List<VerifiedClaim> verifiedClaims;
  final List<VerifiedBridgeCard> editorCards;

  /// Optional warm, empathetic multi-paragraph Turkish companion reply strictly verified
  /// against retrieved citations and [ClosedWorldEntailmentGate].
  final String? companionReply;
  final String? boundaryNotice;
  final int droppedClaimCount;
  final FollowUpIntent responseIntent;
  final QueryResponseArchetype responseArchetype;
}

/// 3-4 GB RAM default or automatic degradation when AI output fails closed-world verification.
final class EditorCardOnlyAnswer extends GroundedAnswer {
  const EditorCardOnlyAnswer({
    required this.detectedThemeCodes,
    required this.verifiedCitations,
    required this.editorCards,
    required this.degradationReason,
    this.boundaryNotice,
    this.responseIntent = FollowUpIntent.standard,
    this.responseArchetype = QueryResponseArchetype.emotionalCompanion,
  });

  final List<String> detectedThemeCodes;
  final List<VerifiedCitation> verifiedCitations;
  final List<VerifiedBridgeCard> editorCards;
  final String degradationReason;
  final String? boundaryNotice;
  final FollowUpIntent responseIntent;
  final QueryResponseArchetype responseArchetype;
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
