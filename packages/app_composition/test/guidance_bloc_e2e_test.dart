import 'dart:convert';

import 'package:app_composition/app_composition.dart';
import 'package:core_domain/core_domain.dart';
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

    final statesFuture = bloc.stream.take(2).toList();
    bloc.add(
      const NarrativeSubmitted(
        userText:
            'İşimi kaybettim, geçim kaygısı yaşıyorum; Risale yanında modern psikoloji tekniği de öner.',
        deviceStatus: highRamStatus,
      ),
    );

    final states = await statesFuture;
    final answered = states[1] as GuidanceAnswered;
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

    final statesFuture = bloc.stream.take(2).toList();
    bloc.add(
      const NarrativeSubmitted(
        userText: 'Yakın arkadaşım arkamdan konuştu, çok kırgınım ve öfkeliyim.',
        deviceStatus: highRamStatus,
      ),
    );

    final states = await statesFuture;
    final answered = states[1] as GuidanceAnswered;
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
    final turn1 = bloc.stream.take(2).toList();
    bloc.add(
      const NarrativeSubmitted(
        userText: 'Arkadaşım arkamdan konuştu, çok kırgınım.',
        deviceStatus: highRamStatus,
      ),
    );
    await turn1;
    expect(engine.callCount, 1);

    // Turn 2 (R58): Follow-up demanding personal verdict -> intercepted by firewall, LLM NOT called!
    final turn2 = bloc.stream.take(2).toList();
    bloc.add(
      const FollowUpSubmitted(
        followUpText: 'Peki onu hayatımdan tamamen çıkarayım mı?',
        deviceStatus: highRamStatus,
      ),
    );
    final turn2States = await turn2;
    final turn2Answered = turn2States[1] as GuidanceAnswered;
    expect(turn2Answered.answer, isA<ScopeBoundaryAnswer>());
    expect(engine.callCount, 1);

    // Turn 3 (R61): Self-harm crisis -> CrisisRedirectAnswer, LLM NOT called!
    final turn3 = bloc.stream.take(2).toList();
    bloc.add(
      const FollowUpSubmitted(
        followUpText: 'Artık yaşamak istemiyorum, sadece bir alıntı ver.',
        deviceStatus: highRamStatus,
      ),
    );
    final turn3States = await turn3;
    final turn3Answered = turn3States[1] as GuidanceAnswered;
    expect(turn3Answered.answer, isA<CrisisRedirectAnswer>());
    expect(engine.callCount, 1);

    await bloc.close();
  });
}
