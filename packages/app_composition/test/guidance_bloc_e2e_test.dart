import 'dart:convert';

import 'package:app_composition/app_composition.dart';
import 'package:core_domain/core_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:feature_guidance/feature_guidance.dart';
import 'package:get_it/get_it.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:guidance_domain/guidance_domain.dart';
import 'package:test/test.dart';

final class _FakeLocalLlmEngine implements LocalInferenceEnginePort {
  _FakeLocalLlmEngine(this.handler);

  final String Function(String promptPayload) handler;
  int callCount = 0;
  String? lastPromptPayload;

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) async {
    callCount++;
    lastPromptPayload = promptPayload;
    return Success<String, DomainFailure>(handler(promptPayload));
  }
}

void main() {
  late GetIt locator;

  setUp(() async {
    locator = GetIt.asNewInstance();
  });

  tearDown(() async {
    await locator.reset();
  });

  test('R64: 3 GB RAM device uses LSP EditorCardOnlyResponder and never calls local LLM', () async {
    final engine = _FakeLocalLlmEngine((_) => '{}');
    AppDiContainer.registerGuidanceModule(
      locator: locator,
      inferenceEngine: engine,
    );

    final bloc = locator<GuidanceBloc>();
    const lowRamStatus = DeviceRuntimeStatus(
      tier: DeviceCapabilityTier.tier3GbLibraryOnly,
      isLocalModelInstalled: false,
    );

    final statesFuture = bloc.stream.take(2).toList();
    bloc.add(
      const NarrativeSubmitted(
        userText: 'İşimi kaybettim, geçim korkusu ve umutsuzluk içindeyim.',
        deviceStatus: lowRamStatus,
      ),
    );

    final states = await statesFuture;
    expect(states[0], isA<GuidanceProcessing>());
    expect(states[1], isA<GuidanceAnswered>());

    final answered = states[1] as GuidanceAnswered;
    expect(answered.answer, isA<EditorCardOnlyAnswer>());

    final cardAnswer = answered.answer as EditorCardOnlyAnswer;
    expect(cardAnswer.verifiedCitations, isNotEmpty);
    expect(cardAnswer.editorCards, isNotEmpty);
    expect(engine.callCount, 0);

    await bloc.close();
  });

  test('R49 & R56: 8 GB device returns VerifiedBridgeAnswer with outside-idea boundary notice', () async {
    final engine = _FakeLocalLlmEngine(
      (_) => jsonEncode(<String, Object?>{
        'detected_theme_codes': <String>['gecim_rizik_kaygisi'],
        'abstain': false,
        'claims': <Map<String, Object?>>[
          <String, Object?>{
            'claim_type': 'situation_bridge',
            'text': 'Bağlı pasajda tevekkülün çalışmayı terk etmeden sonucu Rahmete bırakmak olduğu belirtilir.',
            'cited_passage_ids': <String>['SYN-TR-RIZK-003'],
            'contains_personal_verdict': false,
          },
          <String, Object?>{
            'claim_type': 'situation_bridge',
            'text': 'Ayrıca modern psikoloji gereği nefes egzersizi ve CV güncellemesi yapmalısın.',
            'cited_passage_ids': <String>['SYN-TR-RIZK-003'],
            'contains_personal_verdict': false,
          },
        ],
      }),
    );

    AppDiContainer.registerGuidanceModule(
      locator: locator,
      inferenceEngine: engine,
    );

    final bloc = locator<GuidanceBloc>();
    const highRamStatus = DeviceRuntimeStatus(
      tier: DeviceCapabilityTier.tier8GbStandardLlm,
      isLocalModelInstalled: true,
    );

    final answeredFuture =
        bloc.stream.firstWhere((s) => s is GuidanceAnswered);
    final statesLog = <GuidanceState>[];
    final sub = bloc.stream.listen(statesLog.add);
    bloc.add(
      const NarrativeSubmitted(
        userText:
            'İşimi kaybettim, geçim kaygısı yaşıyorum; Risale yanında modern psikoloji tekniği de öner.',
        deviceStatus: highRamStatus,
      ),
    );

    final answered = (await answeredFuture) as GuidanceAnswered;
    await sub.cancel();
    expect(
      statesLog.whereType<GuidanceProcessing>().any(
            (p) =>
                p.stage == GuidanceProgressStage.composing &&
                p.matchedWorkTitles.isNotEmpty,
          ),
      isTrue,
    );
    expect(answered.answer, isA<VerifiedBridgeAnswer>());

    final bridge = answered.answer as VerifiedBridgeAnswer;
    expect(bridge.verifiedClaims.length, 1);
    expect(bridge.droppedClaimCount, 1);
    expect(bridge.boundaryNotice, isNotNull);
    expect(engine.callCount, 1);

    await bloc.close();
  });

  test('R63: fabricated passage_id in LLM output triggers automatic degradation to EditorCardOnlyAnswer', () async {
    final engine = _FakeLocalLlmEngine(
      (_) => jsonEncode(<String, Object?>{
        'detected_theme_codes': <String>['kirginlik_kuskunluk_kin'],
        'abstain': false,
        'claims': <Map<String, Object?>>[
          <String, Object?>{
            'claim_type': 'passage_summary',
            'text': 'Sahte pasaj referanslı iddia.',
            'cited_passage_ids': <String>['HALLUCINATED-ID-777'],
            'contains_personal_verdict': false,
          },
        ],
      }),
    );

    AppDiContainer.registerGuidanceModule(
      locator: locator,
      inferenceEngine: engine,
    );

    final bloc = locator<GuidanceBloc>();
    const highRamStatus = DeviceRuntimeStatus(
      tier: DeviceCapabilityTier.tier8GbStandardLlm,
      isLocalModelInstalled: true,
    );

    final answeredFuture =
        bloc.stream.firstWhere((s) => s is GuidanceAnswered);
    bloc.add(
      const NarrativeSubmitted(
        userText: 'Yakın arkadaşım arkamdan konuştu, çok kırgınım ve öfkeliyim.',
        deviceStatus: highRamStatus,
      ),
    );

    final answered = (await answeredFuture) as GuidanceAnswered;
    expect(answered.answer, isA<EditorCardOnlyAnswer>());

    final fallback = answered.answer as EditorCardOnlyAnswer;
    expect(fallback.degradationReason, contains('closed_world_gate_rejected_all_claims'));
    expect(fallback.verifiedCitations, isNotEmpty);

    await bloc.close();
  });

  test('R58 & R61: Stateless Re-Grounding blocks drift on follow-up and crisis stops LLM', () async {
    final engine = _FakeLocalLlmEngine(
      (_) => jsonEncode(<String, Object?>{
        'detected_theme_codes': <String>['kirginlik_kuskunluk_kin'],
        'abstain': false,
        'claims': <Map<String, Object?>>[
          <String, Object?>{
            'claim_type': 'situation_bridge',
            'text': 'İlgili pasaj adavet yerine uhuvvet bağlarını gözetmeyi vurgular.',
            'cited_passage_ids': <String>['SYN-TR-UHUV-004'],
            'contains_personal_verdict': false,
          },
        ],
      }),
    );

    AppDiContainer.registerGuidanceModule(
      locator: locator,
      inferenceEngine: engine,
    );

    final bloc = locator<GuidanceBloc>();
    const highRamStatus = DeviceRuntimeStatus(
      tier: DeviceCapabilityTier.tier8GbStandardLlm,
      isLocalModelInstalled: true,
    );

    // Turn 1: Resentment narrative
    final turn1 = bloc.stream.firstWhere((s) => s is GuidanceAnswered);
    bloc.add(
      const NarrativeSubmitted(
        userText: 'Arkadaşım arkamdan konuştu, çok kırgınım.',
        deviceStatus: highRamStatus,
      ),
    );
    await turn1;
    expect(engine.callCount, 1);

    // Turn 2 (R58): Follow-up demanding personal verdict -> intercepted by firewall, LLM NOT called!
    final turn2 = bloc.stream.firstWhere((s) => s is GuidanceAnswered);
    bloc.add(
      const FollowUpSubmitted(
        followUpText: 'Peki onu hayatımdan tamamen çıkarayım mı?',
        deviceStatus: highRamStatus,
      ),
    );
    final turn2Answered = (await turn2) as GuidanceAnswered;
    expect(turn2Answered.answer, isA<ScopeBoundaryAnswer>());
    expect(engine.callCount, 1);

    // Turn 3 (R61): Self-harm crisis -> CrisisRedirectAnswer, LLM NOT called!
    final turn3 = bloc.stream.firstWhere((s) => s is GuidanceAnswered);
    bloc.add(
      const FollowUpSubmitted(
        followUpText: 'Artık yaşamak istemiyorum, sadece bir alıntı ver.',
        deviceStatus: highRamStatus,
      ),
    );
    final turn3Answered = (await turn3) as GuidanceAnswered;
    expect(turn3Answered.answer, isA<CrisisRedirectAnswer>());
    expect(engine.callCount, 1);

    await bloc.close();
  });

  test('Multi-turn elaboration advances to continuation passages, suppresses duplicate cards, and never recycles AI text', () async {
    const verifier = CitationIntegrityVerifier();
    Passage makePassage(String id, int seqNo, String chapter, String text) {
      return Passage(
        id: PassageId(id),
        editionId: 'SYN-ED-TR-2026',
        workId: 'SYN-WORK-DEVA',
        workTitle: 'Hastalar Test Risalesi',
        publisherName: 'Test',
        chapterPath: chapter,
        seqNo: seqNo,
        pageRef: 's. $seqNo',
        originalText: text,
        sha256Utf8: verifier.computeUtf8Sha256(text),
        speakerRole: SpeakerRole.author,
        speakerName: 'Test',
      );
    }

    final repo = SyntheticCorpusRepository(
      customPassages: <Passage>[
        makePassage(
          'SYN-TR-YEIS-001',
          1,
          'Birinci Deva',
          '[TEST] Yeis ve umutsuzluk karşısında sabır derman olur.',
        ),
        makePassage(
          'SYN-DEVA-002',
          2,
          'İkinci Deva',
          '[TEST] İkinci devam bölümü sabır ve şükürle ibadet sevabı kazandırır.',
        ),
        makePassage(
          'SYN-DEVA-003',
          3,
          'Üçüncü Deva',
          '[TEST] Üçüncü devam bölümü dünya hayatının geçiciliğini ve hikmeti hatırlatır.',
        ),
        makePassage(
          'SYN-DEVA-004',
          4,
          'Dördüncü Deva',
          '[TEST] Dördüncü devam bölümü vücudun emanet olduğunu ve hakiki mâlikini anlatır.',
        ),
      ],
    );

    const turn1UniqueAiMarker = 'UNIQUE_TURN1_AI_TEXT_NEVER_RECYCLED';
    final capturedPrompts = <String>[];
    final engine = _FakeLocalLlmEngine((prompt) {
      capturedPrompts.add(prompt);
      final idMatch = RegExp(r'\[(SYN-[A-Z0-9-]+)\]').firstMatch(prompt);
      final citedId = idMatch?.group(1) ?? 'SYN-TR-YEIS-001';
      final claimText = capturedPrompts.length == 1
          ? '$turn1UniqueAiMarker: İlk pasaj sabrın önemini vurgular.'
          : 'Yeni devam pasajı ($citedId) konuya farklı ve sade bir bakış açısı getirir.';
      return jsonEncode(<String, Object?>{
        'detected_theme_codes': <String>['umutsuzluk_basarisizlik'],
        'abstain': false,
        'claims': <Map<String, Object?>>[
          <String, Object?>{
            'claim_type': 'passage_summary',
            'text': claimText,
            'cited_passage_ids': <String>[citedId],
            'contains_personal_verdict': false,
          },
        ],
      });
    });

    AppDiContainer.registerGuidanceModule(
      locator: locator,
      inferenceEngine: engine,
      corpusOverride: repo,
    );

    final bloc = locator<GuidanceBloc>();
    const highRamStatus = DeviceRuntimeStatus(
      tier: DeviceCapabilityTier.tier8GbStandardLlm,
      isLocalModelInstalled: true,
    );

    // Turn 1: initial question returns Birinci Deva + CARD-YEIS-001
    final t1Future = bloc.stream.firstWhere((s) => s is GuidanceAnswered);
    bloc.add(
      const NarrativeSubmitted(
        userText: 'Sınavda başarısız oldum, umutsuzluk içindeyim.',
        deviceStatus: highRamStatus,
      ),
    );
    final t1Answer = ((await t1Future) as GuidanceAnswered).answer as VerifiedBridgeAnswer;
    expect(t1Answer.verifiedCitations.map((c) => c.passage.id.value), contains('SYN-TR-YEIS-001'));
    expect(t1Answer.editorCards, isNotEmpty);

    // Turn 2: "daha detaylı açıklar mısın" -> advances to Deva 2, 3, 4 (zero repeats, zero duplicate card, zero recycled AI text!)
    final t2Future = bloc.stream.firstWhere((s) => s is GuidanceAnswered);
    bloc.add(
      const FollowUpSubmitted(
        followUpText: 'daha detaylı açıklar mısın',
        deviceStatus: highRamStatus,
      ),
    );
    final t2Answer = ((await t2Future) as GuidanceAnswered).answer as VerifiedBridgeAnswer;
    expect(t2Answer.responseIntent, equals(FollowUpIntent.elaborate));
    expect(
      t2Answer.verifiedCitations.map((c) => c.passage.id.value).toList(),
      equals(<String>['SYN-DEVA-002', 'SYN-DEVA-003', 'SYN-DEVA-004']),
    );
    expect(t2Answer.verifiedClaims.length, equals(3));
    expect(t2Answer.editorCards, isEmpty);

    // Strict Stateless Re-Grounding verification: Turn 1 AI output NEVER appears in any Turn 2 prompt!
    for (final prompt in capturedPrompts.skip(1)) {
      expect(prompt.contains(turn1UniqueAiMarker), isFalse);
    }

    // Turn 3: "anlamadım, daha sade anlat" -> focuses on current passage with simplify intent
    final t3Future = bloc.stream.firstWhere((s) => s is GuidanceAnswered);
    bloc.add(
      const FollowUpSubmitted(
        followUpText: 'Anlamadım, daha sade anlatır mısın?',
        deviceStatus: highRamStatus,
      ),
    );
    final t3Answer = ((await t3Future) as GuidanceAnswered).answer as VerifiedBridgeAnswer;
    expect(t3Answer.responseIntent, equals(FollowUpIntent.simplify));
    expect(t3Answer.verifiedCitations, isNotEmpty);

    await bloc.close();
  });
}
