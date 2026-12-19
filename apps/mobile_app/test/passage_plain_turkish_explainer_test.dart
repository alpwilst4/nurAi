import 'package:core_domain/core_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:nurai_mobile/features/common/plain_turkish_explanation_box.dart';
import 'package:nurai_mobile/services/passage_plain_turkish_explainer.dart';
import 'package:nurai_mobile/theme/app_theme.dart';

final class _FakeInferenceEngine implements LocalInferenceEnginePort {
  _FakeInferenceEngine(this.response);

  final String response;
  int callCount = 0;

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) async {
    callCount++;
    return Success<String, DomainFailure>(response);
  }
}

final class _FakeConversationalEngine
    implements ConversationalInferenceEnginePort {
  _FakeConversationalEngine(this.response);

  String response;
  int callCount = 0;
  int? lastMaxOutputTokens;
  String? lastSystemInstruction;

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) async {
    callCount++;
    lastMaxOutputTokens = maxOutputTokens;
    lastSystemInstruction = systemInstruction;
    return Success<String, DomainFailure>(response);
  }

  @override
  Future<Result<String, DomainFailure>> generateConversationalJson({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
  }) async {
    callCount++;
    lastMaxOutputTokens = maxOutputTokens;
    lastSystemInstruction = systemInstruction;
    return Success<String, DomainFailure>(response);
  }
}

Passage _samplePassage(String id, String text) {
  return Passage(
    id: PassageId(id),
    editionId: 'ED-SYN-TR-01',
    workId: 'WORK-SOZLER',
    workTitle: 'Sözler',
    publisherName: 'Test',
    chapterPath: 'Ümit ve Yeis',
    seqNo: 1,
    pageRef: 's. 1',
    originalText: text,
    sha256Utf8: Sha256Hex('a' * 64),
    speakerRole: SpeakerRole.author,
    speakerName: 'Bediüzzaman Said Nursî',
  );
}

void main() {
  test(
    'PassagePlainTurkishExplainer produces closed-world plain Turkish summary from trained claims schema, lexicon terms, and caches result',
    () async {
      final engine = _FakeInferenceEngine(
        '{"detected_theme_codes":[],"claims":[{"claim_type":"passage_summary","text":"Bu bölümde umutsuzluğun insanın gayretini kırdığı, ümit ve tevekkül ile hareket edilmesi gerektiği anlatılır.","cited_passage_ids":["SYN-TR-TEST-01"],"contains_personal_verdict":false}],"abstain":false}',
      );
      final repo = SyntheticCorpusRepository();
      final explainer = PassagePlainTurkishExplainer(
        inferenceEngine: engine,
        lexiconPort: repo,
      );

      final passage = _samplePassage(
        'SYN-TR-TEST-01',
        "Ye's en dehşetli bir hastalıktır; tevekkül ve sabır ise insanı ümide kavuşturur.",
      );

      final first = await explainer.explainPassage(passage, useLocalAi: true);
      expect(first.isFromLocalAi, isTrue);
      expect(first.plainTurkishSummary, contains('umutsuzluğun'));
      expect(first.lexiconTerms, isNotEmpty);
      expect(engine.callCount, equals(1));

      // Second call hits in-memory cache without re-running local LLM
      final second = await explainer.explainPassage(passage, useLocalAi: true);
      expect(second.plainTurkishSummary, equals(first.plainTurkishSummary));
      expect(engine.callCount, equals(1));
    },
  );

  test(
    'PassagePlainTurkishExplainer rejects outside therapy/advice leaks via ClosedWorldEntailmentGate while preserving lexicon terms',
    () async {
      final leakingEngine = _FakeInferenceEngine(
        '{"plain_turkish":"Her gün nefes egzersizi ve mindfulness yapıp terapist desteği almalısın."}',
      );
      final repo = SyntheticCorpusRepository();
      final explainer = PassagePlainTurkishExplainer(
        inferenceEngine: leakingEngine,
        lexiconPort: repo,
      );

      final passage = _samplePassage(
        'SYN-TR-TEST-02',
        "Ye's ve ümitsizlik kalbi daraltır; tevekkül ile huzur bulunur.",
      );

      final res = await explainer.explainPassage(passage, useLocalAi: true);
      expect(res.isFromLocalAi, isFalse);
      expect(res.plainTurkishSummary, isNull);
      expect(res.lexiconTerms, isNotEmpty);
    },
  );

  test(
    'PassagePlainTurkishExplainer offline mode skips local LLM and still returns lexicon glosses',
    () async {
      final engine = _FakeInferenceEngine('{"plain_turkish":"unused"}');
      final repo = SyntheticCorpusRepository();
      final explainer = PassagePlainTurkishExplainer(
        inferenceEngine: engine,
        lexiconPort: repo,
      );

      final passage = _samplePassage(
        'SYN-TR-TEST-03',
        'Tevekkül, sebeplere sarıldıktan sonra neticeyi Allah\'a bırakmaktır.',
      );

      final res = await explainer.explainPassage(passage, useLocalAi: false);
      expect(engine.callCount, equals(0));
      expect(res.isFromLocalAi, isFalse);
      expect(res.plainTurkishSummary, isNull);
      expect(res.lexiconTerms.any((e) => e.headword == 'tevekkül'), isTrue);
    },
  );

  test(
    'Conversational explainer parses multi-paragraph explanation, key points, daily reflection, deduplicates glossary, strips leaky fields, and honors forceRefresh',
    () async {
      final engine = _FakeConversationalEngine(
        '{"plain_turkish":"İlk paragraf: Bediüzzaman burada umutsuzluğun insanın iç enerjisini nasıl tükettiğini bir temsil üzerinden açıklar.\\n\\nİkinci paragraf: Tevekkül ise sebepleri terk etmek değil, elinden geleni yaptıktan sonra kalbi güvenle teslim etmektir.",'
        '"key_points":["Umutsuzluk gayreti kırar.","Tevekkül tembellik değil, sebeplerden sonra güvenmektir.","Mindfulness ve nefes egzersizi yapılmalıdır."],'
        '"daily_reflection":"Her gün terapist desteği almalısın.",'
        '"word_glosses":[{"term":"tevekkül","meaning":"duplicate_ignored"},{"term":"gayret","meaning":"çaba ve azim"}]}',
      );
      final repo = SyntheticCorpusRepository();
      final explainer = PassagePlainTurkishExplainer(
        inferenceEngine: engine,
        lexiconPort: repo,
      );

      final passage = _samplePassage(
        'SYN-TR-CONV-01',
        "Ye's en dehşetli bir hastalıktır; tevekkül ve gayret insanı ümide kavuşturur.",
      );

      final first = await explainer.explainPassage(passage, useLocalAi: true);
      expect(first.isFromLocalAi, isTrue);
      expect(engine.lastMaxOutputTokens, greaterThanOrEqualTo(900));
      expect(engine.lastSystemInstruction, isNot(contains('2 ila 3 kısa cümlede')));
      expect(first.plainTurkishSummary, contains('İlk paragraf'));
      expect(first.plainTurkishSummary, contains('İkinci paragraf'));
      // Leaky key point stripped while valid bullets survive
      expect(first.keyPoints.length, equals(2));
      expect(first.keyPoints.any((p) => p.contains('Mindfulness')), isFalse);
      // Leaky reflection stripped individually without dropping clean summary
      expect(first.dailyReflection, isNull);
      // Duplicate offline term "tevekkül" skipped; new term "gayret" kept
      expect(first.extraGlossary.map((e) => e.term), equals(<String>['gayret']));
      expect(engine.callCount, equals(1));

      // Cache hit without forceRefresh
      await explainer.explainPassage(passage, useLocalAi: true);
      expect(engine.callCount, equals(1));

      // Clean refresh replaces cached explanation
      engine.response =
          '{"plain_turkish":"Yenilenen ilk paragraf: Pasaj kalbe ümit veren hikmetli bir dengeyi hatırlatır.\\n\\nYenilenen ikinci paragraf: Gayret ve teslimiyet birlikte yürür.",'
          '"key_points":["Ümit ve gayret ayrılmaz."],'
          '"daily_reflection":"Zor anlarda elinden geleni yaptıktan sonra neticeyi emniyetle beklemek gönlü ferahlatır.",'
          '"word_glosses":[]}';
      final refreshed = await explainer.explainPassage(
        passage,
        useLocalAi: true,
        forceRefresh: true,
      );
      expect(engine.callCount, equals(2));
      expect(refreshed.plainTurkishSummary, contains('Yenilenen ilk paragraf'));
      expect(refreshed.dailyReflection, contains('gönlü ferahlatır'));
    },
  );

  for (final size in <Size>[const Size(320, 568), const Size(390, 844)]) {
    testWidgets(
      'PlainTurkishExplanationBox renders deep multi-paragraph sections and opens glossary sheet with zero overflow at ${size.width.toInt()}x${size.height.toInt()}',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        var refreshTapped = 0;
        final explanation = PlainTurkishExplanation(
          passageId: PassageId('SYN-TR-BOX-01'),
          plainTurkishSummary:
              'Birinci paragraf: Bu bölümdeki temsil insanın zorluk anında nasıl bakış açısını genişletebileceğini sade bir dille açar.\n\n'
              'İkinci paragraf: Sabır ve tevekkül pasif bekleyiş değil, gönül huzuruyla yol almaktır.',
          keyPoints: <String>[
            'Temsil, soyut hakikati anlaşılır kılar.',
            'Sebeplere sarılmak tevekkülün ilk adımıdır.',
          ],
          dailyReflection:
              'Günlük telaş içinde kontrol edemediğin sonuçlara saplanmadan kendi payına düşen gayrete odaklanmanı hatırlatır.',
          lexiconTerms: <LexiconEntry>[
            LexiconEntry(
              entryId: 'lex-1',
              headword: 'tevekkül',
              shortGloss: 'sebeplere sarıldıktan sonra Allah’a güvenme',
              sourceLicense: 'synthetic',
            ),
          ],
          extraGlossary: <PlainGlossaryItem>[
            PlainGlossaryItem(
              term: 'gayret',
              meaning: 'samimi çaba ve azim gösterme',
            ),
          ],
          isFromLocalAi: true,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppThemeBuilder.build(const ReadingSettings()),
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: PlainTurkishExplanationBox(
                  explanation: explanation,
                  onRefresh: () => refreshTapped++,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Öne Çıkan Noktalar'), findsOneWidget);
        expect(find.text('Hayata Yansıması'), findsOneWidget);
        expect(find.textContaining('Birinci paragraf'), findsOneWidget);
        expect(find.textContaining('İkinci paragraf'), findsOneWidget);

        await tester.tap(find.byTooltip('Açıklamayı Yenile'));
        await tester.pump();
        expect(refreshTapped, equals(1));

        // Tap AI glossary chip -> opens meaning bottom sheet cleanly
        await tester.ensureVisible(find.textContaining('gayret:'));
        await tester.tap(find.textContaining('gayret:'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('samimi çaba ve azim gösterme'), findsOneWidget);
      },
    );
  }
}
