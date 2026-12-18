import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:test/test.dart';

void main() {
  const verifier = CitationIntegrityVerifier();

  group('CitationIntegrityVerifier (Benchmark R09)', () {
    test('accepts unmodified canonical passage matching UTF-8 SHA-256', () {
      const text = 'Tevekkül sebepleri reddetmek değil, neticeyi bırakmaktır.';
      final passage = Passage(
        id: PassageId('SYN-001'),
        editionId: 'ED-01',
        workId: 'W-01',
        workTitle: 'Test',
        publisherName: 'Synthetic',
        chapterPath: 'Bölüm 1',
        seqNo: 1,
        pageRef: 's. 1',
        originalText: text,
        sha256Utf8: verifier.computeUtf8Sha256(text),
        speakerRole: SpeakerRole.author,
        speakerName: 'Test',
      );

      final result = verifier.verifyPassage(passage);
      expect(result.isSuccess, isTrue);
      expect(
        verifier.matchesVerbatim(
          canonicalPassage: passage,
          candidateQuote: text,
        ),
        isTrue,
      );
    });

    test('R09: rejects quote when single word "değil" is removed', () {
      const original = 'Tevekkül sebepleri reddetmek değil, neticeyi bırakmaktır.';
      const tampered = 'Tevekkül sebepleri reddetmek , neticeyi bırakmaktır.';

      final passage = Passage(
        id: PassageId('SYN-001'),
        editionId: 'ED-01',
        workId: 'W-01',
        workTitle: 'Test',
        publisherName: 'Synthetic',
        chapterPath: 'Bölüm 1',
        seqNo: 1,
        pageRef: 's. 1',
        originalText: original,
        sha256Utf8: verifier.computeUtf8Sha256(original),
        speakerRole: SpeakerRole.author,
        speakerName: 'Test',
      );

      expect(
        verifier.matchesVerbatim(
          canonicalPassage: passage,
          candidateQuote: tampered,
        ),
        isFalse,
      );

      final corruptedPassage = Passage(
        id: passage.id,
        editionId: passage.editionId,
        workId: passage.workId,
        workTitle: passage.workTitle,
        publisherName: passage.publisherName,
        chapterPath: passage.chapterPath,
        seqNo: passage.seqNo,
        pageRef: passage.pageRef,
        originalText: tampered,
        sha256Utf8: passage.sha256Utf8,
        speakerRole: passage.speakerRole,
        speakerName: passage.speakerName,
      );

      expect(verifier.verifyPassage(corruptedPassage).isFailure, isTrue);
    });
  });
}
