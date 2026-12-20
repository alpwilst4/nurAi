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
}
