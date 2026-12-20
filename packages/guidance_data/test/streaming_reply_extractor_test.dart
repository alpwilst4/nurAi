import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:guidance_domain/guidance_domain.dart';
import 'package:test/test.dart';

void main() {
  group('StreamingReplyExtractor', () {
    test('extracts reply incrementally regardless of key order or markdown fences', () {
      final extractor = StreamingReplyExtractor();
      final chunks = <String>[
        '```json\n{"detected_theme_codes":["hastalik_sabir"],"meta":{"nested":[1,2,"ignored \\"reply\\""]},"re',
        'ply":"Kalbin darald',
        r'\u0131\u011f\u0131nda ',
        'Bediüzzaman Said Nursî Hazretleri ',
        r'\"sabır\" vurgusunu yapar.\n\n',
        'İkinci paragraf burada.","cited_passage_ids":["TR-HASTALAR-00001"],"abstain":false}\n```',
      ];

      final previews = <String>[];
      for (final chunk in chunks) {
        final preview = extractor.addChunk(chunk);
        if (preview.isNotEmpty) {
          previews.add(preview);
        }
      }

      expect(extractor.isReplyStarted, isTrue);
      expect(extractor.isReplyFinished, isTrue);
      expect(previews.length, greaterThanOrEqualTo(4));
      expect(previews.first, equals('Kalbin darald'));
      expect(
        extractor.currentPreview,
        equals(
          'Kalbin daraldığında Bediüzzaman Said Nursî Hazretleri "sabır" vurgusunu yapar.\n\n'
          'İkinci paragraf burada.',
        ),
      );
    });

    test('handles escapes split across single-character chunks and surrogate pairs', () {
      final extractor = StreamingReplyExtractor();
      const raw = r'{"reply":"Selam\n\nG\u00fczel\uD83D\uDE4F dostum","abstain":false}';
      for (var i = 0; i < raw.length; i++) {
        extractor.addChunk(raw[i]);
      }
      expect(extractor.isReplyFinished, isTrue);
      expect(extractor.currentPreview, equals('Selam\n\nGüzel🙏 dostum'));
    });

    test('strips inline citation tags and hides incomplete trailing tag fragments mid-stream', () {
      final extractor = StreamingReplyExtractor();
      expect(extractor.addChunk('{"reply":"Sabır nimettir [TR-HAST'), equals('Sabır nimettir'));
      expect(
        extractor.addChunk('ALAR-00001] ve şükür kapısıdır.","abstain":false}'),
        equals('Sabır nimettir ve şükür kapısıdır.'),
      );
    });
  });

  group('LocalLlmGroundedResponder streaming', () {
    const passageText =
        'Ey bîçare hasta! Merak etme, sabret. Senin hastalığın sana dert değil, belki bir nevi dermandır.';
    final passage = Passage(
      id: PassageId('TR-HASTALAR-00001'),
      editionId: 'ED-TR-MAIN',
      workId: 'WORK-HASTALAR',
      workTitle: 'Hastalar Risalesi',
      publisherName: 'Test',
      chapterPath: 'Birinci Deva',
      pageRef: 's. 1',
      seqNo: 1,
      originalText: passageText,
      sha256Utf8: const CitationIntegrityVerifier().computeUtf8Sha256(passageText),
      speakerRole: SpeakerRole.author,
      speakerName: 'Bediüzzaman Said Nursî',
    );
    final citation = VerifiedCitation(passage: passage, retrievalScore: 0.95);
    final editorCard = VerifiedBridgeCard(
      cardId: 'CARD-1',
      themeCode: 'hastalik_sabir',
      titleTr: 'Hastalıkta Sabır',
      summaryStrictTr: 'Hastalık sabır ile şükre vesile olur.',
      citedPassageIds: <PassageId>[PassageId('TR-HASTALAR-00001')],
      reviewer1Id: 'rev-1',
      reviewer2Id: 'rev-2',
    );

    test('streams progressive clean reply previews and locks verified citations at end', () async {
      final engine = _FakeStreamingEngine(const <String>[
        '{"reply":"Yaşadığın yorgunluğu ',
        'samimiyetle anlıyorum. ',
        'Bediüzzaman Said Nursî Hazretleri Hastalar Risalesi\'nde hastalığın sabırla rahmete vesile olduğunu anlatır."',
        ',"detected_theme_codes":["hastalik_sabir"],"cited_passage_ids":["TR-HASTALAR-00001"],"abstain":false}',
      ]);
      final responder = LocalLlmGroundedResponder(engine: engine);
      final emitted = <String>[];

      final res = await responder.composeAnswer(
        GroundedResponseRequest(
          userText: 'Hastalığım yüzünden çok yorgunum.',
          detectedThemeCodes: const <String>['hastalik_sabir'],
          verifiedCitations: <VerifiedCitation>[citation],
          approvedEditorCards: <VerifiedBridgeCard>[editorCard],
          onPartialReply: emitted.add,
        ),
      );

      expect(emitted.length, equals(3));
      expect(emitted[0], equals('Yaşadığın yorgunluğu '));
      expect(emitted[1], equals('Yaşadığın yorgunluğu samimiyetle anlıyorum. '));
      expect(emitted[2], contains('Hastalar Risalesi'));

      expect(res.isSuccess, isTrue);
      final answer = (res as Success<GroundedAnswer, DomainFailure>).value;
      expect(answer, isA<VerifiedBridgeAnswer>());
      final verified = answer as VerifiedBridgeAnswer;
      expect(verified.companionReply, contains('Hastalar Risalesi'));
      expect(verified.verifiedCitations.first.passage.id.value, equals('TR-HASTALAR-00001'));
    });

    test('clears live preview immediately when a banned outside-idea leaks mid-stream', () async {
      final engine = _FakeStreamingEngine(const <String>[
        '{"reply":"Seni anlıyorum. ',
        'Günde on dakika nefes egzersizi ve meditasyon yapabilirsin."',
        ',"cited_passage_ids":["TR-HASTALAR-00001"],"abstain":false}',
      ]);
      final responder = LocalLlmGroundedResponder(engine: engine);
      final emitted = <String>[];

      final res = await responder.composeAnswer(
        GroundedResponseRequest(
          userText: 'Çok daraldım.',
          detectedThemeCodes: const <String>['hastalik_sabir'],
          verifiedCitations: <VerifiedCitation>[citation],
          approvedEditorCards: <VerifiedBridgeCard>[editorCard],
          onPartialReply: emitted.add,
        ),
      );

      // First safe chunk was shown, second chunk triggered real-time suppression & clear ('').
      expect(emitted, equals(<String>['Seni anlıyorum. ', '']));
      expect(res.isSuccess, isTrue);
      final answer = (res as Success<GroundedAnswer, DomainFailure>).value;
      expect(answer, isA<EditorCardOnlyAnswer>());
    });

    test('plain-text-first mode streams from token #1 and hides partial/full <NURAI_META> markers', () {
      final extractor = StreamingReplyExtractor();
      expect(extractor.addChunk('Seni anlıyorum '), 'Seni anlıyorum ');
      expect(extractor.addChunk('güzel dostum. <NURAI_'), 'Seni anlıyorum güzel dostum. ');
      expect(
        extractor.addChunk('META>{"cited_passage_ids":["TR-1"]}</NURAI_META>'),
        'Seni anlıyorum güzel dostum.',
      );
      expect(extractor.isReplyFinished, isTrue);
    });

    test('plain-text-first responder parses <NURAI_META> and <NURAI_ABSTAIN/> cleanly', () async {
      final metaEngine = _FakeStreamingEngine(const <String>[
        'Seni gerçekten anlıyorum, bu imtihan seni çok yormuş olabilir.\n\n',
        'Bediüzzaman Said Nursî Hazretleri sabırla bu yükün hafiflediğini söylüyor.',
        '\n<NURAI_META>{"detected_theme_codes":["hastalik_sabir"],"cited_passage_ids":["TR-HASTALAR-00001"],"abstain":false}</NURAI_META>',
      ]);
      final emitted = <String>[];
      final res = await LocalLlmGroundedResponder(engine: metaEngine).composeAnswer(
        GroundedResponseRequest(
          userText: 'Sabrım tükendi.',
          detectedThemeCodes: const <String>['hastalik_sabir'],
          verifiedCitations: <VerifiedCitation>[citation],
          approvedEditorCards: const <VerifiedBridgeCard>[],
          onPartialReply: emitted.add,
        ),
      );
      expect(res.isSuccess, isTrue);
      final answer = (res as Success<GroundedAnswer, DomainFailure>).value;
      expect(answer, isA<VerifiedBridgeAnswer>());
      expect(emitted.first, startsWith('Seni gerçekten anlıyorum'));
      expect(emitted.any((e) => e.contains('NURAI_META')), isFalse);

      final abstainEngine = _FakeStreamingEngine(const <String>['<NURAI_ABSTAIN/>']);
      final abstainRes =
          await LocalLlmGroundedResponder(engine: abstainEngine).composeAnswer(
        GroundedResponseRequest(
          userText: 'İlgisiz konu',
          detectedThemeCodes: const <String>[],
          verifiedCitations: <VerifiedCitation>[citation],
          approvedEditorCards: const <VerifiedBridgeCard>[],
        ),
      );
      expect(
        (abstainRes as Success<GroundedAnswer, DomainFailure>).value,
        isA<EditorCardOnlyAnswer>(),
      );
    });
  });
}

final class _FakeStreamingEngine
    implements StreamingConversationalInferenceEnginePort {
  _FakeStreamingEngine(this.chunks);

  final List<String> chunks;

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) async =>
      Success<String, DomainFailure>(chunks.join());

  @override
  Future<Result<String, DomainFailure>> generateConversationalJson({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
  }) async =>
      Success<String, DomainFailure>(chunks.join());

  @override
  Future<Result<String, DomainFailure>> generateConversationalJsonStream({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
    required void Function(String rawDelta) onRawDelta,
  }) async {
    final buf = StringBuffer();
    for (final chunk in chunks) {
      buf.write(chunk);
      onRawDelta(chunk);
    }
    return Success<String, DomainFailure>(buf.toString());
  }
}
