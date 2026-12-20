import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:learning_domain/learning_domain.dart';
import 'package:test/test.dart';

final class _FakeClock implements ClockPort {
  _FakeClock(this.currentLocal);

  DateTime currentLocal;

  @override
  DateTime nowLocal() => currentLocal;

  @override
  DateTime nowUtc() => currentLocal.toUtc();

  @override
  String formatLocalDate(DateTime local) {
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }
}

final class _FakeNotificationScheduler
    implements LocalNotificationSchedulerPort {
  bool? lastCompletedToday;
  int syncCount = 0;
  int cancelCount = 0;
  NotificationScheduleSettings? lastSettings;

  @override
  Future<void> cancelAll() async {
    cancelCount++;
  }

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> syncRollingSchedule({
    required NotificationScheduleSettings settings,
    required StreakSnapshot streak,
    required DateTime nowLocal,
    int horizonDays = 14,
  }) async {
    syncCount++;
    lastCompletedToday = streak.completedToday;
    lastSettings = settings;
  }
}

LearningQuestion _makeQuestion({
  required String id,
  required QuestionTier tier,
  String conceptKey = 'tevekkul',
  String themeCode = 'gecim_rizik_kaygisi',
  String passageId = 'P-1',
}) {
  const verifier = CitationIntegrityVerifier();
  const text = 'Test passage text for learning domain verification.';
  return LearningQuestion(
    questionId: id,
    passage: Passage(
      id: PassageId(passageId),
      editionId: 'ED-1',
      workId: 'W-1',
      workTitle: 'Sözler',
      publisherName: 'Test',
      chapterPath: 'Birinci Söz',
      seqNo: 1,
      pageRef: 's. 1',
      originalText: text,
      sha256Utf8: verifier.computeUtf8Sha256(text),
      speakerRole: SpeakerRole.author,
      speakerName: 'Müellif',
    ),
    tier: tier,
    sourceKind: QuestionSourceKind.curated,
    themeCode: themeCode,
    conceptKeys: <String>[conceptKey],
    promptTr: 'Burada ne anlatılmak istenmiş?',
    options: const <QuestionOption>[
      QuestionOption(id: 'a', textTr: 'Doğru cevap'),
      QuestionOption(id: 'b', textTr: 'Yanlış B'),
      QuestionOption(id: 'c', textTr: 'Yanlış C'),
      QuestionOption(id: 'd', textTr: 'Yanlış D'),
    ],
    correctOptionId: 'a',
    explanationTr: 'Açıklama',
  );
}

void main() {
  group('StreakCalculator', () {
    const calc = StreakCalculator();

    test('increments on consecutive local calendar days and is idempotent same day', () {
      final day1 = DateTime(2026, 12, 18, 22, 30);
      final r1 = calc.recordDailySessionCompletion(
        stored: StreakSnapshot.empty(),
        nowLocal: day1,
        sessionQuestionsAnswered: 5,
        sessionCorrectAnswers: 4,
      );
      expect(r1.updatedStreak.currentStreak, 1);
      expect(r1.updatedStreak.bestStreak, 1);
      expect(r1.streakIncremented, isTrue);

      // Same day extra daily attempt should NOT double-increment
      final r1Again = calc.recordDailySessionCompletion(
        stored: r1.updatedStreak,
        nowLocal: DateTime(2026, 12, 18, 23, 55),
        sessionQuestionsAnswered: 5,
        sessionCorrectAnswers: 5,
        recentActivity: <DailyActivityRecord>[r1.todayRecord],
      );
      expect(r1Again.updatedStreak.currentStreak, 1);
      expect(r1Again.streakIncremented, isFalse);

      // Next local day increments to 2
      final day2 = DateTime(2026, 12, 19, 8, 15);
      final r2 = calc.recordDailySessionCompletion(
        stored: r1.updatedStreak,
        nowLocal: day2,
        sessionQuestionsAnswered: 5,
        sessionCorrectAnswers: 5,
        recentActivity: <DailyActivityRecord>[r1.todayRecord],
      );
      expect(r2.updatedStreak.currentStreak, 2);
      expect(r2.updatedStreak.bestStreak, 2);
      expect(r2.streakIncremented, isTrue);
    });

    test('resets currentStreak strictly to 0 after missing a full calendar day while keeping bestStreak', () {
      final day1 = DateTime(2026, 12, 10, 21, 0);
      var state = StreakSnapshot.empty();
      for (var i = 0; i < 4; i++) {
        final d = DateTime(day1.year, day1.month, day1.day + i, 21, 0);
        state = calc
            .recordDailySessionCompletion(
              stored: state,
              nowLocal: d,
              sessionQuestionsAnswered: 5,
              sessionCorrectAnswers: 5,
            )
            .updatedStreak;
      }
      expect(state.currentStreak, 4);
      expect(state.bestStreak, 4);

      // Still alive on next day before midnight
      final nextDay = DateTime(2026, 12, 14, 23, 59);
      final alive = calc.evaluateCurrentStreak(state, nextDay);
      expect(alive.currentStreak, 4);
      expect(alive.completedToday, isFalse);

      // Cross midnight after skipping Dec 14 -> resets strictly to 0!
      final missed = DateTime(2026, 12, 15, 0, 1);
      final reset = calc.evaluateCurrentStreak(state, missed);
      expect(reset.currentStreak, 0);
      expect(reset.bestStreak, 4);
      expect(reset.completedToday, isFalse);
      expect(reset.recentDays.length, 7);
    });
  });

  group('RecursiveLearningScheduler', () {
    const scheduler = RecursiveLearningScheduler();
    final baseUtc = DateTime.utc(2026, 12, 20, 10, 0);

    test('expands intervals on consecutive correct answers (1d -> 3d -> 7d -> >=17d)', () {
      final q = _makeQuestion(id: 'Q1', tier: QuestionTier.deepComprehension);

      final p1 = scheduler.recordAttempt(null, question: q, isCorrect: true, nowUtc: baseUtc);
      expect(p1.intervalDays, 1);
      expect(p1.repetitions, 1);

      final p2 = scheduler.recordAttempt(p1, question: q, isCorrect: true, nowUtc: baseUtc);
      expect(p2.intervalDays, 3);
      expect(p2.repetitions, 2);

      final p3 = scheduler.recordAttempt(p2, question: q, isCorrect: true, nowUtc: baseUtc);
      expect(p3.intervalDays, 7);
      expect(p3.repetitions, 3);

      final p4 = scheduler.recordAttempt(p3, question: q, isCorrect: true, nowUtc: baseUtc);
      expect(p4.intervalDays, greaterThan(14));
      expect(p4.masteryLevel, 4);
    });

    test('resets interval and triggers spiral remediation on Tier 3 failure', () {
      final q3 = _makeQuestion(id: 'Q3', tier: QuestionTier.deepComprehension, conceptKey: 'yeis');
      final q1 = _makeQuestion(id: 'Q1', tier: QuestionTier.lexicalAnchor, conceptKey: 'yeis');
      final q2 = _makeQuestion(id: 'Q2', tier: QuestionTier.themeContext, conceptKey: 'yeis');

      final pWrong = scheduler.recordAttempt(null, question: q3, isCorrect: false, nowUtc: baseUtc);
      expect(pWrong.repetitions, 0);
      expect(pWrong.lapses, 1);
      expect(pWrong.dueAtUtc, baseUtc.add(const Duration(hours: 12)));

      final m1 = scheduler.updateConceptMastery(null, question: q3, isCorrect: false, nowUtc: baseUtc);
      expect(m1.triggeredSpiralRemediation, isTrue);
      expect(m1.mastery.needsRemediation, isTrue);
      expect(m1.mastery.remediationTargetTier, QuestionTier.lexicalAnchor);

      // Passing Tier 1 advances spiral target to Tier 2
      final m2 = scheduler.updateConceptMastery(m1.mastery, question: q1, isCorrect: true, nowUtc: baseUtc);
      expect(m2.mastery.tier1Mastered, isTrue);
      expect(m2.mastery.needsRemediation, isTrue);
      expect(m2.mastery.remediationTargetTier, QuestionTier.themeContext);

      // Passing Tier 2 clears remediation so user returns to Tier 3
      final m3 = scheduler.updateConceptMastery(m2.mastery, question: q2, isCorrect: true, nowUtc: baseUtc);
      expect(m3.mastery.tier2Mastered, isTrue);
      expect(m3.mastery.needsRemediation, isFalse);
      expect(m3.mastery.remediationTargetTier, isNull);
    });

    test('surfaces spiral Tier 1 prerequisites and inserts intra-session retry', () {
      final q3 = _makeQuestion(id: 'T3-YEIS', tier: QuestionTier.deepComprehension, conceptKey: 'yeis', passageId: 'P1');
      final q1 = _makeQuestion(id: 'T1-YEIS', tier: QuestionTier.lexicalAnchor, conceptKey: 'yeis', passageId: 'P2');
      final qOther = _makeQuestion(id: 'T3-OTHER', tier: QuestionTier.deepComprehension, conceptKey: 'sabir', passageId: 'P3');

      final queue = scheduler.selectSessionQuestions(
        pool: <LearningQuestion>[qOther, q1, q3],
        progressById: <String, QuestionProgress>{
          'T3-YEIS': QuestionProgress(
            questionId: 'T3-YEIS',
            tier: QuestionTier.deepComprehension,
            conceptKey: 'yeis',
            lapses: 1,
            dueAtUtc: baseUtc.add(const Duration(hours: 12)),
            lastReviewedAtUtc: baseUtc,
            lastWasCorrect: false,
          ),
        },
        masteryByConcept: <String, ConceptMastery>{
          'yeis': ConceptMastery(
            conceptKey: 'yeis',
            themeCode: 'umutsuzluk_basarisizlik',
            needsRemediation: true,
            remediationTargetTier: QuestionTier.lexicalAnchor,
            updatedAtUtc: baseUtc,
          ),
        },
        mode: LearningSessionMode.dailyRll,
        nowUtc: baseUtc,
        targetCount: 3,
      );

      expect(queue.map((e) => e.question.questionId).toList().first, 'T3-YEIS');
      expect(queue[1].question.questionId, 'T1-YEIS');

      final retry = scheduler.insertIntraSessionRetry(
        currentQueue: queue,
        currentIndex: 0,
        missedItem: queue.first,
        seed: 42,
      );
      expect(retry.inserted, isTrue);
      expect(retry.queue.length, queue.length + 1);
      expect(retry.queue.last.isRetry, isTrue);
      expect(retry.queue.last.retryCount, 1);
    });
  });

  group('CompleteLearningSessionUseCase notification sync', () {
    test('skips remaining same-day notifications after daily session completion', () async {
      final clock = _FakeClock(DateTime(2026, 12, 20, 10, 0));
      final notifier = _FakeNotificationScheduler();
      final progress = _InMemoryProgressPort();

      final useCase = CompleteLearningSessionUseCase(
        progressPort: progress,
        notificationScheduler: notifier,
        clock: clock,
      );

      final summary = await useCase.execute(
        mode: LearningSessionMode.dailyRll,
        totalAnswersSubmitted: 5,
        baseQuestionCount: 5,
        firstTryCorrectCount: 5,
        recoveredMistakesCount: 0,
      );

      expect(summary.streakAfter, 1);
      expect(summary.dailyGoalJustCompleted, isTrue);
      expect(summary.notificationsDeferredToTomorrow, isTrue);
      expect(notifier.syncCount, 1);
      expect(notifier.lastCompletedToday, isTrue);
    });
  });

  group('HybridQuestionPoolBuilder caching & fast graph query', () {
    test('caches built pool, invalidates via clearCache, and queries graph with empty query first', () async {
      final bank = _CountingCuratedBank();
      final corpus = _StubCorpusRead();
      final search = _SpyHybridSearch(corpus.passage);
      final graph = _StubSituationGraph();
      final lexicon = _StubLexiconLookup();

      final builder = HybridQuestionPoolBuilder(
        curatedBank: bank,
        corpusRead: corpus,
        hybridSearch: search,
        situationGraph: graph,
        lexiconLookup: lexicon,
        integrityVerifier: const CitationIntegrityVerifier(),
      );

      final first = await builder.buildPool();
      expect(first, isNotEmpty);
      expect(bank.loadCount, 1);
      expect(search.queries, isNotEmpty);
      expect(search.queries.first, '');

      // Second call must hit cache without re-querying bank or search.
      final second = await builder.buildPool();
      expect(identical(first, second), isTrue);
      expect(bank.loadCount, 1);
      final searchCallsAfterFirst = search.queries.length;

      // Invalidating cache forces a rebuild.
      builder.clearCache();
      await builder.buildPool();
      expect(bank.loadCount, 2);
      expect(search.queries.length, greaterThan(searchCallsAfterFirst));
    });
  });
}

final class _InMemoryProgressPort implements LearningProgressPort {
  StreakSnapshot _streak = StreakSnapshot.empty();
  final List<DailyActivityRecord> _activity = <DailyActivityRecord>[];
  NotificationScheduleSettings _settings =
      NotificationScheduleSettings.defaults();

  @override
  Future<Result<Map<String, QuestionProgress>, DomainFailure>>
      getProgressForQuestions(List<String> questionIds) async =>
          const Success<Map<String, QuestionProgress>, DomainFailure>(
            <String, QuestionProgress>{},
          );

  @override
  Future<Result<List<QuestionProgress>, DomainFailure>>
      listAllProgress() async =>
          const Success<List<QuestionProgress>, DomainFailure>(
            <QuestionProgress>[],
          );

  @override
  Future<Result<List<ConceptMastery>, DomainFailure>>
      listConceptMastery() async =>
          const Success<List<ConceptMastery>, DomainFailure>(
            <ConceptMastery>[],
          );

  @override
  Future<Result<NotificationScheduleSettings, DomainFailure>>
      loadNotificationSettings() async =>
          Success<NotificationScheduleSettings, DomainFailure>(_settings);

  @override
  Future<Result<List<DailyActivityRecord>, DomainFailure>> loadRecentActivity({
    int days = 30,
  }) async =>
      Success<List<DailyActivityRecord>, DomainFailure>(_activity);

  @override
  Future<Result<StreakSnapshot, DomainFailure>> loadStreakState() async =>
      Success<StreakSnapshot, DomainFailure>(_streak);

  @override
  Future<Result<void, DomainFailure>> recordAnswerEvent({
    required String eventId,
    required String questionId,
    required PassageId passageId,
    required QuestionTier tier,
    required bool isCorrect,
    required DateTime answeredAtUtc,
    required String localDate,
  }) async =>
      const Success<void, DomainFailure>(null);

  @override
  Future<Result<void, DomainFailure>> saveNotificationSettings(
    NotificationScheduleSettings settings, {
    required DateTime updatedAtUtc,
  }) async {
    _settings = settings;
    return const Success<void, DomainFailure>(null);
  }

  @override
  Future<Result<void, DomainFailure>> saveStreakAndActivity({
    required StreakSnapshot streak,
    required DailyActivityRecord todayRecord,
    required DateTime updatedAtUtc,
  }) async {
    _streak = streak;
    _activity
      ..removeWhere((r) => r.localDate == todayRecord.localDate)
      ..add(todayRecord);
    return const Success<void, DomainFailure>(null);
  }

  @override
  Future<Result<void, DomainFailure>> upsertConceptMastery(
    ConceptMastery mastery,
  ) async =>
      const Success<void, DomainFailure>(null);

  @override
  Future<Result<void, DomainFailure>> upsertProgress(
    QuestionProgress progress,
  ) async =>
      const Success<void, DomainFailure>(null);
}

final class _CountingCuratedBank implements CuratedQuestionBankPort {
  int loadCount = 0;

  @override
  Future<Result<List<CuratedQuestionTemplate>, DomainFailure>>
      loadTemplates() async {
    loadCount++;
    return Success<List<CuratedQuestionTemplate>, DomainFailure>(
      <CuratedQuestionTemplate>[
        CuratedQuestionTemplate(
          questionId: 'Q-T3-1',
          passageId: PassageId('P-1'),
          workId: 'W-1',
          tier: QuestionTier.deepComprehension,
          themeCode: 'sabir_musibet',
          conceptKeys: const <String>['sabir'],
          promptTr: 'Burada ne anlatılmak istenmiş?',
          options: const <QuestionOption>[
            QuestionOption(id: 'a', textTr: 'Doğru'),
            QuestionOption(id: 'b', textTr: 'Yanlış 1'),
            QuestionOption(id: 'c', textTr: 'Yanlış 2'),
            QuestionOption(id: 'd', textTr: 'Yanlış 3'),
          ],
          correctOptionId: 'a',
          explanationTr: 'İzah',
        ),
      ],
    );
  }
}

final class _StubCorpusRead implements CorpusReadPort {
  _StubCorpusRead() {
    const verifier = CitationIntegrityVerifier();
    const text =
        'İnsan bu dünyada misafirdir; sabır ve şükür ile hikmeti müşahede eder ve teslimiyetle huzur bulur.';
    passage = Passage(
      id: PassageId('P-1'),
      editionId: 'ED-1',
      workId: 'W-1',
      workTitle: 'Sözler',
      publisherName: 'Test',
      chapterPath: 'Birinci Söz',
      seqNo: 1,
      pageRef: 's. 1',
      originalText: text,
      sha256Utf8: verifier.computeUtf8Sha256(text),
      speakerRole: SpeakerRole.author,
      speakerName: 'Müellif',
    );
  }

  late final Passage passage;

  @override
  Future<Result<List<Passage>, DomainFailure>> getNeighborPassages({
    required PassageId centerId,
    int window = 1,
  }) async =>
      Success<List<Passage>, DomainFailure>(<Passage>[passage]);

  @override
  Future<Result<Passage, DomainFailure>> getPassageById(PassageId id) async =>
      Success<Passage, DomainFailure>(passage);

  @override
  Future<Result<List<Passage>, DomainFailure>> getPassagesByIds(
    List<PassageId> ids,
  ) async =>
      Success<List<Passage>, DomainFailure>(<Passage>[passage]);

  @override
  Future<Result<List<String>, DomainFailure>> listAvailableLanguagesForWork(
    String workId,
  ) async =>
      const Success<List<String>, DomainFailure>(<String>['tr']);

  @override
  Future<Result<List<Passage>, DomainFailure>> listPassagesForWork(
    String workId, {
    String? langCode,
  }) async =>
      Success<List<Passage>, DomainFailure>(<Passage>[passage]);

  @override
  Future<Result<List<WorkSummary>, DomainFailure>> listWorks({
    String? langCode,
  }) async =>
      const Success<List<WorkSummary>, DomainFailure>(<WorkSummary>[]);
}

final class _SpyHybridSearch implements HybridSearchPort {
  _SpyHybridSearch(this._passage);

  final Passage _passage;
  final List<String> queries = <String>[];

  @override
  Future<Result<List<VerifiedCitation>, DomainFailure>> searchPassages({
    required String query,
    required List<String> themeCodes,
    int limit = 5,
    String? langCode,
    Set<PassageId> excludePassageIds = const <PassageId>{},
    Set<String> workIds = const <String>{},
    List<String> chapterFilters = const <String>[],
  }) async {
    queries.add(query);
    return Success<List<VerifiedCitation>, DomainFailure>(<VerifiedCitation>[
      VerifiedCitation(passage: _passage, retrievalScore: 0.9),
    ]);
  }

  @override
  Future<Result<List<VerifiedCitation>, DomainFailure>> sampleDiversePassages({
    int count = 5,
    Set<String> workIds = const <String>{},
    List<String> chapterFilters = const <String>[],
    String? langCode,
    Set<PassageId> excludePassageIds = const <PassageId>{},
    int seed = 0,
  }) async =>
      Success<List<VerifiedCitation>, DomainFailure>(<VerifiedCitation>[
        VerifiedCitation(passage: _passage, retrievalScore: 0.9),
      ]);
}

final class _StubSituationGraph implements SituationGraphPort {
  @override
  Future<Result<List<VerifiedBridgeCard>, DomainFailure>>
      getActiveCardsForThemes(List<String> themeCodes) async =>
          const Success<List<VerifiedBridgeCard>, DomainFailure>(
            <VerifiedBridgeCard>[],
          );

  @override
  Future<Result<List<SituationTheme>, DomainFailure>> getAllThemes() async =>
      const Success<List<SituationTheme>, DomainFailure>(<SituationTheme>[
        SituationTheme(
          themeCode: 'sabir_musibet',
          parentCategory: 'ahlak',
          displayTitleTr: 'Sabır ve Musibet',
          risaleConcepts: <String>['sabır', 'hikmet'],
          triggerKeywordsNormalized: <String>['sabir'],
        ),
      ]);
}

final class _StubLexiconLookup implements LexiconLookupPort {
  @override
  Future<Result<List<LexiconEntry>, DomainFailure>> findTermsInText(
    String text, {
    int limit = 10,
  }) async =>
      const Success<List<LexiconEntry>, DomainFailure>(<LexiconEntry>[]);

  @override
  Future<Result<List<LexiconEntry>, DomainFailure>> lookupTerm(
    String rawTerm,
  ) async =>
      const Success<List<LexiconEntry>, DomainFailure>(<LexiconEntry>[]);
}
