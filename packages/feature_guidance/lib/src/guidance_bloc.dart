import 'package:bloc/bloc.dart';
import 'package:core_domain/core_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';

import 'guidance_event.dart';
import 'guidance_state.dart';

/// Deterministic Bloc state machine for Narrative-to-Risale guidance with Stateless Re-Grounding.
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
    emit(const GuidanceProcessing(anchorThemeCodes: <String>[], turnCount: 1));
    await _runPipeline(
      query: NarrativeQuery(userText: event.userText),
      deviceStatus: event.deviceStatus,
      turnCount: 1,
      emit: emit,
    );
  }

  Future<void> _onFollowUpSubmitted(
    FollowUpSubmitted event,
    Emitter<GuidanceState> emit,
  ) async {
    final nextTurn = state.turnCount + 1;
    final anchorThemes = state.anchorThemeCodes;
    emit(
      GuidanceProcessing(
        anchorThemeCodes: anchorThemes,
        turnCount: nextTurn,
      ),
    );

    // Stateless Re-Grounding: passes ONLY safe theme codes, NEVER previous AI text.
    await _runPipeline(
      query: NarrativeQuery(
        userText: event.followUpText,
        anchorThemeCodes: anchorThemes,
      ),
      deviceStatus: event.deviceStatus,
      turnCount: nextTurn,
      emit: emit,
    );
  }

  Future<void> _runPipeline({
    required NarrativeQuery query,
    required DeviceRuntimeStatus deviceStatus,
    required int turnCount,
    required Emitter<GuidanceState> emit,
  }) async {
    final result = await _answerNarrative.execute(
      query: query,
      deviceStatus: deviceStatus,
    );

    result.fold(
      onSuccess: (answer) {
        final nextAnchors = switch (answer) {
          VerifiedBridgeAnswer(:final detectedThemeCodes) => detectedThemeCodes,
          EditorCardOnlyAnswer(:final detectedThemeCodes) => detectedThemeCodes,
          _ => state.anchorThemeCodes,
        };
        emit(
          GuidanceAnswered(
            answer: answer,
            anchorThemeCodes: nextAnchors,
            turnCount: turnCount,
          ),
        );
      },
      onFailure: (failure) {
        emit(
          GuidanceError(
            message: failure.message,
            anchorThemeCodes: state.anchorThemeCodes,
            turnCount: turnCount,
          ),
        );
      },
    );
  }

  void _onCleared(
    GuidanceSessionCleared event,
    Emitter<GuidanceState> emit,
  ) {
    emit(const GuidanceIdle());
  }
}
