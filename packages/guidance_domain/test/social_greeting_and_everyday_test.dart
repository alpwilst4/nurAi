import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';
import 'package:test/test.dart';

final class _CountingCorpusRepo
    implements
        CorpusReadPort,
        HybridSearchPort,
        SituationGraphPort,
        LexiconLookupPort {
  _CountingCorpusRepo(this.passages);

  final List<Passage> passages;
  int themesCalls = 0;
  int searchCalls = 0;
  int sampleCalls = 0;
  int lexiconCalls = 0;
  String? lastSearchQuery;
  bool returnEmptySearch = false;

  void resetCounts() {
    themesCalls = 0;
    searchCalls = 0;
    sampleCalls = 0;
    lexiconCalls = 0;
    lastSearchQuery = null;
  }

  @override
  Future<Result<List<SituationTheme>, DomainFailure>> getAllThemes() async {
    themesCalls++;
    return const Success<List<SituationTheme>, DomainFailure>(<SituationTheme>[]);
  }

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
    searchCalls++;
    lastSearchQuery = query;
    if (returnEmptySearch) {
      return const Success<List<VerifiedCitation>, DomainFailure>(
        <VerifiedCitation>[],
      );
    }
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
    sampleCalls++;
    final filtered = passages
        .where((p) => !excludePassageIds.contains(p.id))
        .take(count)
        .map((p) => VerifiedCitation(passage: p, retrievalScore: 0.85))
        .toList(growable: false);
    return Success<List<VerifiedCitation>, DomainFailure>(filtered);
  }

  @override
  Future<Result<List<LexiconEntry>, DomainFailure>> lookupTerm(
    String rawTerm,
  ) async {
    lexiconCalls++;
    return const Success<List<LexiconEntry>, DomainFailure>(<LexiconEntry>[
      LexiconEntry(
        entryId: 'LEX-TEV',
        headword: 'tevekkül',
        shortGloss: 'Sebeplere sarılıp sonucu Allah’a bırakmak.',
        sourceLicense: 'TEST',
      ),
    ]);
  }

  @override
  Future<Result<List<LexiconEntry>, DomainFailure>> findTermsInText(
    String text, {
    int limit = 10,
  }) async {
    lexiconCalls++;
    return const Success<List<LexiconEntry>, DomainFailure>(<LexiconEntry>[]);
  }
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

final class _CountingResponder implements GroundedResponderPort {
  int calls = 0;
  GroundedResponseRequest? lastRequest;

  @override
  Future<Result<GroundedAnswer, DomainFailure>> composeAnswer(
    GroundedResponseRequest request,
  ) async {
    calls++;
    lastRequest = request;
    return Success<GroundedAnswer, DomainFailure>(
      VerifiedBridgeAnswer(
        detectedThemeCodes: request.detectedThemeCodes,
        verifiedCitations: request.verifiedCitations,
        verifiedClaims: const <VerifiedClaim>[],
        editorCards: request.approvedEditorCards,
        companionReply: 'Yaşayan hitabet yanıtı.',
        responseIntent: request.responseIntent,
        responseArchetype: request.responseArchetype,
      ),
    );
  }
}

void main() {
  const verifier = CitationIntegrityVerifier();
  const greeter = SocialGreetingResponder();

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

  const device = DeviceRuntimeStatus(
    tier: DeviceCapabilityTier.tier8GbStandardLlm,
    isLocalModelInstalled: true,
  );

  test('pure greetings short-circuit instantly with zero DB/lexicon/LLM calls and rotate across turns', () async {
    final repo = _CountingCorpusRepo(<Passage>[
      makePassage('TR-MEK-2', 'WORK-MEKTUBAT', 'İkinci Mektup', 'Metin...'),
    ]);
    final responder = _CountingResponder();
    final useCase = AnswerNarrativeUseCase(
      safetyTriage: SafetyTriageUseCase(),
      situationGraph: repo,
      themeExtractor: const _EmptyThemeExtractor(),
      hybridSearch: repo,
      integrityVerifier: verifier,
      editorCardResponder: responder,
      localLlmResponder: responder,
      corpusRead: repo,
      lexiconLookup: repo,
    );

    const pureInputs = <String>[
      'Selam',
      'Selamün aleyküm',
      'Merhaba',
      'Nasılsın?',
      'Teşekkür ederim',
      'Allah razı olsun',
      'Görüşürüz',
      'Sen kimsin?',
    ];

    for (var i = 0; i < pureInputs.length; i++) {
      final res = await useCase.execute(
        query: NarrativeQuery(userText: pureInputs[i], turnCount: i + 1),
        deviceStatus: device,
      );
      expect(res.isSuccess, isTrue);
      final answer =
          (res as Success<GroundedAnswer, DomainFailure>).value
              as VerifiedBridgeAnswer;
      expect(answer.responseArchetype, QueryResponseArchetype.socialGreeting);
      expect(answer.verifiedCitations, isEmpty);
      expect(answer.companionReply, isNotEmpty);
    }

    expect(repo.themesCalls, equals(0));
    expect(repo.searchCalls, equals(0));
    expect(repo.sampleCalls, equals(0));
    expect(repo.lexiconCalls, equals(0));
    expect(responder.calls, equals(0));

    // Rotating greeting pool across turns
    final replies = <String>{
      for (var t = 0; t < 4; t++)
        greeter.tryRespondInstant(userText: 'Selamün aleyküm', turnCount: t)!,
    };
    expect(replies.length, greaterThanOrEqualTo(3));
  });

  test('greetings combined with real questions do NOT short-circuit and strip leading greeting prefix', () async {
    final nonPure = <String>[
      "Selam, 2. Mektup'tan bahset",
      'Merhaba çok bunaldım',
      'Selam tevekkül nedir',
      'Sa karışık 3 tane ver',
      'Hayırlı akşamlar sabır hakkında ne dersin',
    ];
    for (final input in nonPure) {
      expect(greeter.tryRespondInstant(userText: input, turnCount: 1), isNull);
    }

    expect(
      greeter.stripLeadingGreeting("Selamün aleyküm, 2. Mektup'tan bahset"),
      equals("2. Mektup'tan bahset"),
    );

    final repo = _CountingCorpusRepo(<Passage>[
      makePassage('TR-MEK-2', 'WORK-MEKTUBAT', 'İkinci Mektup', 'İkinci mektup...'),
    ]);
    final responder = _CountingResponder();
    final useCase = AnswerNarrativeUseCase(
      safetyTriage: SafetyTriageUseCase(),
      situationGraph: repo,
      themeExtractor: const _EmptyThemeExtractor(),
      hybridSearch: repo,
      integrityVerifier: verifier,
      editorCardResponder: responder,
      localLlmResponder: responder,
      corpusRead: repo,
      lexiconLookup: repo,
    );

    final res = await useCase.execute(
      query: const NarrativeQuery(
        userText: "Selam, 2. Mektup'tan bahset",
        turnCount: 1,
      ),
      deviceStatus: device,
    );
    expect(res.isSuccess, isTrue);
    expect(repo.searchCalls, equals(1));
    expect(repo.lastSearchQuery, equals("2. Mektup'tan bahset"));
    expect(
      responder.lastRequest!.responseArchetype,
      equals(QueryResponseArchetype.chapterOrWorkStudy),
    );
    // Non-clarification turn must NOT invoke unsolicited lugat lookup.
    expect(repo.lexiconCalls, equals(0));
    expect(responder.lastRequest!.glossaryContext, isEmpty);
  });

  test('passageClarification hydrates lexicon while everyday fallback avoids dead AbstentionAnswer', () async {
    final repo = _CountingCorpusRepo(<Passage>[
      makePassage('TR-SOZ-1', 'WORK-SOZLER', 'Birinci Söz', 'Bismillah her hayrın başıdır.'),
      makePassage('TR-SOZ-2', 'WORK-SOZLER', 'İkinci Söz', 'İmanda ne kadar büyük bir saadet vardır.'),
    ]);
    final responder = _CountingResponder();
    final useCase = AnswerNarrativeUseCase(
      safetyTriage: SafetyTriageUseCase(),
      situationGraph: repo,
      themeExtractor: const _EmptyThemeExtractor(),
      hybridSearch: repo,
      integrityVerifier: verifier,
      editorCardResponder: responder,
      localLlmResponder: responder,
      corpusRead: repo,
      lexiconLookup: repo,
    );

    // 1. Clarification explicitly hydrates lexicon
    await useCase.execute(
      query: NarrativeQuery(
        userText: "Buradaki 'tevekkül' ne demek?",
        alreadyShownPassageIds: <PassageId>[PassageId('TR-SOZ-1')],
        lastTurnPassageIds: <PassageId>[PassageId('TR-SOZ-1')],
        turnCount: 2,
      ),
      deviceStatus: device,
    );
    expect(repo.lexiconCalls, greaterThan(0));
    expect(responder.lastRequest!.glossaryContext, isNotEmpty);
    expect(responder.lastRequest!.hasDirectCorpusMatch, isTrue);

    // 2. Broad everyday question with empty exact search falls back to everydayConversation wisdom anchors
    repo.resetCounts();
    repo.returnEmptySearch = true;
    final resEveryday = await useCase.execute(
      query: const NarrativeQuery(
        userText: 'Hayatta insan neden hep daha fazlasını ister?',
        turnCount: 3,
      ),
      deviceStatus: device,
    );
    expect(resEveryday.isSuccess, isTrue);
    final answer = (resEveryday as Success<GroundedAnswer, DomainFailure>).value;
    expect(answer, isA<VerifiedBridgeAnswer>());
    final bridge = answer as VerifiedBridgeAnswer;
    expect(
      bridge.responseArchetype,
      equals(QueryResponseArchetype.everydayConversation),
    );
    expect(bridge.verifiedCitations, isNotEmpty);
    expect(repo.sampleCalls, equals(1));
    expect(repo.lexiconCalls, equals(0));
    expect(responder.lastRequest!.hasDirectCorpusMatch, isFalse);
  });

  test('conceptInquiry hydrates compact lexicon context without affecting everyday or chapter studies', () async {
    final repo = _CountingCorpusRepo(<Passage>[
      makePassage(
        'TR-MEK-22',
        'WORK-MEKTUBAT',
        'Yirmi İkinci Mektup',
        'Kebâir ve mâsiyet karşısında takva kalkanı önemlidir.',
      ),
    ]);
    final responder = _CountingResponder();
    final useCase = AnswerNarrativeUseCase(
      safetyTriage: SafetyTriageUseCase(),
      situationGraph: repo,
      themeExtractor: const _EmptyThemeExtractor(),
      hybridSearch: repo,
      integrityVerifier: verifier,
      editorCardResponder: responder,
      localLlmResponder: responder,
      corpusRead: repo,
      lexiconLookup: repo,
    );

    final res = await useCase.execute(
      query: const NarrativeQuery(
        userText: "Said Nursî'ye göre en büyük günahlar nedir?",
        turnCount: 1,
      ),
      deviceStatus: device,
    );
    expect(res.isSuccess, isTrue);
    expect(
      responder.lastRequest!.responseArchetype,
      equals(QueryResponseArchetype.conceptInquiry),
    );
    expect(repo.lexiconCalls, greaterThan(0));
  });
}
