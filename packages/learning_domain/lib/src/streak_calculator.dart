import 'dart:math';

import 'entities.dart';

/// Strict local calendar date (`YYYY-MM-DD`) streak calculator.
/// Uses local calendar dates `DateTime(y, m, d)` so DST transitions (23h/25h days)
/// never cause false streak resets or double increments.
final class StreakCalculator {
  const StreakCalculator();

  String formatLocalDate(DateTime local) {
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  DateTime _dayStart(DateTime local) =>
      DateTime(local.year, local.month, local.day);

  /// Re-evaluates whether the stored streak is still alive as of [nowLocal].
  /// Missing 1 or more full local calendar days resets `currentStreak` strictly to `0`
  /// while preserving `bestStreak` and historical records.
  StreakSnapshot evaluateCurrentStreak(
    StreakSnapshot stored,
    DateTime nowLocal, {
    List<DailyActivityRecord>? recentActivity,
  }) {
    final todayDate = _dayStart(nowLocal);
    final todayKey = formatLocalDate(todayDate);
    final yesterdayKey = formatLocalDate(
      DateTime(todayDate.year, todayDate.month, todayDate.day - 1),
    );

    final lastKey = stored.lastCompletedLocalDate;
    final completedToday = lastKey == todayKey;
    final isAlive = lastKey == todayKey || lastKey == yesterdayKey;
    final effectiveStreak = isAlive ? stored.currentStreak : 0;

    final activity = recentActivity ?? stored.recentDays;
    final strip = buildRecentDaysStrip(activity, nowLocal, days: 7);
    final todayRecord = strip.isNotEmpty ? strip.last : null;

    return StreakSnapshot(
      currentStreak: effectiveStreak,
      bestStreak: max(stored.bestStreak, effectiveStreak),
      completedToday: completedToday,
      todayQuestionsAnswered: todayRecord?.questionsAnswered ??
          (completedToday ? stored.todayQuestionsAnswered : 0),
      todayDailySessionDone:
          completedToday || (todayRecord?.dailySessionCompleted ?? false),
      lastCompletedLocalDate: stored.lastCompletedLocalDate,
      totalSessionsCompleted: stored.totalSessionsCompleted,
      recentDays: strip,
    );
  }

  /// Applies completion of a daily 5-question RLL session on [nowLocal].
  /// Idempotent if already completed today (does not double-increment streak).
  ({
    StreakSnapshot updatedStreak,
    DailyActivityRecord todayRecord,
    bool streakIncremented,
  }) recordDailySessionCompletion({
    required StreakSnapshot stored,
    required DateTime nowLocal,
    required int sessionQuestionsAnswered,
    required int sessionCorrectAnswers,
    List<DailyActivityRecord> recentActivity = const <DailyActivityRecord>[],
  }) {
    final evaluated = evaluateCurrentStreak(
      stored,
      nowLocal,
      recentActivity: recentActivity,
    );
    final todayDate = _dayStart(nowLocal);
    final todayKey = formatLocalDate(todayDate);
    final yesterdayKey = formatLocalDate(
      DateTime(todayDate.year, todayDate.month, todayDate.day - 1),
    );

    DailyActivityRecord? existingToday;
    for (final rec in recentActivity) {
      if (rec.localDate == todayKey) {
        existingToday = rec;
        break;
      }
    }

    final todayRecord = DailyActivityRecord(
      localDate: todayKey,
      questionsAnswered:
          (existingToday?.questionsAnswered ?? 0) + sessionQuestionsAnswered,
      correctAnswers:
          (existingToday?.correctAnswers ?? 0) + sessionCorrectAnswers,
      dailySessionCompleted: true,
    );

    final alreadyDoneToday = evaluated.completedToday;
    final int nextStreak;
    final bool incremented;
    if (alreadyDoneToday) {
      nextStreak = evaluated.currentStreak;
      incremented = false;
    } else if (stored.lastCompletedLocalDate == yesterdayKey) {
      nextStreak = evaluated.currentStreak + 1;
      incremented = true;
    } else {
      nextStreak = 1;
      incremented = true;
    }

    final nextBest = max(evaluated.bestStreak, nextStreak);
    final mergedActivity = <DailyActivityRecord>[
      for (final rec in recentActivity)
        if (rec.localDate != todayKey) rec,
      todayRecord,
    ];
    final strip = buildRecentDaysStrip(mergedActivity, nowLocal, days: 7);

    final updated = StreakSnapshot(
      currentStreak: nextStreak,
      bestStreak: nextBest,
      completedToday: true,
      todayQuestionsAnswered: todayRecord.questionsAnswered,
      todayDailySessionDone: true,
      lastCompletedLocalDate: todayKey,
      totalSessionsCompleted: evaluated.totalSessionsCompleted + 1,
      recentDays: strip,
    );

    return (
      updatedStreak: updated,
      todayRecord: todayRecord,
      streakIncremented: incremented,
    );
  }

  /// Builds an ordered list of exactly [days] consecutive local calendar days
  /// ending at [nowLocal], filling missing dates with zero-activity entries.
  List<DailyActivityRecord> buildRecentDaysStrip(
    List<DailyActivityRecord> records,
    DateTime nowLocal, {
    int days = 7,
  }) {
    final byDate = <String, DailyActivityRecord>{
      for (final rec in records) rec.localDate: rec,
    };
    final today = _dayStart(nowLocal);
    final result = <DailyActivityRecord>[];
    for (var offset = days - 1; offset >= 0; offset--) {
      final date = DateTime(today.year, today.month, today.day - offset);
      final key = formatLocalDate(date);
      result.add(
        byDate[key] ??
            DailyActivityRecord(
              localDate: key,
              questionsAnswered: 0,
              correctAnswers: 0,
              dailySessionCompleted: false,
            ),
      );
    }
    return result;
  }
}
