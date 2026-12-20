import 'package:bloc/bloc.dart';
import 'package:learning_domain/learning_domain.dart';

import 'learning_event.dart';
import 'learning_state.dart';

final class LearningBloc extends Bloc<LearningEvent, LearningState> {
  LearningBloc({
    required GetLearningDashboardUseCase getDashboard,
    required StartLearningSessionUseCase startSession,
    required SubmitAnswerUseCase submitAnswer,
    required CompleteLearningSessionUseCase completeSession,
    required UpdateNotificationSettingsUseCase updateNotificationSettings,
    RecursiveLearningScheduler scheduler = const RecursiveLearningScheduler(),
  })  : _getDashboard = getDashboard,
        _startSession = startSession,
        _submitAnswer = submitAnswer,
        _completeSession = completeSession,
        _updateNotificationSettings = updateNotificationSettings,
        _scheduler = scheduler,
        super(const LearningState()) {
    on<LearningDashboardRequested>(_onDashboardRequested);
    on<LearningSessionStarted>(_onSessionStarted);
    on<LearningOptionSelected>(_onOptionSelected);
    on<LearningFeedbackAnimationCompleted>(_onFeedbackAnimationCompleted);
    on<LearningProceedToNextQuestion>(_onProceedToNext);
    on<LearningSessionClosed>(_onSessionClosed);
    on<LearningNotificationSettingsUpdated>(_onNotificationSettingsUpdated);
  }

  final GetLearningDashboardUseCase _getDashboard;
  final StartLearningSessionUseCase _startSession;
  final SubmitAnswerUseCase _submitAnswer;
  final CompleteLearningSessionUseCase _completeSession;
  final UpdateNotificationSettingsUseCase _updateNotificationSettings;
  final RecursiveLearningScheduler _scheduler;

  Future<void> _onDashboardRequested(
    LearningDashboardRequested event,
    Emitter<LearningState> emit,
  ) async {
    emit(state.copyWith(isLoadingDashboard: true, clearError: true));
    try {
      final data = await _getDashboard.execute();
      emit(
        state.copyWith(
          dashboard: data,
          isLoadingDashboard: false,
          clearError: true,
        ),
      );
    } catch (e) {
      emit(
        state.copyWith(
          isLoadingDashboard: false,
          errorMessage: 'Öğrenme verileri yüklenemedi: $e',
        ),
      );
    }
  }

  Future<void> _onSessionStarted(
    LearningSessionStarted event,
    Emitter<LearningState> emit,
  ) async {
    emit(state.copyWith(isStartingSession: true, clearError: true));
    try {
      final queue = await _startSession.execute(
        mode: event.mode,
        workIdFilter: event.workIdFilter,
        themeCodeFilter: event.themeCodeFilter,
        targetCount: event.targetCount,
      );
      if (queue.isEmpty) {
        emit(
          state.copyWith(
            isStartingSession: false,
            errorMessage: 'Bu filtre için uygun soru bulunamadı.',
          ),
        );
        return;
      }

      emit(
        state.copyWith(
          isStartingSession: false,
          activeSession: LearningSessionViewState(
            mode: event.mode,
            workIdFilter: event.workIdFilter,
            themeCodeFilter: event.themeCodeFilter,
            queue: queue,
            currentIndex: 0,
            baseQuestionCount: queue.length,
            phase: QuizPhase.question,
            totalAnswersSubmitted: 0,
            firstTryCorrectCount: 0,
            recoveredMistakesCount: 0,
          ),
        ),
      );
    } catch (e) {
      emit(
        state.copyWith(
          isStartingSession: false,
          errorMessage: 'Oturum başlatılamadı: $e',
        ),
      );
    }
  }

  Future<void> _onOptionSelected(
    LearningOptionSelected event,
    Emitter<LearningState> emit,
  ) async {
    final session = state.activeSession;
    if (session == null || session.phase != QuizPhase.question) return;
    final item = session.currentItem;
    if (item == null) return;

    final outcome = await _submitAnswer.execute(
      item: item,
      selectedOptionId: event.optionId,
    );

    var nextQueue = session.queue;
    if (!outcome.isCorrect && outcome.scheduledIntraSessionRetry) {
      final retryResult = _scheduler.insertIntraSessionRetry(
        currentQueue: session.queue,
        currentIndex: session.currentIndex,
        missedItem: item,
        seed: session.totalAnswersSubmitted + session.currentIndex * 17,
      );
      nextQueue = retryResult.queue;
    }

    final nextFirstTry = session.firstTryCorrectCount +
        (!item.isRetry && outcome.isCorrect ? 1 : 0);
    final nextRecovered = session.recoveredMistakesCount +
        (item.isRetry && outcome.isCorrect ? 1 : 0);

    emit(
      state.copyWith(
        activeSession: session.copyWith(
          queue: nextQueue,
          selectedOptionId: event.optionId,
          lastOutcome: outcome,
          totalAnswersSubmitted: session.totalAnswersSubmitted + 1,
          firstTryCorrectCount: nextFirstTry,
          recoveredMistakesCount: nextRecovered,
          phase: outcome.isCorrect
              ? QuizPhase.animatingCorrect
              : QuizPhase.animatingWrong,
        ),
      ),
    );
  }

  void _onFeedbackAnimationCompleted(
    LearningFeedbackAnimationCompleted event,
    Emitter<LearningState> emit,
  ) {
    final session = state.activeSession;
    if (session == null) return;
    if (session.phase == QuizPhase.animatingCorrect) {
      emit(
        state.copyWith(
          activeSession: session.copyWith(phase: QuizPhase.correctAnswerPage),
        ),
      );
    } else if (session.phase == QuizPhase.animatingWrong) {
      emit(
        state.copyWith(
          activeSession: session.copyWith(phase: QuizPhase.wrongAnswerPage),
        ),
      );
    }
  }

  Future<void> _onProceedToNext(
    LearningProceedToNextQuestion event,
    Emitter<LearningState> emit,
  ) async {
    final session = state.activeSession;
    if (session == null) return;

    if (!session.isLastItem) {
      emit(
        state.copyWith(
          activeSession: session.copyWith(
            currentIndex: session.currentIndex + 1,
            phase: QuizPhase.question,
            clearSelectedOption: true,
            clearLastOutcome: true,
          ),
        ),
      );
      return;
    }

    final summary = await _completeSession.execute(
      mode: session.mode,
      totalAnswersSubmitted: session.totalAnswersSubmitted,
      baseQuestionCount: session.baseQuestionCount,
      firstTryCorrectCount: session.firstTryCorrectCount,
      recoveredMistakesCount: session.recoveredMistakesCount,
    );

    emit(
      state.copyWith(
        activeSession: session.copyWith(
          phase: QuizPhase.summary,
          summary: summary,
          clearSelectedOption: true,
          clearLastOutcome: true,
        ),
      ),
    );

    // Refresh dashboard in the background so streak & mastery cards stay current.
    final updatedDashboard = await _getDashboard.execute();
    emit(state.copyWith(dashboard: updatedDashboard));
  }

  Future<void> _onSessionClosed(
    LearningSessionClosed event,
    Emitter<LearningState> emit,
  ) async {
    emit(state.copyWith(clearActiveSession: true));
    final updatedDashboard = await _getDashboard.execute();
    emit(state.copyWith(dashboard: updatedDashboard));
  }

  Future<void> _onNotificationSettingsUpdated(
    LearningNotificationSettingsUpdated event,
    Emitter<LearningState> emit,
  ) async {
    final saved = await _updateNotificationSettings.execute(
      event.settings,
      requestOsPermission: event.requestOsPermission,
    );
    final dash = state.dashboard;
    if (dash != null) {
      emit(
        state.copyWith(
          dashboard: LearningDashboardData(
            streak: dash.streak,
            dueCount: dash.dueCount,
            strugglingCount: dash.strugglingCount,
            masteredCount: dash.masteredCount,
            totalPoolCount: dash.totalPoolCount,
            tierSummary: dash.tierSummary,
            availableWorks: dash.availableWorks,
            notificationSettings: saved,
          ),
        ),
      );
    }
  }
}
