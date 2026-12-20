import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:feature_learning/feature_learning.dart';
import 'package:learning_data/learning_data.dart';
import 'package:learning_domain/learning_domain.dart';
import 'package:test/test.dart';

final class _FixedClock implements ClockPort {
  const _FixedClock(this.now);
  final DateTime now;

  @override
  DateTime nowLocal() => now;

  @override
  DateTime nowUtc() => now.toUtc();

  @override
  String formatLocalDate(DateTime local) =>
      '${local.year.toString().padLeft(4, '0')}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
}

final class _NoOpNotifier implements LocalNotificationSchedulerPort {
  @override
  Future<void> cancelAll() async {}
  @override
  Future<bool> requestPermission() async => true;
  @override
  Future<void> syncRollingSchedule({
    required NotificationScheduleSettings settings,
    required StreakSnapshot streak,
    required DateTime nowLocal,
    int horizonDays = 14,
  }) async {}
}

void main() {
  test('LearningBloc drives full quiz lifecycle including wrong retry and summary streak increment', () async {
    final corpus = SyntheticCorpusRepository();
    final progress = SqliteLearningProgressRepository.inMemory();
    final clock = _FixedClock(DateTime(2026, 12, 20, 12, 0));
    final notifier = _NoOpNotifier();
    final poolBuilder = HybridQuestionPoolBuilder(
      curatedBank: JsonCuratedQuestionBank.defaultSynthetic(),
      corpusRead: corpus,
      hybridSearch: corpus,
      situationGraph: corpus,
      lexiconLookup: corpus,
      integrityVerifier: const CitationIntegrityVerifier(),
    );

    final bloc = LearningBloc(
      getDashboard: GetLearningDashboardUseCase(
        poolBuilder: poolBuilder,
        progressPort: progress,
        corpusRead: corpus,
        clock: clock,
      ),
      startSession: StartLearningSessionUseCase(
        poolBuilder: poolBuilder,
        progressPort: progress,
        clock: clock,
      ),
      submitAnswer: SubmitAnswerUseCase(
        progressPort: progress,
        clock: clock,
      ),
      completeSession: CompleteLearningSessionUseCase(
        progressPort: progress,
        notificationScheduler: notifier,
        clock: clock,
      ),
      updateNotificationSettings: UpdateNotificationSettingsUseCase(
        progressPort: progress,
        notificationScheduler: notifier,
        clock: clock,
      ),
    );

    bloc.add(const LearningDashboardRequested());
    await bloc.stream.firstWhere((s) => s.dashboard != null);
    expect(bloc.state.dashboard!.totalPoolCount, greaterThanOrEqualTo(5));

    bloc.add(const LearningSessionStarted(mode: LearningSessionMode.dailyRll, targetCount: 2));
    await bloc.stream.firstWhere((s) => s.activeSession != null);
    expect(bloc.state.activeSession!.queue.length, 2);

    // 1st question: intentionally pick WRONG option -> animatingWrong -> wrongAnswerPage (queues retry!)
    final firstQ = bloc.state.activeSession!.currentItem!.question;
    final wrongOpt = firstQ.options.firstWhere((o) => o.id != firstQ.correctOptionId);
    bloc.add(LearningOptionSelected(wrongOpt.id));
    await bloc.stream.firstWhere((s) => s.activeSession?.phase == QuizPhase.animatingWrong);
    expect(bloc.state.activeSession!.queue.length, 3); // 1 intra-session retry added!

    bloc.add(const LearningFeedbackAnimationCompleted());
    await bloc.stream.firstWhere((s) => s.activeSession?.phase == QuizPhase.wrongAnswerPage);

    bloc.add(const LearningProceedToNextQuestion());
    await bloc.stream.firstWhere((s) => s.activeSession?.phase == QuizPhase.question);

    // Complete remaining items correctly
    while (bloc.state.activeSession?.phase == QuizPhase.question) {
      final q = bloc.state.activeSession!.currentItem!.question;
      bloc.add(LearningOptionSelected(q.correctOptionId));
      await bloc.stream.firstWhere((s) => s.activeSession?.phase == QuizPhase.animatingCorrect);
      bloc.add(const LearningFeedbackAnimationCompleted());
      await bloc.stream.firstWhere((s) => s.activeSession?.phase == QuizPhase.correctAnswerPage);
      bloc.add(const LearningProceedToNextQuestion());
      await bloc.stream.firstWhere(
        (s) =>
            s.activeSession?.phase == QuizPhase.question ||
            s.activeSession?.phase == QuizPhase.summary,
      );
    }

    expect(bloc.state.activeSession!.phase, QuizPhase.summary);
    expect(bloc.state.activeSession!.summary!.streakAfter, 1);
    expect(bloc.state.activeSession!.summary!.dailyGoalJustCompleted, isTrue);
    expect(bloc.state.activeSession!.summary!.recoveredMistakesCount, 1);

    await bloc.close();
    progress.close();
  });
}
