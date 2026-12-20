import 'package:corpus_domain/corpus_domain.dart';

import 'entities.dart';
import 'hybrid_question_pool_builder.dart';
import 'ports.dart';
import 'recursive_learning_scheduler.dart';
import 'streak_calculator.dart';

final class GetLearningDashboardUseCase {
  const GetLearningDashboardUseCase({
    required HybridQuestionPoolBuilder poolBuilder,
    required LearningProgressPort progressPort,
    required CorpusReadPort corpusRead,
    required ClockPort clock,
    StreakCalculator streakCalculator = const StreakCalculator(),
  })  : _poolBuilder = poolBuilder,
        _progressPort = progressPort,
        _corpusRead = corpusRead,
        _clock = clock,
        _streakCalculator = streakCalculator;

  final HybridQuestionPoolBuilder _poolBuilder;
  final LearningProgressPort _progressPort;
  final CorpusReadPort _corpusRead;
  final ClockPort _clock;
  final StreakCalculator _streakCalculator;

  Future<LearningDashboardData> execute() async {
    final nowLocal = _clock.nowLocal();
    final nowUtc = _clock.nowUtc();

    final pool = await _poolBuilder.buildPool();
    final progressRes = await _progressPort.listAllProgress();
    final progressList = progressRes.fold(
      onSuccess: (items) => items,
      onFailure: (_) => const <QuestionProgress>[],
    );
    final progressById = <String, QuestionProgress>{
      for (final p in progressList) p.questionId: p,
    };

    final masteryRes = await _progressPort.listConceptMastery();
    final masteryList = masteryRes.fold(
      onSuccess: (items) => items,
      onFailure: (_) => const <ConceptMastery>[],
    );
    final remediationCount =
        masteryList.where((m) => m.needsRemediation).length;

    final rawStreakRes = await _progressPort.loadStreakState();
    final rawStreak = rawStreakRes.fold(
      onSuccess: (s) => s,
      onFailure: (_) => StreakSnapshot.empty(),
    );
    final recentRes = await _progressPort.loadRecentActivity(days: 30);
    final recent = recentRes.fold(
      onSuccess: (items) => items,
      onFailure: (_) => const <DailyActivityRecord>[],
    );
    final evaluatedStreak = _streakCalculator.evaluateCurrentStreak(
      rawStreak,
      nowLocal,
      recentActivity: recent,
    );

    final worksRes = await _corpusRead.listWorks(langCode: 'tr');
    final works = worksRes.fold(
      onSuccess: (items) => items,
      onFailure: (_) => const <WorkSummary>[],
    );

    final notifRes = await _progressPort.loadNotificationSettings();
    final notifSettings = notifRes.fold(
      onSuccess: (s) => s,
      onFailure: (_) => NotificationScheduleSettings.defaults(),
    );

    var dueCount = 0;
    var strugglingCount = 0;
    var masteredCount = 0;
    var t1Total = 0;
    var t1Mastered = 0;
    var t2Total = 0;
    var t2Mastered = 0;
    var t3Total = 0;
    var t3Mastered = 0;

    for (final q in pool) {
      final p = progressById[q.questionId];
      final mastered = p?.isMastered ?? false;
      if (p != null && p.isDue(nowUtc)) dueCount++;
      if (p != null && p.isStruggling) strugglingCount++;
      if (mastered) masteredCount++;

      switch (q.tier) {
        case QuestionTier.lexicalAnchor:
          t1Total++;
          if (mastered) t1Mastered++;
        case QuestionTier.themeContext:
          t2Total++;
          if (mastered) t2Mastered++;
        case QuestionTier.deepComprehension:
          t3Total++;
          if (mastered) t3Mastered++;
      }
    }

    return LearningDashboardData(
      streak: evaluatedStreak,
      dueCount: dueCount,
      strugglingCount: strugglingCount,
      masteredCount: masteredCount,
      totalPoolCount: pool.length,
      tierSummary: TierMasterySummary(
        tier1Mastered: t1Mastered,
        tier1Total: t1Total,
        tier2Mastered: t2Mastered,
        tier2Total: t2Total,
        tier3Mastered: t3Mastered,
        tier3Total: t3Total,
        conceptsInRemediation: remediationCount,
      ),
      availableWorks: works,
      notificationSettings: notifSettings,
    );
  }
}

final class StartLearningSessionUseCase {
  const StartLearningSessionUseCase({
    required HybridQuestionPoolBuilder poolBuilder,
    required LearningProgressPort progressPort,
    required ClockPort clock,
    RecursiveLearningScheduler scheduler = const RecursiveLearningScheduler(),
  })  : _poolBuilder = poolBuilder,
        _progressPort = progressPort,
        _clock = clock,
        _scheduler = scheduler;

  final HybridQuestionPoolBuilder _poolBuilder;
  final LearningProgressPort _progressPort;
  final ClockPort _clock;
  final RecursiveLearningScheduler _scheduler;

  Future<List<SessionQueueItem>> execute({
    required LearningSessionMode mode,
    String? workIdFilter,
    String? themeCodeFilter,
    int targetCount = 5,
  }) async {
    final nowUtc = _clock.nowUtc();
    var pool = await _poolBuilder.buildPool(
      workIdFilter: workIdFilter,
      themeCodeFilter: themeCodeFilter,
    );
    if (pool.isEmpty && workIdFilter != null) {
      pool = await _poolBuilder.buildPool();
    }

    final progressRes = await _progressPort.listAllProgress();
    final progressById = <String, QuestionProgress>{
      for (final p in progressRes.fold(
        onSuccess: (items) => items,
        onFailure: (_) => const <QuestionProgress>[],
      ))
        p.questionId: p,
    };

    final masteryRes = await _progressPort.listConceptMastery();
    final masteryByConcept = <String, ConceptMastery>{
      for (final m in masteryRes.fold(
        onSuccess: (items) => items,
        onFailure: (_) => const <ConceptMastery>[],
      ))
        m.conceptKey: m,
    };

    return _scheduler.selectSessionQuestions(
      pool: pool,
      progressById: progressById,
      masteryByConcept: masteryByConcept,
      mode: mode,
      nowUtc: nowUtc,
      targetCount: targetCount,
      seed: nowUtc.millisecondsSinceEpoch,
    );
  }
}

final class SubmitAnswerUseCase {
  const SubmitAnswerUseCase({
    required LearningProgressPort progressPort,
    required ClockPort clock,
    RecursiveLearningScheduler scheduler = const RecursiveLearningScheduler(),
  })  : _progressPort = progressPort,
        _clock = clock,
        _scheduler = scheduler;

  final LearningProgressPort _progressPort;
  final ClockPort _clock;
  final RecursiveLearningScheduler _scheduler;

  Future<AnswerOutcome> execute({
    required SessionQueueItem item,
    required String selectedOptionId,
  }) async {
    final nowUtc = _clock.nowUtc();
    final nowLocal = _clock.nowLocal();
    final localDate = _clock.formatLocalDate(nowLocal);
    final q = item.question;
    final isCorrect = selectedOptionId == q.correctOptionId;

    final existingRes =
        await _progressPort.getProgressForQuestions(<String>[q.questionId]);
    final existing = existingRes.fold(
      onSuccess: (map) => map[q.questionId],
      onFailure: (_) => null,
    );

    final updatedProgress = _scheduler.recordAttempt(
      existing,
      question: q,
      isCorrect: isCorrect,
      nowUtc: nowUtc,
    );
    await _progressPort.upsertProgress(updatedProgress);

    final conceptKey =
        q.conceptKeys.isNotEmpty ? q.conceptKeys.first : q.themeCode;
    final masteryRes = await _progressPort.listConceptMastery();
    ConceptMastery? existingMastery;
    for (final m in masteryRes.fold(
      onSuccess: (items) => items,
      onFailure: (_) => const <ConceptMastery>[],
    )) {
      if (m.conceptKey == conceptKey) {
        existingMastery = m;
        break;
      }
    }

    final masteryResult = _scheduler.updateConceptMastery(
      existingMastery,
      question: q,
      isCorrect: isCorrect,
      nowUtc: nowUtc,
    );
    await _progressPort.upsertConceptMastery(masteryResult.mastery);

    final eventId =
        '${q.questionId}-${nowUtc.microsecondsSinceEpoch}-${item.retryCount}';
    await _progressPort.recordAnswerEvent(
      eventId: eventId,
      questionId: q.questionId,
      passageId: q.passage.id,
      tier: q.tier,
      isCorrect: isCorrect,
      answeredAtUtc: nowUtc,
      localDate: localDate,
    );

    final willRetry =
        !isCorrect && item.retryCount < RecursiveLearningScheduler.maxIntraSessionRetries;

    return AnswerOutcome(
      question: q,
      selectedOptionId: selectedOptionId,
      isCorrect: isCorrect,
      updatedProgress: updatedProgress,
      scheduledIntraSessionRetry: willRetry,
      triggeredSpiralRemediation: masteryResult.triggeredSpiralRemediation,
      nextReviewInDays: updatedProgress.intervalDays,
      spiralConceptKey:
          masteryResult.triggeredSpiralRemediation ? conceptKey : null,
    );
  }
}

final class CompleteLearningSessionUseCase {
  const CompleteLearningSessionUseCase({
    required LearningProgressPort progressPort,
    required LocalNotificationSchedulerPort notificationScheduler,
    required ClockPort clock,
    StreakCalculator streakCalculator = const StreakCalculator(),
  })  : _progressPort = progressPort,
        _notificationScheduler = notificationScheduler,
        _clock = clock,
        _streakCalculator = streakCalculator;

  final LearningProgressPort _progressPort;
  final LocalNotificationSchedulerPort _notificationScheduler;
  final ClockPort _clock;
  final StreakCalculator _streakCalculator;

  Future<SessionSummary> execute({
    required LearningSessionMode mode,
    required int totalAnswersSubmitted,
    required int baseQuestionCount,
    required int firstTryCorrectCount,
    required int recoveredMistakesCount,
  }) async {
    final nowLocal = _clock.nowLocal();
    final nowUtc = _clock.nowUtc();

    final rawStreak = (await _progressPort.loadStreakState()).fold(
      onSuccess: (s) => s,
      onFailure: (_) => StreakSnapshot.empty(),
    );
    final recent = (await _progressPort.loadRecentActivity(days: 30)).fold(
      onSuccess: (items) => items,
      onFailure: (_) => const <DailyActivityRecord>[],
    );
    final beforeEvaluated = _streakCalculator.evaluateCurrentStreak(
      rawStreak,
      nowLocal,
      recentActivity: recent,
    );

    final shouldMarkDailyDone = mode == LearningSessionMode.dailyRll;
    final StreakSnapshot updatedStreak;
    final DailyActivityRecord todayRecord;
    final bool streakIncremented;

    if (shouldMarkDailyDone) {
      final result = _streakCalculator.recordDailySessionCompletion(
        stored: rawStreak,
        nowLocal: nowLocal,
        sessionQuestionsAnswered: totalAnswersSubmitted,
        sessionCorrectAnswers: firstTryCorrectCount + recoveredMistakesCount,
        recentActivity: recent,
      );
      updatedStreak = result.updatedStreak;
      todayRecord = result.todayRecord;
      streakIncremented = result.streakIncremented;
    } else {
      final todayKey = _streakCalculator.formatLocalDate(nowLocal);
      DailyActivityRecord? existingToday;
      for (final rec in recent) {
        if (rec.localDate == todayKey) {
          existingToday = rec;
          break;
        }
      }
      todayRecord = DailyActivityRecord(
        localDate: todayKey,
        questionsAnswered:
            (existingToday?.questionsAnswered ?? 0) + totalAnswersSubmitted,
        correctAnswers: (existingToday?.correctAnswers ?? 0) +
            firstTryCorrectCount +
            recoveredMistakesCount,
        dailySessionCompleted: existingToday?.dailySessionCompleted ?? false,
      );
      updatedStreak = beforeEvaluated.copyWith(
        todayQuestionsAnswered: todayRecord.questionsAnswered,
        totalSessionsCompleted: beforeEvaluated.totalSessionsCompleted + 1,
      );
      streakIncremented = false;
    }

    await _progressPort.saveStreakAndActivity(
      streak: updatedStreak,
      todayRecord: todayRecord,
      updatedAtUtc: nowUtc,
    );

    final settings = (await _progressPort.loadNotificationSettings()).fold(
      onSuccess: (s) => s,
      onFailure: (_) => NotificationScheduleSettings.defaults(),
    );
    // Smart cancellation: remaining slots for today are skipped and resumed tomorrow.
    await _notificationScheduler.syncRollingSchedule(
      settings: settings,
      streak: updatedStreak,
      nowLocal: nowLocal,
      horizonDays: 14,
    );

    return SessionSummary(
      mode: mode,
      totalAnswersSubmitted: totalAnswersSubmitted,
      baseQuestionCount: baseQuestionCount,
      firstTryCorrectCount: firstTryCorrectCount,
      recoveredMistakesCount: recoveredMistakesCount,
      streakBefore: beforeEvaluated.currentStreak,
      streakAfter: updatedStreak.currentStreak,
      dailyGoalJustCompleted: streakIncremented,
      notificationsDeferredToTomorrow:
          settings.masterEnabled && updatedStreak.completedToday,
    );
  }
}

final class UpdateNotificationSettingsUseCase {
  const UpdateNotificationSettingsUseCase({
    required LearningProgressPort progressPort,
    required LocalNotificationSchedulerPort notificationScheduler,
    required ClockPort clock,
    StreakCalculator streakCalculator = const StreakCalculator(),
  })  : _progressPort = progressPort,
        _notificationScheduler = notificationScheduler,
        _clock = clock,
        _streakCalculator = streakCalculator;

  final LearningProgressPort _progressPort;
  final LocalNotificationSchedulerPort _notificationScheduler;
  final ClockPort _clock;
  final StreakCalculator _streakCalculator;

  Future<NotificationScheduleSettings> execute(
    NotificationScheduleSettings nextSettings, {
    bool requestOsPermission = true,
  }) async {
    final effective = nextSettings;
    if (effective.masterEnabled && requestOsPermission) {
      await _notificationScheduler.requestPermission();
    }

    await _progressPort.saveNotificationSettings(
      effective,
      updatedAtUtc: _clock.nowUtc(),
    );

    final nowLocal = _clock.nowLocal();
    final rawStreak = (await _progressPort.loadStreakState()).fold(
      onSuccess: (s) => s,
      onFailure: (_) => StreakSnapshot.empty(),
    );
    final recent = (await _progressPort.loadRecentActivity(days: 7)).fold(
      onSuccess: (items) => items,
      onFailure: (_) => const <DailyActivityRecord>[],
    );
    final streak = _streakCalculator.evaluateCurrentStreak(
      rawStreak,
      nowLocal,
      recentActivity: recent,
    );

    if (effective.masterEnabled) {
      await _notificationScheduler.syncRollingSchedule(
        settings: effective,
        streak: streak,
        nowLocal: nowLocal,
        horizonDays: 14,
      );
    } else {
      await _notificationScheduler.cancelAll();
    }

    return effective;
  }
}
