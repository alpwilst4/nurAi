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
    double temperature = 0.45,
  }) async {
    lastPrompt = promptPayload;
    lastTemperature = temperature;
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
      expect(engine.lastTemperature, closeTo(0.55, 0.01));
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

  test(
    'builds wide conversational context (7 passages, glossary, parallel excerpts) within 24,000-char cap',
    () async {
      final engine = _FakeConversationalEngine(
        '{"detected_theme_codes":["hastalik_sabir"],'
        '"reply":"Bediüzzaman Said Nursî Hazretleri sabır ile ümit kapısını açıyor.",'
        '"cited_passage_ids":["TR-P-0"],"abstain":false}',
      );
      final verifier = const CitationIntegrityVerifier();
      final longBody = List<String>.filled(450, 'sabır hikmet rahmet').join(' ');
      final citations = List<VerifiedCitation>.generate(
        8,
        (i) => VerifiedCitation(
          passage: Passage(
            id: PassageId('TR-P-$i'),
            editionId: 'ED-TR-$i',
            workId: 'WORK-$i',
            workTitle: 'Eser $i',
            publisherName: 'Test',
            chapterPath: 'Bölüm $i',
            seqNo: i + 1,
            pageRef: 's. ${i + 1}',
            originalText: longBody,
            sha256Utf8: verifier.computeUtf8Sha256(longBody),
            speakerRole: SpeakerRole.author,
            speakerName: 'Bediüzzaman Said Nursî',
          ),
          retrievalScore: 0.9 - (i * 0.02),
        ),
      );

      final responder = LocalLlmGroundedResponder(engine: engine);
      final res = await responder.composeAnswer(
        GroundedResponseRequest(
          userText: 'Sabır nedir?',
          detectedThemeCodes: const <String>['hastalik_sabir'],
          verifiedCitations: citations,
          approvedEditorCards: const <VerifiedBridgeCard>[],
          speedProfile: ResponseSpeedProfile.high,
          glossaryContext: const <LexiconEntry>[
            LexiconEntry(
              entryId: 'LEX-1',
              headword: 'tevekkül',
              shortGloss: 'Sebeplere başvurup sonucu Allah’a bırakmak.',
              sourceLicense: 'TEST',
            ),
          ],
          parallelReferenceExcerpts: <String, AlignedTranslation>{
            'TR-P-0': AlignedTranslation(
              alignmentId: 'ALN-1',
              sourcePassageId: PassageId('TR-P-0'),
              targetPassageId: PassageId('AR-P-0'),
              targetLangCode: 'ar',
              targetScriptCode: 'Arab',
              targetText: 'اصبر فإن المرض رحمة وحكمة.',
              publisherName: 'Test AR',
              relationType: AlignmentRelationType.oneToOne,
              confidenceScore: 0.95,
              approvalStatus: AlignmentApprovalStatus.candidate,
            ),
          },
        ),
      );

      expect(res.isSuccess, isTrue);
      final prompt = engine.lastPrompt!;
      expect(prompt.length, lessThanOrEqualTo(LocalLlmGroundedResponder.maxConversationalPayloadChars));
      expect(prompt, contains('TR-P-0'));
      expect(prompt, contains('TR-P-6'));
      expect(prompt, isNot(contains('TR-P-7')));
      expect(prompt, contains('SOZLUK_ISTILAHLAR:'));
      expect(prompt, contains('tevekkül'));
      expect(prompt, contains('PARALEL_DIL_BAGLAMI'));
      expect(prompt, contains('اصبر فإن المرض'));
    },
  );

  test(
    'adapts prompt directives to responseArchetype, expands instant budget for N curated selections, and rotates opening angles across turns',
    () async {
      final verifier = const CitationIntegrityVerifier();
      final citations = List<VerifiedCitation>.generate(
        5,
        (i) {
          final body = 'Seçkin Risale-i Nur pasajı numara $i hikmet ve tefekkür.';
          return VerifiedCitation(
            passage: Passage(
              id: PassageId('TR-SEL-$i'),
              editionId: 'ED-TR-$i',
              workId: 'WORK-$i',
              workTitle: 'Eser $i',
              publisherName: 'Test',
              chapterPath: 'Bölüm $i',
              seqNo: i + 1,
              pageRef: 's. ${i + 1}',
              originalText: body,
              sha256Utf8: verifier.computeUtf8Sha256(body),
              speakerRole: SpeakerRole.author,
              speakerName: 'Bediüzzaman Said Nursî',
            ),
            retrievalScore: 0.90,
          );
        },
      );

      final engine = _FakeConversationalEngine(
        'Beş seçkin pasaj sunumu.\n'
        '<NURAI_META>{"detected_theme_codes":[],"cited_passage_ids":["TR-SEL-0","TR-SEL-1","TR-SEL-2","TR-SEL-3","TR-SEL-4"],"abstain":false}</NURAI_META>',
      );
      final responder = LocalLlmGroundedResponder(engine: engine);

      // Even on ResponseSpeedProfile.instant (default 4 passages), requesting 5 curated passages
      // must include all 5 passages in IZINLI_PASAJLAR and suppress emotional counseling clichés.
      final res = await responder.composeAnswer(
        GroundedResponseRequest(
          userText: 'karışık 5 tane ver',
          detectedThemeCodes: const <String>[],
          verifiedCitations: citations,
          approvedEditorCards: const <VerifiedBridgeCard>[],
          responseArchetype: QueryResponseArchetype.curatedSelection,
          requestedPassageCount: 5,
          isMixedSelection: true,
          speedProfile: ResponseSpeedProfile.instant,
          turnCount: 1,
        ),
      );
      expect(res.isSuccess, isTrue);
      final answer =
          (res as Success<GroundedAnswer, DomainFailure>).value
              as VerifiedBridgeAnswer;
      expect(
        answer.responseArchetype,
        equals(QueryResponseArchetype.curatedSelection),
      );
      final curatedPrompt = engine.lastPrompt!;
      expect(curatedPrompt, contains('SEÇKİ / ANTOLOJİ SUNUMU — 5 PASAJ'));
      expect(curatedPrompt, contains('TR-SEL-4'));
      expect(curatedPrompt, contains('GIRIS_CESITLILIGI_KURALI'));

      // Consecutive turns with identical userText produce different opening angle instructions.
      final angles = <String>{
        for (var turn = 1; turn <= 5; turn++)
          LocalLlmGroundedResponder.buildOpeningVarietyDirective(
            turnCount: turn,
            userText: '2. Mektup ne anlatıyor?',
            archetype: QueryResponseArchetype.chapterOrWorkStudy,
          ),
      };
      expect(angles.length, equals(5));
    },
  );

  test(
    'uses warm Ustad-attributed companion voice grounded in verified passages and woven lugat',
    () {
      final sys = LocalLlmGroundedResponder.warmCompanionSystemPrompt;
      expect(sys, contains('Bediüzzaman Said Nursî Hazretleri'));
      expect(sys, contains('Üstad'));
      expect(sys, contains('Pasaj şöyle ifade eder'));
      expect(sys, contains('lügat gibi kelime tanımları yapma'));
      expect(sys, contains('SOZLUK_ISTILAHLAR'));
      expect(sys, contains('"sen" dili'));
      expect(sys, contains('ÜSLUP VE YAKINLIK PUSULASI'));
      expect(sys, contains('SORU VE CEVAPLA BAĞLANTILI SICAK KAPANIŞ'));
      expect(sys, contains('günlük hayat adımı'));
      expect(sys, contains('KÜLLİYATTA DOĞRUDAN CEVABI YOKSA'));
      expect(sys, contains('yanıtın hemen başında nazik'));
      expect(sys, contains('Güncel kelimeler Osmanlıca metinden farklı diye'));

      final conceptDirective =
          LocalLlmGroundedResponder.buildConversationalDirective(
        request: GroundedResponseRequest(
          userText: "Said Nursî'ye göre sünnetlere neden uyulmalıdır?",
          detectedThemeCodes: const <String>[],
          verifiedCitations: <VerifiedCitation>[_sampleCitation()],
          approvedEditorCards: const <VerifiedBridgeCard>[],
          responseArchetype: QueryResponseArchetype.conceptInquiry,
          turnCount: 2,
        ),
        selectedCitationCount: 1,
      );
      expect(conceptDirective, contains('Bediüzzaman Said Nursî Hazretleri'));
      expect(conceptDirective, contains('SOZLUK_ISTILAHLAR'));
      expect(conceptDirective, contains('günlük hayata taşıyan'));
      expect(conceptDirective, contains('"sen" dili'));
      expect(
        conceptDirective,
        contains('soru ve anlattığın cevapla doğrudan bağlantılı'),
      );
      expect(conceptDirective, contains('Pasajda şöyle deniyor'));
      expect(conceptDirective, contains('Lügat anlamı'));
      expect(
        conceptDirective,
        isNot(contains('"Bediüzzaman Said Nursî Hazretleri",')),
      );
      expect(
        conceptDirective,
        isNot(contains('"Bu merakın çok kıymetli"')),
      );
      expect(conceptDirective, isNot(contains('DOGRUDAN_KAYNAK_UYARISI')));

      final missingDirective =
          LocalLlmGroundedResponder.buildConversationalDirective(
        request: GroundedResponseRequest(
          userText: 'Kuantum bilgisayar hakkında Üstad ne der?',
          detectedThemeCodes: const <String>[],
          verifiedCitations: <VerifiedCitation>[_sampleCitation()],
          approvedEditorCards: const <VerifiedBridgeCard>[],
          responseArchetype: QueryResponseArchetype.everydayConversation,
          hasDirectCorpusMatch: false,
          turnCount: 3,
        ),
        selectedCitationCount: 1,
      );
      expect(missingDirective, contains('DOGRUDAN_KAYNAK_UYARISI'));
      expect(
        missingDirective,
        contains('doğrudan cevabının külliyatta yer almadığını nazikçe'),
      );
    },
  );
}
