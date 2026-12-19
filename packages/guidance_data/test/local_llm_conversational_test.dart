import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:guidance_domain/guidance_domain.dart';
import 'package:test/test.dart';

final class _FakeConversationalEngine
    implements ConversationalInferenceEnginePort {
  _FakeConversationalEngine(this.response);

  final String response;
  String? lastPrompt;
  double? lastTemperature;
  int? lastMaxOutputTokens;
  ReasoningEffort? lastEffort;

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) async {
    return Success<String, DomainFailure>(response);
  }

  @override
  Future<Result<String, DomainFailure>> generateConversationalJson({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.5,
    ReasoningEffort reasoningEffort = ReasoningEffort.medium,
  }) async {
    lastPrompt = promptPayload;
    lastTemperature = temperature;
    lastMaxOutputTokens = maxOutputTokens;
    lastEffort = reasoningEffort;
    return Success<String, DomainFailure>(response);
  }
}

VerifiedCitation _sampleCitation() {
  const text =
      'Ey bîçare hasta! Merak etme, sabret. Senin hastalığın sana dert değil belki bir nevi dermandır.';
  return VerifiedCitation(
    passage: Passage(
      id: PassageId('TR-HASTALAR-001'),
      editionId: 'ED-TR-HASTALAR',
      workId: 'WORK-HASTALAR',
      workTitle: 'Hastalar Risalesi',
      publisherName: 'Test',
      chapterPath: 'Birinci Deva',
      seqNo: 1,
      pageRef: 's. 1',
      originalText: text,
      sha256Utf8: const CitationIntegrityVerifier().computeUtf8Sha256(text),
      speakerRole: SpeakerRole.author,
      speakerName: 'Bediüzzaman Said Nursî',
    ),
    retrievalScore: 0.95,
  );
}

void main() {
  test(
    'ConversationalInferenceEnginePort returns warm verified companionReply and strips markdown fences',
    () async {
      final engine = _FakeConversationalEngine('''
```json
{
  "detected_theme_codes": ["hastalik_sabir"],
  "reply": "Yaşadığın bu süreç seni gerçekten çok yormuş olmalı.\\n\\nBediüzzaman Said Nursî Hazretleri Hastalar Risalesi'nde hastalığın boşa giden bir dert değil, sabırla bir derman ve rahmet vesilesi olduğunu söylüyor.\\n\\nBu dönemde kendine yüklenmek yerine sabrını sadece bugüne odaklayabilirsin.",
  "cited_passage_ids": ["TR-HASTALAR-001"],
  "abstain": false
}
```
''');
      final responder = LocalLlmGroundedResponder(engine: engine);
      final res = await responder.composeAnswer(
        GroundedResponseRequest(
          userText: 'Hastalığım yüzünden sabrım tükeniyor.',
          detectedThemeCodes: const <String>['hastalik_sabir'],
          verifiedCitations: <VerifiedCitation>[_sampleCitation()],
          approvedEditorCards: const <VerifiedBridgeCard>[],
        ),
      );

      expect(res.isSuccess, isTrue);
      final answer =
          (res as Success<GroundedAnswer, DomainFailure>).value;
      expect(answer, isA<VerifiedBridgeAnswer>());
      final bridge = answer as VerifiedBridgeAnswer;
      expect(bridge.companionReply, contains('Bediüzzaman Said Nursî'));
      expect(bridge.companionReply, contains('bugüne odaklayabilirsin'));
      expect(engine.lastTemperature, closeTo(0.50, 0.01));
      expect(engine.lastEffort, equals(ReasoningEffort.medium));
      expect(engine.lastMaxOutputTokens, equals(1000));
    },
  );

  test(
    'ReasoningEffort scales passage budget, token ceiling, and depth directive across instant, medium, high, and extraHigh',
    () async {
      final citations = List<VerifiedCitation>.generate(5, (i) {
        final text =
            'Pasaj $i: Ey bîçare hasta! Merak etme, sabret. Senin hastalığın sana dert değil belki dermandır.';
        return VerifiedCitation(
          passage: Passage(
            id: PassageId('TR-HASTALAR-00${i + 1}'),
            editionId: 'ED-TR-HASTALAR',
            workId: 'WORK-HASTALAR',
            workTitle: 'Hastalar Risalesi',
            publisherName: 'Test',
            chapterPath: '${i + 1}. Deva',
            seqNo: i + 1,
            pageRef: 's. ${i + 1}',
            originalText: text,
            sha256Utf8:
                const CitationIntegrityVerifier().computeUtf8Sha256(text),
            speakerRole: SpeakerRole.author,
            speakerName: 'Bediüzzaman Said Nursî',
          ),
          retrievalScore: 0.95 - (i * 0.01),
        );
      });

      final engine = _FakeConversationalEngine(
        '{"detected_theme_codes":["hastalik_sabir"],'
        '"reply":"Yaşadığın yorgunluğu anlıyorum. Bediüzzaman sabır ve şükür tavsiye ediyor.",'
        '"cited_passage_ids":["TR-HASTALAR-001"],"abstain":false}',
      );
      final responder = LocalLlmGroundedResponder(engine: engine);

      Future<void> runFor(ReasoningEffort effort) async {
        final res = await responder.composeAnswer(
          GroundedResponseRequest(
            userText: 'Hastalığım yüzünden yoruldum.',
            detectedThemeCodes: const <String>['hastalik_sabir'],
            verifiedCitations: citations,
            approvedEditorCards: const <VerifiedBridgeCard>[],
            reasoningEffort: effort,
          ),
        );
        expect(res.isSuccess, isTrue);
        final bridge =
            (res as Success<GroundedAnswer, DomainFailure>).value
                as VerifiedBridgeAnswer;
        expect(bridge.reasoningEffort, equals(effort));
      }

      await runFor(ReasoningEffort.instant);
      expect(engine.lastEffort, equals(ReasoningEffort.instant));
      expect(engine.lastMaxOutputTokens, equals(380));
      expect(engine.lastPrompt, contains('[TR-HASTALAR-002]'));
      expect(engine.lastPrompt, isNot(contains('[TR-HASTALAR-003]')));
      expect(engine.lastPrompt, contains('INSTANT'));

      await runFor(ReasoningEffort.medium);
      expect(engine.lastEffort, equals(ReasoningEffort.medium));
      expect(engine.lastMaxOutputTokens, equals(1000));
      expect(engine.lastPrompt, contains('[TR-HASTALAR-004]'));
      expect(engine.lastPrompt, isNot(contains('[TR-HASTALAR-005]')));
      expect(engine.lastPrompt, contains('MEDIUM'));

      await runFor(ReasoningEffort.high);
      expect(engine.lastEffort, equals(ReasoningEffort.high));
      expect(engine.lastMaxOutputTokens, equals(1400));
      expect(engine.lastPrompt, contains('[TR-HASTALAR-005]'));
      expect(engine.lastPrompt, contains('HIGH / DERİN'));

      await runFor(ReasoningEffort.extraHigh);
      expect(engine.lastEffort, equals(ReasoningEffort.extraHigh));
      expect(engine.lastMaxOutputTokens, equals(1850));
      expect(engine.lastPrompt, contains('[TR-HASTALAR-005]'));
      expect(engine.lastPrompt, contains('EXTRA HIGH'));
    },
  );

  test(
    'ClosedWorldEntailmentGate still blocks therapy leaks and fabricated IDs inside companionReply',
    () async {
      final leakingEngine = _FakeConversationalEngine(
        '{"detected_theme_codes":["hastalik_sabir"],'
        '"reply":"Her gün nefes egzersizi ve mindfulness yapıp terapist desteği almalısın.",'
        '"cited_passage_ids":["TR-HASTALAR-001"],"abstain":false}',
      );
      final responder1 = LocalLlmGroundedResponder(engine: leakingEngine);
      final res1 = await responder1.composeAnswer(
        GroundedResponseRequest(
          userText: 'Hastalığım çok ağır.',
          detectedThemeCodes: const <String>['hastalik_sabir'],
          verifiedCitations: <VerifiedCitation>[_sampleCitation()],
          approvedEditorCards: const <VerifiedBridgeCard>[],
        ),
      );
      expect(
        (res1 as Success<GroundedAnswer, DomainFailure>).value,
        isA<EditorCardOnlyAnswer>(),
      );

      final fabricatedEngine = _FakeConversationalEngine(
        '{"detected_theme_codes":["hastalik_sabir"],'
        '"reply":"Bediüzzaman sabır tavsiye eder.",'
        '"cited_passage_ids":["FAKE-ID-999"],"abstain":false}',
      );
      final responder2 = LocalLlmGroundedResponder(engine: fabricatedEngine);
      final res2 = await responder2.composeAnswer(
        GroundedResponseRequest(
          userText: 'Hastalığım çok ağır.',
          detectedThemeCodes: const <String>['hastalik_sabir'],
          verifiedCitations: <VerifiedCitation>[_sampleCitation()],
          approvedEditorCards: const <VerifiedBridgeCard>[],
        ),
      );
      expect(
        (res2 as Success<GroundedAnswer, DomainFailure>).value,
        isA<EditorCardOnlyAnswer>(),
      );
    },
  );
}
