import 'dart:io';

import 'package:core_domain/core_domain.dart';
import 'package:learning_data/learning_data.dart';
import 'package:learning_domain/learning_domain.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:vault_data/vault_data.dart';
import 'package:vault_domain/vault_domain.dart';

void main() {
  test('SqliteLearningProgressRepository persists progress, mastery, streak & notification prefs', () async {
    final repo = SqliteLearningProgressRepository.inMemory();
    final now = DateTime.utc(2026, 12, 20, 11, 0);

    await repo.upsertProgress(
      QuestionProgress(
        questionId: 'CUR-SYN-001',
        tier: QuestionTier.deepComprehension,
        conceptKey: 'yes',
        repetitions: 2,
        intervalDays: 3,
        masteryLevel: 2,
        dueAtUtc: now.add(const Duration(days: 3)),
        lastReviewedAtUtc: now,
        lastWasCorrect: true,
      ),
    );
    final loadedProgress =
        (await repo.listAllProgress()).fold(onSuccess: (l) => l, onFailure: (_) => <QuestionProgress>[]);
    expect(loadedProgress.length, 1);
    expect(loadedProgress.first.intervalDays, 3);
    expect(loadedProgress.first.lastWasCorrect, isTrue);

    await repo.upsertConceptMastery(
      ConceptMastery(
        conceptKey: 'yes',
        themeCode: 'umutsuzluk_basarisizlik',
        tier1Mastered: true,
        needsRemediation: true,
        remediationTargetTier: QuestionTier.themeContext,
        updatedAtUtc: now,
      ),
    );
    final mastery =
        (await repo.listConceptMastery()).fold(onSuccess: (l) => l, onFailure: (_) => <ConceptMastery>[]);
    expect(mastery.single.needsRemediation, isTrue);
    expect(mastery.single.remediationTargetTier, QuestionTier.themeContext);

    await repo.saveStreakAndActivity(
      streak: const StreakSnapshot(
        currentStreak: 5,
        bestStreak: 9,
        completedToday: true,
        todayQuestionsAnswered: 5,
        todayDailySessionDone: true,
        lastCompletedLocalDate: '2026-12-20',
        totalSessionsCompleted: 12,
      ),
      todayRecord: const DailyActivityRecord(
        localDate: '2026-12-20',
        questionsAnswered: 5,
        correctAnswers: 4,
        dailySessionCompleted: true,
      ),
      updatedAtUtc: now,
    );
    final streak =
        (await repo.loadStreakState()).fold(onSuccess: (s) => s, onFailure: (_) => StreakSnapshot.empty());
    expect(streak.currentStreak, 5);
    expect(streak.bestStreak, 9);
    expect(streak.lastCompletedLocalDate, '2026-12-20');

    final customSettings = NotificationScheduleSettings(
      masterEnabled: true,
      slots: NotificationScheduleSettings.defaults()
          .slots
          .map((s) => s.slotId == 'morning' ? s.copyWith(hour: 8, minute: 30) : s)
          .toList(),
    );
    await repo.saveNotificationSettings(customSettings, updatedAtUtc: now);
    final loadedSettings = (await repo.loadNotificationSettings()).fold(
      onSuccess: (s) => s,
      onFailure: (_) => NotificationScheduleSettings.defaults(),
    );
    expect(loadedSettings.slots.first.formattedTime, '08:30');
    repo.close();
  });

  test('coexists safely inside shared user_vault.db file alongside SqlitePersonalVaultRepository', () async {
    final tmpDir = Directory.systemTemp.createTempSync('nurai_learning_vault_');
    final dbPath = '${tmpDir.path}${Platform.pathSeparator}user_vault.db';
    try {
      final vault = SqlitePersonalVaultRepository.openFile(dbPath);
      final learning = SqliteLearningProgressRepository.openFile(dbPath);

      await vault.saveBookmark(
        UserBookmark(
          bookmarkId: 'BM-1',
          passageId: PassageId('SYN-TR-YEIS-001'),
          editionId: 'ED-1',
          createdAtUtc: DateTime.utc(2026, 12, 20),
        ),
      );
      await learning.recordAnswerEvent(
        eventId: 'EVT-1',
        questionId: 'CUR-SYN-001',
        passageId: PassageId('SYN-TR-YEIS-001'),
        tier: QuestionTier.deepComprehension,
        isCorrect: true,
        answeredAtUtc: DateTime.utc(2026, 12, 20),
        localDate: '2026-12-20',
      );

      final bms = (await vault.listBookmarks()).fold(onSuccess: (b) => b, onFailure: (_) => <UserBookmark>[]);
      final act = (await learning.loadRecentActivity()).fold(onSuccess: (a) => a, onFailure: (_) => <DailyActivityRecord>[]);
      expect(bms.length, 1);
      expect(act.single.questionsAnswered, 1);

      vault.close();
      learning.close();
    } finally {
      tmpDir.deleteSync(recursive: true);
    }
  });

  test('curated_questions_tr.json passes strict schema validation and real DB passage_id check when present', () async {
    final assetFile = _findRepoFile('apps/mobile_app/assets/learning/curated_questions_tr.json');
    expect(assetFile.existsSync(), isTrue);

    final bank = JsonCuratedQuestionBank.fromJsonString(assetFile.readAsStringSync());
    final res = await bank.loadTemplates();
    final templates = res.fold(
      onSuccess: (items) => items,
      onFailure: (f) => fail(f.message),
    );
    expect(templates.length, greaterThanOrEqualTo(110));

    final seenQuestionIds = <String>{};
    final seenPassageIds = <String>{};
    for (final t in templates) {
      expect(seenQuestionIds.add(t.questionId), isTrue,
          reason: 'Duplicate question_id: ${t.questionId}');
      expect(seenPassageIds.add(t.passageId.value), isTrue,
          reason: 'Duplicate passage_id: ${t.passageId.value}');
      expect(t.options.length, 4, reason: t.questionId);
      expect(t.options.map((o) => o.id).toSet().length, 4, reason: t.questionId);
      expect(t.options.map((o) => o.textTr.trim()).toSet().length, 4,
          reason: 'Duplicate option text in ${t.questionId}');
      expect(t.options.any((o) => o.id == t.correctOptionId), isTrue,
          reason: t.questionId);
      expect(t.conceptKeys, isNotEmpty, reason: t.questionId);
      expect(t.explanationTr.trim().length, greaterThanOrEqualTo(25),
          reason: t.questionId);
    }

    final devDbFile =
        _findRepoFile('services/corpus-packager/out/dev-tr-ar-en-v1.db');
    if (devDbFile.existsSync()) {
      final db = sqlite3.open(devDbFile.path, mode: OpenMode.readOnly);
      try {
        final validThemes = db
            .select('SELECT theme_code FROM situation_themes')
            .map((r) => r['theme_code'] as String)
            .toSet();
        final seenHashes = <String, String>{};
        final errors = <String>[];

        for (final t in templates) {
          if (!validThemes.contains(t.themeCode)) {
            errors.add('Invalid theme_code: ${t.questionId} -> ${t.themeCode}');
          }
          if (t.passageId.value.startsWith('SYN-')) continue;
          final rows = db.select(
            'SELECT work_id, sha256_utf8 FROM passages WHERE passage_id = ? LIMIT 1',
            <Object?>[t.passageId.value],
          );
          if (rows.isEmpty) {
            errors.add('Missing passage_id: ${t.questionId} -> ${t.passageId.value}');
            continue;
          }
          final dbWorkId = rows.first['work_id'] as String;
          final dbHash = rows.first['sha256_utf8'] as String;
          if (dbWorkId != t.workId) {
            errors.add('work_id mismatch: ${t.questionId} (${t.workId} != $dbWorkId)');
          }
          final prev = seenHashes[dbHash];
          if (prev != null) {
            errors.add('Duplicate sha256_utf8: ${t.questionId} == $prev');
          } else {
            seenHashes[dbHash] = t.questionId;
          }
        }
        expect(errors, isEmpty, reason: errors.join('\n'));
      } finally {
        db.dispose();
      }
    }
  });
}

File _findRepoFile(String relativePath) {
  var dir = Directory.current;
  for (var i = 0; i < 5; i++) {
    final candidate = File('${dir.path}${Platform.pathSeparator}$relativePath');
    if (candidate.existsSync()) return candidate;
    dir = dir.parent;
  }
  return File(relativePath);
}
