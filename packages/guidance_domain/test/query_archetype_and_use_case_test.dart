import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';
import 'package:test/test.dart';

final class _FakeCorpusRepo
    implements
        CorpusReadPort,
        HybridSearchPort,
        SituationGraphPort,
        LexiconLookupPort {
  _FakeCorpusRepo(this.passages);

  final List<Passage> passages;
  Set<String>? lastSearchWorkIds;
  List<String>? lastSearchChapterFilters;
  Set<String>? lastSampleWorkIds;
  int? lastSampleCount;

  @override
  Future<Result<List<SituationTheme>, DomainFailure>> getAllThemes() async =>
      const Success<List<SituationTheme>, DomainFailure>(<SituationTheme>[]);

  @override
  Future<Result<List<VerifiedBridgeCard>, DomainFailure>>
      getActiveCardsForThemes(List<String> themeCodes) async =>
          const Success<List<VerifiedBridgeCard>, DomainFailure>(
            <VerifiedBridgeCard>[],
          );

  @override
  Future<Result<Passage, DomainFailure>> getPassageById(PassageId id) async {
    for (final p in passages) {
      if (p.id == id) return Success<Passage, DomainFailure>(p);
    }
    return FailureResult<Passage, DomainFailure>(
      CorpusNotFoundFailure('Missing $id'),
    );
  }

  @override
  Future<Result<List<Passage>, DomainFailure>> getPassagesByIds(
    List<PassageId> ids,
  ) async {
    final set = ids.toSet();
    return Success<List<Passage>, DomainFailure>(
      passages.where((p) => set.contains(p.id)).toList(growable: false),
    );
  }

  @override
  Future<Result<List<Passage>, DomainFailure>> getNeighborPassages({
    required PassageId centerId,
    int window = 1,
  }) async =>
      const Success<List<Passage>, DomainFailure>(<Passage>[]);

  @override
  Future<Result<List<WorkSummary>, DomainFailure>> listWorks({
    String? langCode,
  }) async =>
      const Success<List<WorkSummary>, DomainFailure>(<WorkSummary>[]);

  @override
  Future<Result<List<Passage>, DomainFailure>> listPassagesForWork(
    String workId, {
    String? langCode,
  }) async =>
      Success<List<Passage>, DomainFailure>(
        passages.where((p) => p.workId == workId).toList(growable: false),
      );

  @override
  Future<Result<List<String>, DomainFailure>> listAvailableLanguagesForWork(
    String workId,
  ) async =>
      const Success<List<String>, DomainFailure>(<String>['tr']);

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
    lastSearchWorkIds = workIds;
    lastSearchChapterFilters = chapterFilters;
    final filtered = passages
        .where(
          (p) =>
              !excludePassageIds.contains(p.id) &&
              (workIds.isEmpty || workIds.contains(p.workId)),
        )
        .take(limit)
        .map((p) => VerifiedCitation(passage: p, retrievalScore: 0.90))
        .toList(growable: false);
    return Success<List<VerifiedCitation>, DomainFailure>(filtered);
  }

  @override
  Future<Result<List<VerifiedCitation>, DomainFailure>> sampleDiversePassages({
    required int count,
    Set<String> workIds = const <String>{},
    List<String> chapterFilters = const <String>[],
    String? langCode,
    Set<PassageId> excludePassageIds = const <PassageId>{},
    int seed = 0,
  }) async {
    lastSampleCount = count;
    lastSampleWorkIds = workIds;
    final filtered = passages
        .where(
          (p) =>
              !excludePassageIds.contains(p.id) &&
              (workIds.isEmpty || workIds.contains(p.workId)),
        )
        .take(count)
        .map((p) => VerifiedCitation(passage: p, retrievalScore: 0.90))
        .toList(growable: false);
    return Success<List<VerifiedCitation>, DomainFailure>(filtered);
  }

  @override
  Future<Result<List<LexiconEntry>, DomainFailure>> lookupTerm(
    String rawTerm,
  ) async {
    if (rawTerm.toLowerCase().contains('sahs') ||
        rawTerm.toLowerCase().contains('şahs')) {
      return const Success<List<LexiconEntry>, DomainFailure>(<LexiconEntry>[
        LexiconEntry(
          entryId: 'LEX-SAHS',
          headword: 'şahs-ı mânevî',
          shortGloss: 'Ortak gaye etrafında kenetlenen topluluğun manevi kimliği.',
          sourceLicense: 'TEST',
        ),
      ]);
    }
    return const Success<List<LexiconEntry>, DomainFailure>(<LexiconEntry>[]);
  }

  @override
  Future<Result<List<LexiconEntry>, DomainFailure>> findTermsInText(
    String text, {
    int limit = 10,
  }) async =>
      const Success<List<LexiconEntry>, DomainFailure>(<LexiconEntry>[]);
}

final class _EmptyThemeExtractor implements NarrativeThemeExtractorPort {
  const _EmptyThemeExtractor();

  @override
  Future<List<String>> extractThemeCodes({
    required String userText,
    required List<SituationTheme> availableThemes,
  }) async =>
      const <String>[];
}

final class _SpyResponder implements GroundedResponderPort {
  GroundedResponseRequest? lastRequest;

  @override
  Future<Result<GroundedAnswer, DomainFailure>> composeAnswer(
    GroundedResponseRequest request,
  ) async {
    lastRequest = request;
    return Success<GroundedAnswer, DomainFailure>(
      VerifiedBridgeAnswer(
        detectedThemeCodes: request.detectedThemeCodes,
        verifiedCitations: request.verifiedCitations,
        verifiedClaims: const <VerifiedClaim>[],
        editorCards: request.approvedEditorCards,
        companionReply: 'Doğrulanmış yanıt.',
        responseIntent: request.responseIntent,
        responseArchetype: request.responseArchetype,
      ),
    );
  }
}

void main() {
  const detector = WorkAndLanguageTargetDetector();
  const classifier = QueryArchetypeClassifier();
  const verifier = CitationIntegrityVerifier();

  Passage makePassage(String id, String workId, String chapter, String text) {
    return Passage(
      id: PassageId(id),
      editionId: 'ED-TR',
      workId: workId,
      workTitle: workId,
      publisherName: 'Test',
      chapterPath: chapter,
      seqNo: 1,
      pageRef: 's. 1',
      originalText: text,
      sha256Utf8: verifier.computeUtf8Sha256(text),
      speakerRole: SpeakerRole.author,
      speakerName: 'Bediüzzaman Said Nursî',
    );
  }

  test('classifies all 5 distinct response archetypes accurately', () {
    // 1. Curated book-scoped selection ("bu kitapta burada en güzel 3 tane ver")
    final bookCuratedText = 'bu kitapta burada en güzel 3 tane ver';
    final a1 = classifier.analyze(
      userText: bookCuratedText,
      target: detector.detect(bookCuratedText),
      followUpIntent: FollowUpIntent.standard,
      freshThemeCodes: const <String>[],
      anchorThemeCodes: const <String>[],
      hasPriorPassages: true,
      isNewTopic: false,
    );
    expect(a1.archetype, equals(QueryResponseArchetype.curatedSelection));
    expect(a1.requestedPassageCount, equals(3));
    expect(a1.usesDeicticBookScope, isTrue);
    expect(a1.isMixedSelection, isFalse);

    // 2. Mixed corpus-wide selection ("karışık 3 tane ver")
    final mixedText = 'karışık 3 tane ver';
    final a2 = classifier.analyze(
      userText: mixedText,
      target: detector.detect(mixedText),
      followUpIntent: FollowUpIntent.standard,
      freshThemeCodes: const <String>[],
      anchorThemeCodes: const <String>[],
      hasPriorPassages: false,
      isNewTopic: false,
    );
    expect(a2.archetype, equals(QueryResponseArchetype.curatedSelection));
    expect(a2.requestedPassageCount, equals(3));
    expect(a2.isMixedSelection, isTrue);

    // 3. Numbered treatise/chapter study ("2. mektuptan bir şeyler anlat")
    final chapterText = '2. mektuptan bir şeyler anlat';
    final a3 = classifier.analyze(
      userText: chapterText,
      target: detector.detect(chapterText),
      followUpIntent: FollowUpIntent.standard,
      freshThemeCodes: const <String>[],
      anchorThemeCodes: const <String>[],
      hasPriorPassages: false,
      isNewTopic: true,
    );
    expect(a3.archetype, equals(QueryResponseArchetype.chapterOrWorkStudy));

    // 4. Passage / term clarification ("2. pasajdaki 'şahs-ı mânevî' ne demek?")
    final clarifyText = "2. pasajdaki 'şahs-ı mânevî' ne demek?";
    final a4 = classifier.analyze(
      userText: clarifyText,
      target: detector.detect(clarifyText),
      followUpIntent: FollowUpIntent.simplify,
      freshThemeCodes: const <String>[],
      anchorThemeCodes: const <String>[],
      hasPriorPassages: true,
      isNewTopic: false,
    );
    expect(a4.archetype, equals(QueryResponseArchetype.passageClarification));
    expect(a4.referencedPassageIndex, equals(1));
    expect(a4.clarificationTargetTerm, equals('şahs-ı mânevî'));

    // 5. Emotional companion vs Concept inquiry
    final distressText = 'Çok yoruldum, sabrım tükendi, içim daralıyor.';
    final a5 = classifier.analyze(
      userText: distressText,
      target: detector.detect(distressText),
      followUpIntent: FollowUpIntent.standard,
      freshThemeCodes: const <String>['umutsuzluk_basarisizlik'],
      anchorThemeCodes: const <String>[],
      hasPriorPassages: false,
      isNewTopic: false,
    );
    expect(a5.archetype, equals(QueryResponseArchetype.emotionalCompanion));

    final conceptText = "Risale-i Nur'da ihlas kavramı nedir?";
    final a6 = classifier.analyze(
      userText: conceptText,
      target: detector.detect(conceptText),
      followUpIntent: FollowUpIntent.standard,
      freshThemeCodes: const <String>[],
      anchorThemeCodes: const <String>[],
      hasPriorPassages: false,
      isNewTopic: false,
    );
    expect(a6.archetype, equals(QueryResponseArchetype.conceptInquiry));
  });

  test('multi-turn orchestration resolves "bu kitapta en güzel 3 tane" and "2. pasajı anlamadım" accurately', () async {
    final repo = _FakeCorpusRepo(<Passage>[
      makePassage('TR-MEK-2', 'WORK-MEKTUBAT', 'İkinci Mektup', 'İkinci Mektup metni...'),
      makePassage('TR-MEK-A', 'WORK-MEKTUBAT', 'Birinci Mektup', 'Birinci Mektup metni...'),
      makePassage('TR-MEK-B', 'WORK-MEKTUBAT', 'Üçüncü Mektup', 'Şahs-ı mânevî metni...'),
      makePassage('TR-MEK-C', 'WORK-MEKTUBAT', 'Dördüncü Mektup', 'Dördüncü Mektup metni...'),
      makePassage('TR-SOZ-1', 'WORK-SOZLER', 'Birinci Söz', 'Bismillah her hayrın başıdır...'),
    ]);
    final spy = _SpyResponder();
    final useCase = AnswerNarrativeUseCase(
      safetyTriage: SafetyTriageUseCase(),
      situationGraph: repo,
      themeExtractor: const _EmptyThemeExtractor(),
      hybridSearch: repo,
      integrityVerifier: verifier,
      editorCardResponder: spy,
      localLlmResponder: spy,
      corpusRead: repo,
      lexiconLookup: repo,
    );
    const device = DeviceRuntimeStatus(
      tier: DeviceCapabilityTier.tier8GbStandardLlm,
      isLocalModelInstalled: true,
    );

    // Turn 2 after reading İkinci Mektup: "bu kitapta en güzel 3 tane ver"
    final resSelection = await useCase.execute(
      query: NarrativeQuery(
        userText: 'bu kitapta en güzel 3 tane ver',
        alreadyShownPassageIds: <PassageId>[PassageId('TR-MEK-2')],
        lastTurnPassageIds: <PassageId>[PassageId('TR-MEK-2')],
        continuationPivotPassageId: PassageId('TR-MEK-2'),
        turnCount: 2,
      ),
      deviceStatus: device,
    );
    expect(resSelection.isSuccess, isTrue);
    expect(repo.lastSampleCount, equals(3));
    expect(repo.lastSampleWorkIds, equals(<String>{'WORK-MEKTUBAT'}));
    expect(
      spy.lastRequest!.responseArchetype,
      equals(QueryResponseArchetype.curatedSelection),
    );
    expect(spy.lastRequest!.verifiedCitations.length, equals(3));

    // Turn 3: "2. pasajdaki 'şahs-ı mânevî' ne demek, anlamadım"
    final resClarify = await useCase.execute(
      query: NarrativeQuery(
        userText: "2. pasajdaki 'şahs-ı mânevî' ne demek, anlamadım",
        alreadyShownPassageIds: <PassageId>[
          PassageId('TR-MEK-2'),
          PassageId('TR-MEK-A'),
          PassageId('TR-MEK-B'),
          PassageId('TR-MEK-C'),
        ],
        lastTurnPassageIds: <PassageId>[
          PassageId('TR-MEK-A'),
          PassageId('TR-MEK-B'),
          PassageId('TR-MEK-C'),
        ],
        continuationPivotPassageId: PassageId('TR-MEK-A'),
        turnCount: 3,
      ),
      deviceStatus: device,
    );
    expect(resClarify.isSuccess, isTrue);
    expect(
      spy.lastRequest!.responseArchetype,
      equals(QueryResponseArchetype.passageClarification),
    );
    expect(
      spy.lastRequest!.verifiedCitations.single.passage.id,
      equals(PassageId('TR-MEK-B')),
    );
    expect(
      spy.lastRequest!.glossaryContext.map((g) => g.headword),
      contains('şahs-ı mânevî'),
    );
  });
}
