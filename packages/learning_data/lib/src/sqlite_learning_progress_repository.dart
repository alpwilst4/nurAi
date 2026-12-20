import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:learning_domain/learning_domain.dart';
import 'package:sqlite3/sqlite3.dart';

/// Isolated local SQLite persistence for RLL learning progress, streaks, and
/// notification preferences. Shares `user_vault.db` safely (WAL + busy timeout)
/// so atomic `corpus_pack.db` updates never erase user learning history.
final class SqliteLearningProgressRepository implements LearningProgressPort {
  SqliteLearningProgressRepository._(this._db) {
    _initializeSchema();
  }

  factory SqliteLearningProgressRepository.openFile(String path) {
    final db = sqlite3.open(path);
    db.execute('PRAGMA busy_timeout = 5000;');
    db.execute('PRAGMA journal_mode = WAL;');
    return SqliteLearningProgressRepository._(db);
  }

  factory SqliteLearningProgressRepository.inMemory() {
    return SqliteLearningProgressRepository._(sqlite3.openInMemory());
  }

  final Database _db;

  void close() => _db.dispose();

  void _initializeSchema() {
    _db.execute('''
      PRAGMA foreign_keys = ON;
      CREATE TABLE IF NOT EXISTS learning_card_progress (
        question_id TEXT PRIMARY KEY,
        tier TEXT NOT NULL,
        concept_key TEXT NOT NULL,
        repetitions INTEGER NOT NULL DEFAULT 0,
        lapses INTEGER NOT NULL DEFAULT 0,
        ease_factor REAL NOT NULL DEFAULT 2.5,
        interval_days INTEGER NOT NULL DEFAULT 0,
        mastery_level INTEGER NOT NULL DEFAULT 0,
        due_at_utc TEXT NOT NULL,
        last_reviewed_at_utc TEXT,
        last_was_correct INTEGER NOT NULL DEFAULT 0 CHECK (last_was_correct IN (0, 1))
      ) STRICT;

      CREATE TABLE IF NOT EXISTS learning_concept_mastery (
        concept_key TEXT PRIMARY KEY,
        theme_code TEXT NOT NULL,
        tier1_mastered INTEGER NOT NULL DEFAULT 0 CHECK (tier1_mastered IN (0, 1)),
        tier2_mastered INTEGER NOT NULL DEFAULT 0 CHECK (tier2_mastered IN (0, 1)),
        tier3_mastered INTEGER NOT NULL DEFAULT 0 CHECK (tier3_mastered IN (0, 1)),
        needs_remediation INTEGER NOT NULL DEFAULT 0 CHECK (needs_remediation IN (0, 1)),
        remediation_target_tier TEXT,
        updated_at_utc TEXT NOT NULL
      ) STRICT;

      CREATE TABLE IF NOT EXISTS learning_streak_state (
        singleton_id INTEGER PRIMARY KEY CHECK (singleton_id = 1),
        current_streak INTEGER NOT NULL DEFAULT 0,
        best_streak INTEGER NOT NULL DEFAULT 0,
        last_completed_local_date TEXT,
        total_sessions_completed INTEGER NOT NULL DEFAULT 0,
        updated_at_utc TEXT NOT NULL
      ) STRICT;

      CREATE TABLE IF NOT EXISTS learning_daily_activity (
        local_date TEXT PRIMARY KEY,
        questions_answered INTEGER NOT NULL DEFAULT 0,
        correct_answers INTEGER NOT NULL DEFAULT 0,
        daily_session_completed INTEGER NOT NULL DEFAULT 0 CHECK (daily_session_completed IN (0, 1)),
        updated_at_utc TEXT NOT NULL
      ) STRICT;

      CREATE TABLE IF NOT EXISTS learning_notification_prefs (
        singleton_id INTEGER PRIMARY KEY CHECK (singleton_id = 1),
        master_enabled INTEGER NOT NULL DEFAULT 1 CHECK (master_enabled IN (0, 1)),
        slots_json TEXT NOT NULL,
        updated_at_utc TEXT NOT NULL
      ) STRICT;

      CREATE TABLE IF NOT EXISTS learning_answer_log (
        event_id TEXT PRIMARY KEY,
        question_id TEXT NOT NULL,
        passage_id TEXT NOT NULL,
        tier TEXT NOT NULL,
        is_correct INTEGER NOT NULL CHECK (is_correct IN (0, 1)),
        answered_at_utc TEXT NOT NULL
      ) STRICT;

      CREATE INDEX IF NOT EXISTS idx_learning_progress_due
        ON learning_card_progress(due_at_utc);
      CREATE INDEX IF NOT EXISTS idx_learning_progress_concept
        ON learning_card_progress(concept_key);
    ''');
  }

  @override
  Future<Result<List<QuestionProgress>, DomainFailure>>
      listAllProgress() async {
    try {
      final rows = _db.select('SELECT * FROM learning_card_progress');
      return Success<List<QuestionProgress>, DomainFailure>(
        rows.map(_mapProgress).toList(growable: false),
      );
    } catch (e) {
      return FailureResult<List<QuestionProgress>, DomainFailure>(
        CorpusNotFoundFailure('Failed to read learning progress: $e'),
      );
    }
  }

  @override
  Future<Result<Map<String, QuestionProgress>, DomainFailure>>
      getProgressForQuestions(List<String> questionIds) async {
    if (questionIds.isEmpty) {
      return const Success<Map<String, QuestionProgress>, DomainFailure>(
        <String, QuestionProgress>{},
      );
    }
    try {
      final placeholders =
          List<String>.filled(questionIds.length, '?').join(',');
      final rows = _db.select(
        'SELECT * FROM learning_card_progress WHERE question_id IN ($placeholders)',
        questionIds,
      );
      final map = <String, QuestionProgress>{
        for (final row in rows)
          (row['question_id'] as String): _mapProgress(row),
      };
      return Success<Map<String, QuestionProgress>, DomainFailure>(map);
    } catch (e) {
      return FailureResult<Map<String, QuestionProgress>, DomainFailure>(
        CorpusNotFoundFailure('Failed to query question progress: $e'),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> upsertProgress(
    QuestionProgress progress,
  ) async {
    try {
      _db.execute(
        '''
        INSERT INTO learning_card_progress(
          question_id, tier, concept_key, repetitions, lapses,
          ease_factor, interval_days, mastery_level,
          due_at_utc, last_reviewed_at_utc, last_was_correct
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(question_id) DO UPDATE SET
          tier = excluded.tier,
          concept_key = excluded.concept_key,
          repetitions = excluded.repetitions,
          lapses = excluded.lapses,
          ease_factor = excluded.ease_factor,
          interval_days = excluded.interval_days,
          mastery_level = excluded.mastery_level,
          due_at_utc = excluded.due_at_utc,
          last_reviewed_at_utc = excluded.last_reviewed_at_utc,
          last_was_correct = excluded.last_was_correct
        ''',
        <Object?>[
          progress.questionId,
          progress.tier.name,
          progress.conceptKey,
          progress.repetitions,
          progress.lapses,
          progress.easeFactor,
          progress.intervalDays,
          progress.masteryLevel,
          progress.dueAtUtc.toUtc().toIso8601String(),
          progress.lastReviewedAtUtc?.toUtc().toIso8601String(),
          progress.lastWasCorrect ? 1 : 0,
        ],
      );
      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to upsert learning progress: $e'),
      );
    }
  }

  @override
  Future<Result<List<ConceptMastery>, DomainFailure>>
      listConceptMastery() async {
    try {
      final rows = _db.select('SELECT * FROM learning_concept_mastery');
      return Success<List<ConceptMastery>, DomainFailure>(
        rows.map(_mapConceptMastery).toList(growable: false),
      );
    } catch (e) {
      return FailureResult<List<ConceptMastery>, DomainFailure>(
        CorpusNotFoundFailure('Failed to read concept mastery: $e'),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> upsertConceptMastery(
    ConceptMastery mastery,
  ) async {
    try {
      _db.execute(
        '''
        INSERT INTO learning_concept_mastery(
          concept_key, theme_code, tier1_mastered, tier2_mastered,
          tier3_mastered, needs_remediation, remediation_target_tier,
          updated_at_utc
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(concept_key) DO UPDATE SET
          theme_code = excluded.theme_code,
          tier1_mastered = excluded.tier1_mastered,
          tier2_mastered = excluded.tier2_mastered,
          tier3_mastered = excluded.tier3_mastered,
          needs_remediation = excluded.needs_remediation,
          remediation_target_tier = excluded.remediation_target_tier,
          updated_at_utc = excluded.updated_at_utc
        ''',
        <Object?>[
          mastery.conceptKey,
          mastery.themeCode,
          mastery.tier1Mastered ? 1 : 0,
          mastery.tier2Mastered ? 1 : 0,
          mastery.tier3Mastered ? 1 : 0,
          mastery.needsRemediation ? 1 : 0,
          mastery.remediationTargetTier?.name,
          mastery.updatedAtUtc.toUtc().toIso8601String(),
        ],
      );
      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to upsert concept mastery: $e'),
      );
    }
  }

  @override
  Future<Result<StreakSnapshot, DomainFailure>> loadStreakState() async {
    try {
      final rows = _db.select(
        'SELECT * FROM learning_streak_state WHERE singleton_id = 1 LIMIT 1',
      );
      if (rows.isEmpty) {
        return Success<StreakSnapshot, DomainFailure>(StreakSnapshot.empty());
      }
      final row = rows.first;
      return Success<StreakSnapshot, DomainFailure>(
        StreakSnapshot(
          currentStreak: (row['current_streak'] as num).toInt(),
          bestStreak: (row['best_streak'] as num).toInt(),
          completedToday: false,
          todayQuestionsAnswered: 0,
          todayDailySessionDone: false,
          lastCompletedLocalDate: row['last_completed_local_date'] as String?,
          totalSessionsCompleted:
              (row['total_sessions_completed'] as num).toInt(),
        ),
      );
    } catch (e) {
      return FailureResult<StreakSnapshot, DomainFailure>(
        CorpusNotFoundFailure('Failed to read streak state: $e'),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> saveStreakAndActivity({
    required StreakSnapshot streak,
    required DailyActivityRecord todayRecord,
    required DateTime updatedAtUtc,
  }) async {
    try {
      final iso = updatedAtUtc.toUtc().toIso8601String();
      _db.execute('BEGIN');
      try {
        _db.execute(
          '''
          INSERT INTO learning_streak_state(
            singleton_id, current_streak, best_streak,
            last_completed_local_date, total_sessions_completed, updated_at_utc
          ) VALUES (1, ?, ?, ?, ?, ?)
          ON CONFLICT(singleton_id) DO UPDATE SET
            current_streak = excluded.current_streak,
            best_streak = excluded.best_streak,
            last_completed_local_date = excluded.last_completed_local_date,
            total_sessions_completed = excluded.total_sessions_completed,
            updated_at_utc = excluded.updated_at_utc
          ''',
          <Object?>[
            streak.currentStreak,
            streak.bestStreak,
            streak.lastCompletedLocalDate,
            streak.totalSessionsCompleted,
            iso,
          ],
        );
        _db.execute(
          '''
          INSERT INTO learning_daily_activity(
            local_date, questions_answered, correct_answers,
            daily_session_completed, updated_at_utc
          ) VALUES (?, ?, ?, ?, ?)
          ON CONFLICT(local_date) DO UPDATE SET
            questions_answered = excluded.questions_answered,
            correct_answers = excluded.correct_answers,
            daily_session_completed = excluded.daily_session_completed,
            updated_at_utc = excluded.updated_at_utc
          ''',
          <Object?>[
            todayRecord.localDate,
            todayRecord.questionsAnswered,
            todayRecord.correctAnswers,
            todayRecord.dailySessionCompleted ? 1 : 0,
            iso,
          ],
        );
        _db.execute('COMMIT');
      } catch (_) {
        _db.execute('ROLLBACK');
        rethrow;
      }
      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to save streak state: $e'),
      );
    }
  }

  @override
  Future<Result<List<DailyActivityRecord>, DomainFailure>> loadRecentActivity({
    int days = 30,
  }) async {
    try {
      final rows = _db.select(
        '''
        SELECT local_date, questions_answered, correct_answers, daily_session_completed
        FROM learning_daily_activity
        ORDER BY local_date DESC
        LIMIT ?
        ''',
        <Object?>[days],
      );
      final list = rows
          .map(
            (row) => DailyActivityRecord(
              localDate: row['local_date'] as String,
              questionsAnswered: (row['questions_answered'] as num).toInt(),
              correctAnswers: (row['correct_answers'] as num).toInt(),
              dailySessionCompleted:
                  (row['daily_session_completed'] as num).toInt() == 1,
            ),
          )
          .toList(growable: false);
      return Success<List<DailyActivityRecord>, DomainFailure>(list);
    } catch (e) {
      return FailureResult<List<DailyActivityRecord>, DomainFailure>(
        CorpusNotFoundFailure('Failed to read daily activity: $e'),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> recordAnswerEvent({
    required String eventId,
    required String questionId,
    required PassageId passageId,
    required QuestionTier tier,
    required bool isCorrect,
    required DateTime answeredAtUtc,
    required String localDate,
  }) async {
    try {
      final iso = answeredAtUtc.toUtc().toIso8601String();
      _db.execute(
        '''
        INSERT OR IGNORE INTO learning_answer_log(
          event_id, question_id, passage_id, tier, is_correct, answered_at_utc
        ) VALUES (?, ?, ?, ?, ?, ?)
        ''',
        <Object?>[
          eventId,
          questionId,
          passageId.value,
          tier.name,
          isCorrect ? 1 : 0,
          iso,
        ],
      );
      _db.execute(
        '''
        INSERT INTO learning_daily_activity(
          local_date, questions_answered, correct_answers,
          daily_session_completed, updated_at_utc
        ) VALUES (?, 1, ?, 0, ?)
        ON CONFLICT(local_date) DO UPDATE SET
          questions_answered = questions_answered + 1,
          correct_answers = correct_answers + excluded.correct_answers,
          updated_at_utc = excluded.updated_at_utc
        ''',
        <Object?>[localDate, isCorrect ? 1 : 0, iso],
      );
      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to record answer event: $e'),
      );
    }
  }

  @override
  Future<Result<NotificationScheduleSettings, DomainFailure>>
      loadNotificationSettings() async {
    try {
      final rows = _db.select(
        'SELECT * FROM learning_notification_prefs WHERE singleton_id = 1 LIMIT 1',
      );
      if (rows.isEmpty) {
        return Success<NotificationScheduleSettings, DomainFailure>(
          NotificationScheduleSettings.defaults(),
        );
      }
      final row = rows.first;
      final masterEnabled = (row['master_enabled'] as num).toInt() == 1;
      final decoded = jsonDecode(row['slots_json'] as String) as List<dynamic>;
      final defaults = NotificationScheduleSettings.defaults().slots;
      final slots = <NotificationSlot>[];
      for (final item in decoded) {
        if (item is! Map<String, dynamic>) continue;
        final slotId = item['slot_id'] as String? ?? '';
        final fallback = defaults.firstWhere(
          (d) => d.slotId == slotId,
          orElse: () => defaults.first,
        );
        slots.add(
          NotificationSlot(
            slotId: slotId.isEmpty ? fallback.slotId : slotId,
            labelTr: (item['label_tr'] as String?) ?? fallback.labelTr,
            hour: ((item['hour'] as num?)?.toInt() ?? fallback.hour).clamp(0, 23),
            minute: ((item['minute'] as num?)?.toInt() ?? fallback.minute)
                .clamp(0, 59),
            enabled: item['enabled'] as bool? ?? fallback.enabled,
            titleTr: (item['title_tr'] as String?) ?? fallback.titleTr,
            bodyTemplateTr:
                (item['body_template_tr'] as String?) ?? fallback.bodyTemplateTr,
          ),
        );
      }
      return Success<NotificationScheduleSettings, DomainFailure>(
        NotificationScheduleSettings(
          masterEnabled: masterEnabled,
          slots: slots.isNotEmpty ? slots : defaults,
        ),
      );
    } catch (_) {
      return Success<NotificationScheduleSettings, DomainFailure>(
        NotificationScheduleSettings.defaults(),
      );
    }
  }

  @override
  Future<Result<void, DomainFailure>> saveNotificationSettings(
    NotificationScheduleSettings settings, {
    required DateTime updatedAtUtc,
  }) async {
    try {
      final slotsJson = jsonEncode(<Map<String, Object?>>[
        for (final slot in settings.slots)
          <String, Object?>{
            'slot_id': slot.slotId,
            'label_tr': slot.labelTr,
            'hour': slot.hour,
            'minute': slot.minute,
            'enabled': slot.enabled,
            'title_tr': slot.titleTr,
            'body_template_tr': slot.bodyTemplateTr,
          },
      ]);
      _db.execute(
        '''
        INSERT INTO learning_notification_prefs(
          singleton_id, master_enabled, slots_json, updated_at_utc
        ) VALUES (1, ?, ?, ?)
        ON CONFLICT(singleton_id) DO UPDATE SET
          master_enabled = excluded.master_enabled,
          slots_json = excluded.slots_json,
          updated_at_utc = excluded.updated_at_utc
        ''',
        <Object?>[
          settings.masterEnabled ? 1 : 0,
          slotsJson,
          updatedAtUtc.toUtc().toIso8601String(),
        ],
      );
      return const Success<void, DomainFailure>(null);
    } catch (e) {
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Failed to save notification prefs: $e'),
      );
    }
  }

  QuestionProgress _mapProgress(Row row) {
    final lastReviewedRaw = row['last_reviewed_at_utc'] as String?;
    return QuestionProgress(
      questionId: row['question_id'] as String,
      tier: _parseTier(row['tier'] as String?),
      conceptKey: row['concept_key'] as String,
      repetitions: (row['repetitions'] as num).toInt(),
      lapses: (row['lapses'] as num).toInt(),
      easeFactor: (row['ease_factor'] as num).toDouble(),
      intervalDays: (row['interval_days'] as num).toInt(),
      masteryLevel: (row['mastery_level'] as num).toInt(),
      dueAtUtc: DateTime.parse(row['due_at_utc'] as String),
      lastReviewedAtUtc:
          lastReviewedRaw == null ? null : DateTime.parse(lastReviewedRaw),
      lastWasCorrect: (row['last_was_correct'] as num).toInt() == 1,
    );
  }

  ConceptMastery _mapConceptMastery(Row row) {
    final targetRaw = row['remediation_target_tier'] as String?;
    return ConceptMastery(
      conceptKey: row['concept_key'] as String,
      themeCode: row['theme_code'] as String,
      tier1Mastered: (row['tier1_mastered'] as num).toInt() == 1,
      tier2Mastered: (row['tier2_mastered'] as num).toInt() == 1,
      tier3Mastered: (row['tier3_mastered'] as num).toInt() == 1,
      needsRemediation: (row['needs_remediation'] as num).toInt() == 1,
      remediationTargetTier: targetRaw == null ? null : _parseTier(targetRaw),
      updatedAtUtc: DateTime.parse(row['updated_at_utc'] as String),
    );
  }

  static QuestionTier _parseTier(String? raw) {
    return switch (raw) {
      'lexicalAnchor' => QuestionTier.lexicalAnchor,
      'themeContext' => QuestionTier.themeContext,
      _ => QuestionTier.deepComprehension,
    };
  }
}
