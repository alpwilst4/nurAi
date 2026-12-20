import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';

/// 3-tier Recursive Language Learning (RLL) hierarchy.
enum QuestionTier {
  /// Tier 1: Ottoman/Risale vocabulary & concept meaning anchored in a passage.
  lexicalAnchor,

  /// Tier 2: Thematic & contextual recognition across canonical works.
  themeContext,

  /// Tier 3: Deep comprehension ("Burada ne anlatılmak istenmiş?").
  deepComprehension,
}

extension QuestionTierLabels on QuestionTier {
  String get displayTitleTr => switch (this) {
        QuestionTier.lexicalAnchor => 'Kavram & Lügat',
        QuestionTier.themeContext => 'Tema & Bağlam',
        QuestionTier.deepComprehension => 'Derin Anlam',
      };

  int get levelNumber => switch (this) {
        QuestionTier.lexicalAnchor => 1,
        QuestionTier.themeContext => 2,
        QuestionTier.deepComprehension => 3,
      };
}

enum QuestionSourceKind {
  curated,
  lexiconGenerated,
  themeGenerated,
}

enum LearningSessionMode {
  dailyRll,
  freePractice,
  reviewMistakes,
}

final class QuestionOption {
  const QuestionOption({
    required this.id,
    required this.textTr,
  });

  final String id;
  final String textTr;
}

/// Copyright-clean question template referencing a canonical `passage_id`.
/// Verbatim passage text is loaded strictly at runtime from `corpus_pack.db`.
final class CuratedQuestionTemplate {
  const CuratedQuestionTemplate({
    required this.questionId,
    required this.passageId,
    required this.workId,
    required this.themeCode,
    required this.conceptKeys,
    required this.tier,
    required this.promptTr,
    required this.options,
    required this.correctOptionId,
    required this.explanationTr,
    this.difficulty = 2,
  });

  final String questionId;
  final PassageId passageId;
  final String workId;
  final String themeCode;
  final List<String> conceptKeys;
  final QuestionTier tier;
  final String promptTr;
  final List<QuestionOption> options;
  final String correctOptionId;
  final String explanationTr;
  final int difficulty;
}

/// Runtime-verified question paired with its SHA-256 verified verbatim [Passage].
final class LearningQuestion {
  const LearningQuestion({
    required this.questionId,
    required this.passage,
    required this.tier,
    required this.sourceKind,
    required this.themeCode,
    required this.conceptKeys,
    required this.promptTr,
    required this.options,
    required this.correctOptionId,
    required this.explanationTr,
    this.passageLexiconTerms = const <LexiconEntry>[],
  });

  final String questionId;
  final Passage passage;
  final QuestionTier tier;
  final QuestionSourceKind sourceKind;
  final String themeCode;
  final List<String> conceptKeys;
  final String promptTr;
  final List<QuestionOption> options;
  final String correctOptionId;
  final String explanationTr;
  final List<LexiconEntry> passageLexiconTerms;

  QuestionOption get correctOption {
    for (final opt in options) {
      if (opt.id == correctOptionId) return opt;
    }
    return options.first;
  }

  LearningQuestion copyWithOptions(List<QuestionOption> shuffled) {
    return LearningQuestion(
      questionId: questionId,
      passage: passage,
      tier: tier,
      sourceKind: sourceKind,
      themeCode: themeCode,
      conceptKeys: conceptKeys,
      promptTr: promptTr,
      options: shuffled,
      correctOptionId: correctOptionId,
      explanationTr: explanationTr,
      passageLexiconTerms: passageLexiconTerms,
    );
  }
}

/// Queue entry inside an active learning session (tracks intra-session RLL retries).
final class SessionQueueItem {
  const SessionQueueItem({
    required this.question,
    required this.isRetry,
    required this.retryCount,
  });

  final LearningQuestion question;
  final bool isRetry;
  final int retryCount;
}

/// Per-question SM-2/FSRS-inspired SRS state stored locally in `user_vault.db`.
final class QuestionProgress {
  const QuestionProgress({
    required this.questionId,
    required this.tier,
    required this.conceptKey,
    this.repetitions = 0,
    this.lapses = 0,
    this.easeFactor = 2.5,
    this.intervalDays = 0,
    this.masteryLevel = 0,
    required this.dueAtUtc,
    this.lastReviewedAtUtc,
    this.lastWasCorrect = false,
  });

  final String questionId;
  final QuestionTier tier;
  final String conceptKey;
  final int repetitions;
  final int lapses;
  final double easeFactor;
  final int intervalDays;
  final int masteryLevel;
  final DateTime dueAtUtc;
  final DateTime? lastReviewedAtUtc;
  final bool lastWasCorrect;

  bool isDue(DateTime nowUtc) => !dueAtUtc.isAfter(nowUtc);
  bool get isStruggling => lapses > 0 && !lastWasCorrect;
  bool get isMastered => masteryLevel >= 3 && lastWasCorrect;
}

/// Per-concept recursive mastery state connecting Tier 1 ↔ Tier 2 ↔ Tier 3.
final class ConceptMastery {
  const ConceptMastery({
    required this.conceptKey,
    required this.themeCode,
    this.tier1Mastered = false,
    this.tier2Mastered = false,
    this.tier3Mastered = false,
    this.needsRemediation = false,
    this.remediationTargetTier,
    required this.updatedAtUtc,
  });

  final String conceptKey;
  final String themeCode;
  final bool tier1Mastered;
  final bool tier2Mastered;
  final bool tier3Mastered;
  final bool needsRemediation;
  final QuestionTier? remediationTargetTier;
  final DateTime updatedAtUtc;
}

final class DailyActivityRecord {
  const DailyActivityRecord({
    required this.localDate,
    required this.questionsAnswered,
    required this.correctAnswers,
    required this.dailySessionCompleted,
  });

  /// Calendar date string in local timezone: `YYYY-MM-DD`.
  final String localDate;
  final int questionsAnswered;
  final int correctAnswers;
  final bool dailySessionCompleted;
}

final class StreakSnapshot {
  const StreakSnapshot({
    required this.currentStreak,
    required this.bestStreak,
    required this.completedToday,
    required this.todayQuestionsAnswered,
    required this.todayDailySessionDone,
    this.lastCompletedLocalDate,
    required this.totalSessionsCompleted,
    this.recentDays = const <DailyActivityRecord>[],
  });

  factory StreakSnapshot.empty() {
    return const StreakSnapshot(
      currentStreak: 0,
      bestStreak: 0,
      completedToday: false,
      todayQuestionsAnswered: 0,
      todayDailySessionDone: false,
      totalSessionsCompleted: 0,
    );
  }

  final int currentStreak;
  final int bestStreak;
  final bool completedToday;
  final int todayQuestionsAnswered;
  final bool todayDailySessionDone;
  final String? lastCompletedLocalDate;
  final int totalSessionsCompleted;
  final List<DailyActivityRecord> recentDays;

  StreakSnapshot copyWith({
    int? currentStreak,
    int? bestStreak,
    bool? completedToday,
    int? todayQuestionsAnswered,
    bool? todayDailySessionDone,
    String? lastCompletedLocalDate,
    int? totalSessionsCompleted,
    List<DailyActivityRecord>? recentDays,
  }) {
    return StreakSnapshot(
      currentStreak: currentStreak ?? this.currentStreak,
      bestStreak: bestStreak ?? this.bestStreak,
      completedToday: completedToday ?? this.completedToday,
      todayQuestionsAnswered:
          todayQuestionsAnswered ?? this.todayQuestionsAnswered,
      todayDailySessionDone:
          todayDailySessionDone ?? this.todayDailySessionDone,
      lastCompletedLocalDate:
          lastCompletedLocalDate ?? this.lastCompletedLocalDate,
      totalSessionsCompleted:
          totalSessionsCompleted ?? this.totalSessionsCompleted,
      recentDays: recentDays ?? this.recentDays,
    );
  }
}

final class NotificationSlot {
  const NotificationSlot({
    required this.slotId,
    required this.labelTr,
    required this.hour,
    required this.minute,
    required this.enabled,
    required this.titleTr,
    required this.bodyTemplateTr,
  });

  final String slotId;
  final String labelTr;
  final int hour;
  final int minute;
  final bool enabled;
  final String titleTr;
  final String bodyTemplateTr;

  String get formattedTime {
    final hh = hour.toString().padLeft(2, '0');
    final mm = minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  NotificationSlot copyWith({
    int? hour,
    int? minute,
    bool? enabled,
    String? titleTr,
    String? bodyTemplateTr,
  }) {
    return NotificationSlot(
      slotId: slotId,
      labelTr: labelTr,
      hour: hour ?? this.hour,
      minute: minute ?? this.minute,
      enabled: enabled ?? this.enabled,
      titleTr: titleTr ?? this.titleTr,
      bodyTemplateTr: bodyTemplateTr ?? this.bodyTemplateTr,
    );
  }
}

final class NotificationScheduleSettings {
  const NotificationScheduleSettings({
    required this.masterEnabled,
    required this.slots,
  });

  factory NotificationScheduleSettings.defaults() {
    return const NotificationScheduleSettings(
      masterEnabled: true,
      slots: <NotificationSlot>[
        NotificationSlot(
          slotId: 'morning',
          labelTr: 'Sabah',
          hour: 9,
          minute: 0,
          enabled: true,
          titleTr: 'Günün Külliyat Dersi Hazır',
          bodyTemplateTr:
              'Bugünkü 5 soruluk Risale-i Nur dersin seni bekliyor.',
        ),
        NotificationSlot(
          slotId: 'midday',
          labelTr: 'Öğle',
          hour: 14,
          minute: 0,
          enabled: true,
          titleTr: 'Kısa Bir Tefekkür Molası',
          bodyTemplateTr:
              'Sadece 3 dakikada bir pasajı okuyup anlamını pekiştirebilirsin.',
        ),
        NotificationSlot(
          slotId: 'evening',
          labelTr: 'Akşam (Seri Uyarısı)',
          hour: 20,
          minute: 30,
          enabled: true,
          titleTr: 'Günlük Serini Koru',
          bodyTemplateTr:
              'Gece yarısına kadar 5 soruluk dersi tamamlayarak serini devam ettir.',
        ),
      ],
    );
  }

  final bool masterEnabled;
  final List<NotificationSlot> slots;

  NotificationScheduleSettings copyWith({
    bool? masterEnabled,
    List<NotificationSlot>? slots,
  }) {
    return NotificationScheduleSettings(
      masterEnabled: masterEnabled ?? this.masterEnabled,
      slots: slots ?? this.slots,
    );
  }
}

final class AnswerOutcome {
  const AnswerOutcome({
    required this.question,
    required this.selectedOptionId,
    required this.isCorrect,
    required this.updatedProgress,
    required this.scheduledIntraSessionRetry,
    required this.triggeredSpiralRemediation,
    required this.nextReviewInDays,
    this.spiralConceptKey,
  });

  final LearningQuestion question;
  final String selectedOptionId;
  final bool isCorrect;
  final QuestionProgress updatedProgress;
  final bool scheduledIntraSessionRetry;
  final bool triggeredSpiralRemediation;
  final int nextReviewInDays;
  final String? spiralConceptKey;

  QuestionOption get selectedOption {
    for (final opt in question.options) {
      if (opt.id == selectedOptionId) return opt;
    }
    return question.options.first;
  }
}

final class SessionSummary {
  const SessionSummary({
    required this.mode,
    required this.totalAnswersSubmitted,
    required this.baseQuestionCount,
    required this.firstTryCorrectCount,
    required this.recoveredMistakesCount,
    required this.streakBefore,
    required this.streakAfter,
    required this.dailyGoalJustCompleted,
    required this.notificationsDeferredToTomorrow,
  });

  final LearningSessionMode mode;
  final int totalAnswersSubmitted;
  final int baseQuestionCount;
  final int firstTryCorrectCount;
  final int recoveredMistakesCount;
  final int streakBefore;
  final int streakAfter;
  final bool dailyGoalJustCompleted;
  final bool notificationsDeferredToTomorrow;

  double get accuracyRatio => baseQuestionCount == 0
      ? 0.0
      : (firstTryCorrectCount / baseQuestionCount).clamp(0.0, 1.0);
}

final class TierMasterySummary {
  const TierMasterySummary({
    required this.tier1Mastered,
    required this.tier1Total,
    required this.tier2Mastered,
    required this.tier2Total,
    required this.tier3Mastered,
    required this.tier3Total,
    required this.conceptsInRemediation,
  });

  final int tier1Mastered;
  final int tier1Total;
  final int tier2Mastered;
  final int tier2Total;
  final int tier3Mastered;
  final int tier3Total;
  final int conceptsInRemediation;
}

final class LearningDashboardData {
  const LearningDashboardData({
    required this.streak,
    required this.dueCount,
    required this.strugglingCount,
    required this.masteredCount,
    required this.totalPoolCount,
    required this.tierSummary,
    required this.availableWorks,
    required this.notificationSettings,
  });

  final StreakSnapshot streak;
  final int dueCount;
  final int strugglingCount;
  final int masteredCount;
  final int totalPoolCount;
  final TierMasterySummary tierSummary;
  final List<WorkSummary> availableWorks;
  final NotificationScheduleSettings notificationSettings;
}
