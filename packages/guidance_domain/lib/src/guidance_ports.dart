import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';

import 'guidance_models.dart';

/// Extracts closed-taxonomy situation theme codes from a user's personal story.
abstract interface class NarrativeThemeExtractorPort {
  Future<List<String>> extractThemeCodes({
    required String userText,
    required List<SituationTheme> availableThemes,
  });
}

/// Request object passed to any Liskov-substitutable GroundedResponderPort.
final class GroundedResponseRequest {
  const GroundedResponseRequest({
    required this.userText,
    required this.detectedThemeCodes,
    required this.verifiedCitations,
    required this.approvedEditorCards,
    this.boundaryNotice,
    this.responseIntent = FollowUpIntent.standard,
    this.responseArchetype = QueryResponseArchetype.emotionalCompanion,
    this.requestedPassageCount,
    this.isMixedSelection = false,
    this.clarificationTargetTerm,
    this.turnCount = 0,
    this.anchorUserText,
    this.onPartialReply,
    this.glossaryContext = const <LexiconEntry>[],
    this.parallelReferenceExcerpts = const <String, AlignedTranslation>{},
    this.speedProfile = ResponseSpeedProfile.medium,
    this.hasDirectCorpusMatch = true,
  });

  final String userText;
  final List<String> detectedThemeCodes;
  final List<VerifiedCitation> verifiedCitations;
  final List<VerifiedBridgeCard> approvedEditorCards;
  final String? boundaryNotice;
  final FollowUpIntent responseIntent;
  final QueryResponseArchetype responseArchetype;
  final int? requestedPassageCount;
  final bool isMixedSelection;
  final String? clarificationTargetTerm;
  final int turnCount;
  final String? anchorUserText;

  /// Optional live preview callback invoked as verified-safe reply text streams in.
  /// Never persisted or fed back as AI context (Stateless Re-Grounding preserved).
  final void Function(String partialReply)? onPartialReply;

  /// Verified Ottoman/Risale glossary entries matched in the query or top passages.
  final List<LexiconEntry> glossaryContext;

  /// High-confidence parallel AR/TR excerpts keyed by `passageId.value` for meaning
  /// verification only (citations must still come strictly from [verifiedCitations]).
  final Map<String, AlignedTranslation> parallelReferenceExcerpts;

  /// Speed/depth profile tuning prompt context size & token budget.
  final ResponseSpeedProfile speedProfile;

  /// False when initial retrieval found zero direct matches and fell back to
  /// relaxed scoring or diverse wisdom anchors, instructing the responder to
  /// politely disclose upfront that the exact answer is not directly in the Külliyat.
  final bool hasDirectCorpusMatch;
}

/// LSP Port: Both EditorCardOnlyResponder (3-4 GB) and LocalLlmGroundedResponder (6 GB+)
/// satisfy this identical contract without leaking hardware branches to callers.
abstract interface class GroundedResponderPort {
  Future<Result<GroundedAnswer, DomainFailure>> composeAnswer(
    GroundedResponseRequest request,
  );
}
