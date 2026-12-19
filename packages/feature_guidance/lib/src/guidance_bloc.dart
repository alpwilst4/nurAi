import 'package:bloc/bloc.dart';
import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';

import 'guidance_event.dart';
import 'guidance_state.dart';

/// Deterministic Bloc state machine for Narrative-to-Risale guidance with Stateless Re-Grounding.
/// Never stores or forwards previous AI text; tracks only safe topic anchors & shown DB passage IDs.
final class GuidanceBloc extends Bloc<GuidanceEvent, GuidanceState> {
  GuidanceBloc({required AnswerNarrativeUseCase answerNarrative})
      : _answerNarrative = answerNarrative,
        super(const GuidanceIdle()) {
    on<NarrativeSubmitted>(_onNarrativeSubmitted);
    on<FollowUpSubmitted>(_onFollowUpSubmitted);
    on<GuidanceSessionCleared>(_onCleared);
  }

  final AnswerNarrativeUseCase _answerNarrative;

  Future<void> _onNarrativeSubmitted(
    NarrativeSubmitted event,
    Emitter<GuidanceState> emit,
  ) async {
    emit(
      GuidanceProcessing(
        anchorThemeCodes: const <String>[],
        turnCount: 1,
        anchorUserText: event.userText,
        reasoningEffort: event.reasoningEffort,
      ),
    );
    await _runPipeline(
      query: NarrativeQuery(
        userText: event.userText,
        reasoningEffort: event.reasoningEffort,
      ),
      deviceStatus: event.deviceStatus,
      turnCount: 1,
      priorState: const GuidanceIdle(),
      emit: emit,
    );
  }

  Future<void> _onFollowUpSubmitted(
    FollowUpSubmitted event,
    Emitter<GuidanceState> emit,
  ) async {
    final prior = state;
    final nextTurn = prior.turnCount + 1;
    emit(
      GuidanceProcessing(
        anchorThemeCodes: prior.anchorThemeCodes,
        turnCount: nextTurn,
        anchorUserText: prior.anchorUserText,
        shownPassageIds: prior.shownPassageIds,
        shownCardIds: prior.shownCardIds,
        continuationPivotPassageId: prior.continuationPivotPassageId,
        reasoningEffort: event.reasoningEffort,
      ),
    );

    // Stateless Re-Grounding: passes ONLY safe theme codes, raw original user prompt,
    // and canonical DB IDs already shown — NEVER previous AI text.
    await _runPipeline(
      query: NarrativeQuery(
        userText: event.followUpText,
        anchorThemeCodes: prior.anchorThemeCodes,
        anchorUserText: prior.anchorUserText,
        alreadyShownPassageIds: prior.shownPassageIds,
        alreadyShownCardIds: prior.shownCardIds,
        continuationPivotPassageId: prior.continuationPivotPassageId,
        explicitIntent: event.explicitIntent,
        reasoningEffort: event.reasoningEffort,
      ),
      deviceStatus: event.deviceStatus,
      turnCount: nextTurn,
      priorState: prior,
      emit: emit,
    );
  }

  Future<void> _runPipeline({
    required NarrativeQuery query,
    required DeviceRuntimeStatus deviceStatus,
    required int turnCount,
    required GuidanceState priorState,
    required Emitter<GuidanceState> emit,
  }) async {
    final result = await _answerNarrative.execute(
      query: query,
      deviceStatus: deviceStatus,
      onProgress: (update) {
        if (update.stage == GuidanceProgressStage.composing && !emit.isDone) {
          emit(
            GuidanceProcessing(
              anchorThemeCodes: priorState.anchorThemeCodes,
              turnCount: turnCount,
              anchorUserText: priorState.anchorUserText ?? query.userText,
              shownPassageIds: priorState.shownPassageIds,
              shownCardIds: priorState.shownCardIds,
              continuationPivotPassageId: priorState.continuationPivotPassageId,
              stage: update.stage,
              matchedWorkTitles: update.matchedWorkTitles,
              matchedPassageCount: update.matchedPassageCount,
              reasoningEffort: query.reasoningEffort,
            ),
          );
        }
      },
    );

    result.fold(
      onSuccess: (answer) {
        final updated = _computeNextTracking(
          answer: answer,
          query: query,
          prior: priorState,
        );
        emit(
          GuidanceAnswered(
            answer: answer,
            anchorThemeCodes: updated.anchorThemeCodes,
            turnCount: turnCount,
            anchorUserText: updated.anchorUserText,
            shownPassageIds: updated.shownPassageIds,
            shownCardIds: updated.shownCardIds,
            continuationPivotPassageId: updated.continuationPivotPassageId,
          ),
        );
      },
      onFailure: (failure) {
        emit(
          GuidanceError(
            message: failure.message,
            anchorThemeCodes: priorState.anchorThemeCodes,
            turnCount: turnCount,
            anchorUserText: priorState.anchorUserText,
            shownPassageIds: priorState.shownPassageIds,
            shownCardIds: priorState.shownCardIds,
            continuationPivotPassageId: priorState.continuationPivotPassageId,
          ),
        );
      },
    );
  }

  _TrackingSnapshot _computeNextTracking({
    required GroundedAnswer answer,
    required NarrativeQuery query,
    required GuidanceState prior,
  }) {
    final List<String> detectedThemes;
    final List<VerifiedCitation> citations;
    final List<VerifiedBridgeCard> cards;
    final FollowUpIntent intent;

    switch (answer) {
      case VerifiedBridgeAnswer(
          :final detectedThemeCodes,
          :final verifiedCitations,
          :final editorCards,
          :final responseIntent,
        ):
        detectedThemes = detectedThemeCodes;
        citations = verifiedCitations;
        cards = editorCards;
        intent = responseIntent;
      case EditorCardOnlyAnswer(
          :final detectedThemeCodes,
          :final verifiedCitations,
          :final editorCards,
          :final responseIntent,
        ):
        detectedThemes = detectedThemeCodes;
        citations = verifiedCitations;
        cards = editorCards;
        intent = responseIntent;
      default:
        return _TrackingSnapshot(
          anchorThemeCodes: prior.anchorThemeCodes,
          anchorUserText: prior.anchorUserText,
          shownPassageIds: prior.shownPassageIds,
          shownCardIds: prior.shownCardIds,
          continuationPivotPassageId: prior.continuationPivotPassageId,
        );
    }

    final switchedTopic = detectedThemes.isNotEmpty &&
        prior.anchorThemeCodes.isNotEmpty &&
        !detectedThemes.every(prior.anchorThemeCodes.contains);

    final newPassageIds =
        citations.map((c) => c.passage.id).toList(growable: false);
    final newCardIds = cards.map((c) => c.cardId).toList(growable: false);

    if (switchedTopic || prior.shownPassageIds.isEmpty) {
      return _TrackingSnapshot(
        anchorThemeCodes: detectedThemes,
        anchorUserText: query.userText,
        shownPassageIds: newPassageIds,
        shownCardIds: newCardIds,
        continuationPivotPassageId:
            newPassageIds.isNotEmpty ? newPassageIds.first : null,
      );
    }

    final mergedShownPassages = <PassageId>{
      ...prior.shownPassageIds,
      ...newPassageIds,
    }.toList(growable: false);

    final mergedShownCards = <String>{
      ...prior.shownCardIds,
      ...newCardIds,
    }.toList(growable: false);

    // Advance continuation pivot forward cleanly along the same work when elaborating,
    // so consecutive "daha detaylı açıkla" turns step through sequential sections (Deva 1 -> 2,3,4 -> 5,6,7).
    var nextPivot = prior.continuationPivotPassageId;
    if (intent == FollowUpIntent.elaborate && citations.isNotEmpty) {
      final firstWorkId = citations.first.passage.workId;
      final sameWork = citations
          .where((c) => c.passage.workId == firstWorkId)
          .toList(growable: false)
        ..sort((a, b) => a.passage.seqNo.compareTo(b.passage.seqNo));
      nextPivot = sameWork.last.passage.id;
    } else if (nextPivot == null && newPassageIds.isNotEmpty) {
      nextPivot = newPassageIds.first;
    }

    return _TrackingSnapshot(
      anchorThemeCodes:
          detectedThemes.isNotEmpty ? detectedThemes : prior.anchorThemeCodes,
      anchorUserText: prior.anchorUserText ?? query.userText,
      shownPassageIds: mergedShownPassages,
      shownCardIds: mergedShownCards,
      continuationPivotPassageId: nextPivot,
    );
  }

  void _onCleared(
    GuidanceSessionCleared event,
    Emitter<GuidanceState> emit,
  ) {
    emit(const GuidanceIdle());
  }
}

final class _TrackingSnapshot {
  const _TrackingSnapshot({
    required this.anchorThemeCodes,
    required this.anchorUserText,
    required this.shownPassageIds,
    required this.shownCardIds,
    required this.continuationPivotPassageId,
  });

  final List<String> anchorThemeCodes;
  final String? anchorUserText;
  final List<PassageId> shownPassageIds;
  final List<String> shownCardIds;
  final PassageId? continuationPivotPassageId;
}
