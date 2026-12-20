import 'package:bloc/bloc.dart';
import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';

import 'guidance_event.dart';
import 'guidance_state.dart';

/// Deterministic Bloc state machine for Narrative-to-Risale guidance with Stateless Re-Grounding.
/// Never stores or forwards previous AI text; tracks only safe topic anchors & shown DB passage IDs.
final class GuidanceBloc extends Bloc<GuidanceEvent, GuidanceState> {
  GuidanceBloc({
    required AnswerNarrativeUseCase answerNarrative,
    this.streamEmitThrottle = const Duration(milliseconds: 20),
  })  : _answerNarrative = answerNarrative,
        super(const GuidanceIdle()) {
    on<NarrativeSubmitted>(_onNarrativeSubmitted);
    on<FollowUpSubmitted>(_onFollowUpSubmitted);
    on<GuidanceSessionCleared>(_onCleared);
    on<GuidanceSessionRestored>(_onRestored);
  }

  final AnswerNarrativeUseCase _answerNarrative;
  final Duration streamEmitThrottle;
  int _activeGeneration = 0;

  Future<void> _onNarrativeSubmitted(
    NarrativeSubmitted event,
    Emitter<GuidanceState> emit,
  ) async {
    final generation = ++_activeGeneration;
    emit(
      GuidanceProcessing(
        anchorThemeCodes: const <String>[],
        turnCount: 1,
        anchorUserText: event.userText,
      ),
    );
    await _runPipeline(
      query: NarrativeQuery(
        userText: event.userText,
        speedProfile: event.speedProfile,
        turnCount: 1,
      ),
      deviceStatus: event.deviceStatus,
      turnCount: 1,
      priorState: const GuidanceIdle(),
      processingAnchorThemes: const <String>[],
      processingAnchorUserText: event.userText,
      generation: generation,
      emit: emit,
    );
  }

  Future<void> _onFollowUpSubmitted(
    FollowUpSubmitted event,
    Emitter<GuidanceState> emit,
  ) async {
    final generation = ++_activeGeneration;
    final prior = state;
    final nextTurn = prior.turnCount + 1;
    emit(
      GuidanceProcessing(
        anchorThemeCodes: prior.anchorThemeCodes,
        turnCount: nextTurn,
        anchorUserText: prior.anchorUserText,
        shownPassageIds: prior.shownPassageIds,
        lastTurnPassageIds: prior.lastTurnPassageIds,
        shownCardIds: prior.shownCardIds,
        continuationPivotPassageId: prior.continuationPivotPassageId,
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
        lastTurnPassageIds: prior.lastTurnPassageIds,
        alreadyShownCardIds: prior.shownCardIds,
        continuationPivotPassageId: prior.continuationPivotPassageId,
        explicitIntent: event.explicitIntent,
        speedProfile: event.speedProfile,
        turnCount: nextTurn,
      ),
      deviceStatus: event.deviceStatus,
      turnCount: nextTurn,
      priorState: prior,
      processingAnchorThemes: prior.anchorThemeCodes,
      processingAnchorUserText: prior.anchorUserText,
      generation: generation,
      emit: emit,
    );
  }

  Future<void> _runPipeline({
    required NarrativeQuery query,
    required DeviceRuntimeStatus deviceStatus,
    required int turnCount,
    required GuidanceState priorState,
    required List<String> processingAnchorThemes,
    required String? processingAnchorUserText,
    required int generation,
    required Emitter<GuidanceState> emit,
  }) async {
    final clock = Stopwatch()..start();
    final throttleMs = streamEmitThrottle.inMilliseconds;
    var lastEmitMs = 0;
    var lastEmittedReply = '';

    void handlePartialReply(String partialReply) {
      if (emit.isDone || _activeGeneration != generation) return;
      if (partialReply == lastEmittedReply) return;
      final nowMs = clock.elapsedMilliseconds;
      final isFirstVisible = lastEmittedReply.isEmpty && partialReply.isNotEmpty;
      final isSafetyClear = lastEmittedReply.isNotEmpty && partialReply.isEmpty;
      if (!isFirstVisible &&
          !isSafetyClear &&
          throttleMs > 0 &&
          nowMs - lastEmitMs < throttleMs) {
        return;
      }
      lastEmitMs = nowMs;
      lastEmittedReply = partialReply;
      emit(
        GuidanceProcessing(
          anchorThemeCodes: processingAnchorThemes,
          turnCount: turnCount,
          anchorUserText: processingAnchorUserText,
          shownPassageIds: priorState.shownPassageIds,
          lastTurnPassageIds: priorState.lastTurnPassageIds,
          shownCardIds: priorState.shownCardIds,
          continuationPivotPassageId: priorState.continuationPivotPassageId,
          streamingReply: partialReply,
        ),
      );
    }

    final result = await _answerNarrative.execute(
      query: query,
      deviceStatus: deviceStatus,
      onPartialReply: handlePartialReply,
    );

    if (emit.isDone || _activeGeneration != generation) return;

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
            lastTurnPassageIds: updated.lastTurnPassageIds,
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
            lastTurnPassageIds: priorState.lastTurnPassageIds,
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
    final QueryResponseArchetype archetype;

    switch (answer) {
      case VerifiedBridgeAnswer(
          :final detectedThemeCodes,
          :final verifiedCitations,
          :final editorCards,
          :final responseIntent,
          :final responseArchetype,
        ):
        detectedThemes = detectedThemeCodes;
        citations = verifiedCitations;
        cards = editorCards;
        intent = responseIntent;
        archetype = responseArchetype;
      case EditorCardOnlyAnswer(
          :final detectedThemeCodes,
          :final verifiedCitations,
          :final editorCards,
          :final responseIntent,
          :final responseArchetype,
        ):
        detectedThemes = detectedThemeCodes;
        citations = verifiedCitations;
        cards = editorCards;
        intent = responseIntent;
        archetype = responseArchetype;
      default:
        return _TrackingSnapshot(
          anchorThemeCodes: prior.anchorThemeCodes,
          anchorUserText: prior.anchorUserText,
          shownPassageIds: prior.shownPassageIds,
          lastTurnPassageIds: prior.lastTurnPassageIds,
          shownCardIds: prior.shownCardIds,
          continuationPivotPassageId: prior.continuationPivotPassageId,
        );
    }

    // Preserve prior conversation grounding state across pure greetings, gratitude,
    // or farewells so saying "Teşekkürler" mid-chat never resets active book/passage context.
    if (archetype == QueryResponseArchetype.socialGreeting ||
        citations.isEmpty) {
      return _TrackingSnapshot(
        anchorThemeCodes: prior.anchorThemeCodes,
        anchorUserText: prior.anchorUserText,
        shownPassageIds: prior.shownPassageIds,
        lastTurnPassageIds: prior.lastTurnPassageIds,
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
        lastTurnPassageIds: newPassageIds,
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

    final isClarificationTurn =
        archetype == QueryResponseArchetype.passageClarification ||
            intent == FollowUpIntent.simplify;

    // Preserve multi-item selection list across clarification turns so the user can ask
    // "2. pasajı anlamadım" followed by "peki 3. pasaj ne anlatıyor?" seamlessly.
    final nextLastTurnPassageIds =
        (isClarificationTurn && prior.lastTurnPassageIds.length > 1)
            ? prior.lastTurnPassageIds
            : (newPassageIds.isNotEmpty
                ? newPassageIds
                : prior.lastTurnPassageIds);

    // Advance continuation pivot forward cleanly along the same work when elaborating,
    // and re-anchor when switching to a new chapter study or curated selection.
    var nextPivot = prior.continuationPivotPassageId;
    if (intent == FollowUpIntent.elaborate && citations.isNotEmpty) {
      final firstWorkId = citations.first.passage.workId;
      final sameWork = citations
          .where((c) => c.passage.workId == firstWorkId)
          .toList(growable: false)
        ..sort((a, b) => a.passage.seqNo.compareTo(b.passage.seqNo));
      nextPivot = sameWork.last.passage.id;
    } else if (!isClarificationTurn && newPassageIds.isNotEmpty) {
      nextPivot = newPassageIds.first;
    } else if (nextPivot == null && newPassageIds.isNotEmpty) {
      nextPivot = newPassageIds.first;
    }

    final nextAnchorUserText =
        (archetype == QueryResponseArchetype.chapterOrWorkStudy ||
                archetype == QueryResponseArchetype.curatedSelection)
            ? query.userText
            : (prior.anchorUserText ?? query.userText);

    return _TrackingSnapshot(
      anchorThemeCodes:
          detectedThemes.isNotEmpty ? detectedThemes : prior.anchorThemeCodes,
      anchorUserText: nextAnchorUserText,
      shownPassageIds: mergedShownPassages,
      lastTurnPassageIds: nextLastTurnPassageIds,
      shownCardIds: mergedShownCards,
      continuationPivotPassageId: nextPivot,
    );
  }

  void _onCleared(
    GuidanceSessionCleared event,
    Emitter<GuidanceState> emit,
  ) {
    _activeGeneration++;
    emit(const GuidanceIdle());
  }

  void _onRestored(
    GuidanceSessionRestored event,
    Emitter<GuidanceState> emit,
  ) {
    _activeGeneration++;
    emit(
      GuidanceRestored(
        anchorThemeCodes: event.anchorThemeCodes,
        turnCount: event.turnCount,
        anchorUserText: event.anchorUserText,
        shownPassageIds: event.shownPassageIds,
        lastTurnPassageIds: event.shownPassageIds,
        shownCardIds: event.shownCardIds,
        continuationPivotPassageId: event.continuationPivotPassageId,
      ),
    );
  }
}

final class _TrackingSnapshot {
  const _TrackingSnapshot({
    required this.anchorThemeCodes,
    required this.anchorUserText,
    required this.shownPassageIds,
    required this.lastTurnPassageIds,
    required this.shownCardIds,
    required this.continuationPivotPassageId,
  });

  final List<String> anchorThemeCodes;
  final String? anchorUserText;
  final List<PassageId> shownPassageIds;
  final List<PassageId> lastTurnPassageIds;
  final List<String> shownCardIds;
  final PassageId? continuationPivotPassageId;
}
