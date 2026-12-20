import 'package:guidance_domain/guidance_domain.dart';
import 'package:test/test.dart';

void main() {
  const detector = WorkAndLanguageTargetDetector();

  test('detects specific Risale-i Nur works across Turkish, Arabic, and English', () {
    expect(
      detector.detect("Ta'lîkât'ta mantık hakkında ne anlatılıyor?").workIds,
      contains('WORK-TALIKAT'),
    );
    expect(
      detector.detect('Büyük Cevşen duasında hangi temalar var?').workIds,
      contains('WORK-BUYUK-CEVSEN'),
    );
    expect(
      detector.detect("İşârâtü'l-İ'câz'da Fatiha tefsiri nasıldır?").workIds,
      contains('WORK-I-SARAT-UL-I-CAZ'),
    );
    expect(
      detector.detect('Mesnevî-i Nûriye ne anlatıyor?').workIds,
      contains('WORK-MESNEVI-I-NURIYE'),
    );
    expect(
      detector.detect('Hastalar Risalesi sabır konusunda ne der?').workIds,
      contains('WORK-HASTALAR-RISALESI'),
    );
    expect(
      detector.detect('Sözler kitabında haşir meselesi').workIds,
      contains('WORK-SOZLER'),
    );
    expect(
      detector.detect('Küçük Sözler hakkında bilgi ver').workIds,
      equals(<String>{'WORK-KUCUK-SOZLER'}),
    );
  });

  test('detects preferred language for Arabic-only, English-only, and multilingual queries', () {
    final sireTarget = detector.detect('Sîre-i Zâtiye hakkında bilgi ver');
    expect(sireTarget.workIds, contains('WORK-SIRE-ZATIYE'));
    expect(sireTarget.preferredLangCode, equals('ar'));

    final gleamsTarget = detector.detect('Gleams of Truth ne anlatıyor?');
    expect(gleamsTarget.workIds, contains('WORK-GLEAMS-OF-TRUTH'));
    expect(gleamsTarget.preferredLangCode, equals('en'));

    final arQueryTarget = detector.detect('ما معنى الصبر واليأس في رسائل النور؟');
    expect(arQueryTarget.preferredLangCode, equals('ar'));

    final enQueryTarget = detector.detect('What does Said Nursi say about patience and despair?');
    expect(enQueryTarget.preferredLangCode, equals('en'));

    final explicitArTarget = detector.detect('Onuncu Söz Arapça metnini göster');
    expect(explicitArTarget.workIds, contains('WORK-SOZLER'));
    expect(explicitArTarget.preferredLangCode, equals('ar'));
    expect(explicitArTarget.explicitOriginalScriptRequested, isTrue);

    final defaultTrTarget = detector.detect('Sabır ve tevekkül hakkında ne tavsiye edilir?');
    expect(defaultTrTarget.workIds, isEmpty);
    expect(defaultTrTarget.preferredLangCode, equals('tr'));
  });

  test('resolves digit and Turkish word ordinals (1..100) to workIds and chapterFilters without conflating curation counts', () {
    final secondLetter = detector.detect('2. mektuptan bir şeyler anlatır mısın?');
    expect(secondLetter.workIds, contains('WORK-MEKTUBAT'));
    expect(secondLetter.chapterFilters, equals(<String>['ikinci mektup|2 mektup']));

    final secondLetterGenitive = detector.detect('2. mektubun ana konusu nedir?');
    expect(secondLetterGenitive.workIds, contains('WORK-MEKTUBAT'));
    expect(secondLetterGenitive.chapterFilters, equals(<String>['ikinci mektup|2 mektup']));

    final sixteenthFirstPoint = detector.detect('16. Mektup 1. Nokta ne anlatıyor?');
    expect(sixteenthFirstPoint.workIds, contains('WORK-MEKTUBAT'));
    expect(
      sixteenthFirstPoint.chapterFilters,
      equals(<String>['on altinci mektup|16 mektup', 'birinci nokta|1 nokta']),
    );

    final wordOrdinalDeva = detector.detect("Yirmi Beşinci Lem'a İkinci Deva'da ne diyor?");
    expect(wordOrdinalDeva.workIds, contains('WORK-LEM-ALAR'));
    expect(
      wordOrdinalDeva.chapterFilters,
      equals(<String>['yirmi besinci lema|25 lema', 'ikinci deva|2 deva']),
    );

    final cevsenBab = detector.detect('2. Bâb hangi isimleri zikreder?');
    expect(cevsenBab.workIds, contains('WORK-BUYUK-CEVSEN'));
    expect(
      cevsenBab.chapterFilters,
      equals(<String>['ikinci bab|2 bab|الباب 2']),
    );

    // Bare cardinal count in a curation prompt ("en güzel 3 söz ver") must NOT be treated as 3. Söz!
    final curationCountQuery = detector.detect('bu kitapta en güzel 3 söz ver');
    expect(curationCountQuery.chapterFilters, isEmpty);
  });
}
