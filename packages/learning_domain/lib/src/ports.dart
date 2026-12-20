import 'package:core_domain/core_domain.dart';

import 'entities.dart';

/// Deterministic local/UTC clock abstraction for strict streak & SRS testing.
abstract interface class ClockPort {
  DateTime nowLocal();
  DateTime nowUtc();
  String formatLocalDate(DateTime local);
}

/// Read-only port supplying copyright-clean curated question templates.
abstract interface class CuratedQuestionBankPort {
  Future<Result<List<CuratedQuestionTemplate>, DomainFailure>> loadTemplates();
}

/// Local persistence port backed by isolated `user_vault.db`.
abstract interface class LearningProgressPort {
  Future<Result<List<QuestionProgress>, DomainFailure>> listAllProgress();

  Future<Result<Map<String, QuestionProgress>, DomainFailure>>
      getProgressForQuestions(List<String> questionIds);

  Future<Result<void, DomainFailure>> upsertProgress(QuestionProgress progress);

  Future<Result<List<ConceptMastery>, DomainFailure>> listConceptMastery();

  Future<Result<void, DomainFailure>> upsertConceptMastery(
    ConceptMastery mastery,
  );

  Future<Result<StreakSnapshot, DomainFailure>> loadStreakState();

  Future<Result<void, DomainFailure>> saveStreakAndActivity({
    required StreakSnapshot streak,
    required DailyActivityRecord todayRecord,
    required DateTime updatedAtUtc,
  });

  Future<Result<List<DailyActivityRecord>, DomainFailure>> loadRecentActivity({
    int days = 30,
  });

  Future<Result<void, DomainFailure>> recordAnswerEvent({
    required String eventId,
    required String questionId,
    required PassageId passageId,
    required QuestionTier tier,
    required bool isCorrect,
    required DateTime answeredAtUtc,
    required String localDate,
  });

  Future<Result<NotificationScheduleSettings, DomainFailure>>
      loadNotificationSettings();

  Future<Result<void, DomainFailure>> saveNotificationSettings(
    NotificationScheduleSettings settings, {
    required DateTime updatedAtUtc,
  });
}

/// Platform-agnostic local notification scheduler (zero server dependency).
abstract interface class LocalNotificationSchedulerPort {
  Future<bool> requestPermission();

  /// Replaces the rolling [horizonDays]-day schedule for enabled slots.
  /// When `streak.completedToday` is true, remaining slots for today are skipped
  /// and scheduling resumes from tomorrow morning.
  Future<void> syncRollingSchedule({
    required NotificationScheduleSettings settings,
    required StreakSnapshot streak,
    required DateTime nowLocal,
    int horizonDays = 14,
  });

  Future<void> cancelAll();
}
