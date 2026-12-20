import 'package:learning_domain/learning_domain.dart';

enum QuizPhase {
  question,
  animatingCorrect,
  animatingWrong,
  correctAnswerPage,
  wrongAnswerPage,
  summary,
}

final class LearningSessionViewState {
  const LearningSessionViewState({
    required this.mode,
    required this.queue,
    required this.currentIndex,
    required this.baseQuestionCount,
    required this.phase,
    required this.totalAnswersSubmitted,
    required this.firstTryCorrectCount,
    required this.recoveredMistakesCount,
    this.workIdFilter,
    this.themeCodeFilter,
    this.selectedOptionId,
    this.lastOutcome,
    this.summary,
  });

  final LearningSessionMode mode;
  final List<SessionQueueItem> queue;
  final int currentIndex;
  final int baseQuestionCount;
  final QuizPhase phase;
  final int totalAnswersSubmitted;
  final int firstTryCorrectCount;
  final int recoveredMistakesCount;
  final String? workIdFilter;
  final String? themeCodeFilter;
  final String? selectedOptionId;
  final AnswerOutcome? lastOutcome;
  final SessionSummary? summary;

  SessionQueueItem? get currentItem =>
      (currentIndex >= 0 && currentIndex < queue.length)
          ? queue[currentIndex]
          : null;

  bool get isLastItem => currentIndex >= queue.length - 1;

  double get progressRatio => queue.isEmpty
      ? 0.0
      : ((currentIndex + (phase == QuizPhase.summary ? 1 : 0)) / queue.length)
          .clamp(0.0, 1.0);

  LearningSessionViewState copyWith({
    List<SessionQueueItem>? queue,
    int? currentIndex,
    QuizPhase? phase,
    int? totalAnswersSubmitted,
    int? firstTryCorrectCount,
    int? recoveredMistakesCount,
    String? selectedOptionId,
    bool clearSelectedOption = false,
    AnswerOutcome? lastOutcome,
    bool clearLastOutcome = false,
    SessionSummary? summary,
  }) {
    return LearningSessionViewState(
      mode: mode,
      queue: queue ?? this.queue,
      currentIndex: currentIndex ?? this.currentIndex,
      baseQuestionCount: baseQuestionCount,
      phase: phase ?? this.phase,
      totalAnswersSubmitted:
          totalAnswersSubmitted ?? this.totalAnswersSubmitted,
      firstTryCorrectCount: firstTryCorrectCount ?? this.firstTryCorrectCount,
      recoveredMistakesCount:
          recoveredMistakesCount ?? this.recoveredMistakesCount,
      workIdFilter: workIdFilter,
      themeCodeFilter: themeCodeFilter,
      selectedOptionId: clearSelectedOption
          ? null
          : (selectedOptionId ?? this.selectedOptionId),
      lastOutcome: clearLastOutcome ? null : (lastOutcome ?? this.lastOutcome),
      summary: summary ?? this.summary,
    );
  }
}

final class LearningState {
  const LearningState({
    this.dashboard,
    this.isLoadingDashboard = false,
    this.isStartingSession = false,
    this.activeSession,
    this.errorMessage,
  });

  final LearningDashboardData? dashboard;
  final bool isLoadingDashboard;
  final bool isStartingSession;
  final LearningSessionViewState? activeSession;
  final String? errorMessage;

  LearningState copyWith({
    LearningDashboardData? dashboard,
    bool? isLoadingDashboard,
    bool? isStartingSession,
    LearningSessionViewState? activeSession,
    bool clearActiveSession = false,
    String? errorMessage,
    bool clearError = false,
  }) {
    return LearningState(
      dashboard: dashboard ?? this.dashboard,
      isLoadingDashboard: isLoadingDashboard ?? this.isLoadingDashboard,
      isStartingSession: isStartingSession ?? this.isStartingSession,
      activeSession:
          clearActiveSession ? null : (activeSession ?? this.activeSession),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}
