import 'package:core_domain/core_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:nurai_mobile/services/passage_plain_turkish_explainer.dart';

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
}
