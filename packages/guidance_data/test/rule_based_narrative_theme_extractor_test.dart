import 'package:corpus_domain/corpus_domain.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:test/test.dart';

void main() {
  const extractor = RuleBasedNarrativeThemeExtractor();

  const themes = <SituationTheme>[
    SituationTheme(
      themeCode: 'gecim_rizik_kaygisi',
      parentCategory: 'ekonomi',
      displayTitleTr: 'Geçim ve Rızık Kaygısı',
      risaleConcepts: <String>['rizik', 'iktisat'],
      triggerKeywordsNormalized: <String>['gecim', 'rizik', 'para sikintisi'],
    ),
    SituationTheme(
      themeCode: 'affetme_husumet',
      parentCategory: 'iliskiler',
      displayTitleTr: 'Affetme ve Husumet',
      risaleConcepts: <String>['uhuvvet'],
      triggerKeywordsNormalized: <String>['kin', 'ofke', 'affedemiyorum'],
    ),
    SituationTheme(
      themeCode: 'olum_korkusu_beka',
      parentCategory: 'olum',
      displayTitleTr: 'Ölüm Korkusu',
      risaleConcepts: <String>['beka'],
      triggerKeywordsNormalized: <String>['olum', 'ecel', 'kabir'],
    ),
    SituationTheme(
      themeCode: 'vatan_millet_birlik',
      parentCategory: 'toplum',
      displayTitleTr: 'Birlik ve İttihad',
      risaleConcepts: <String>['ittihad'],
      triggerKeywordsNormalized: <String>['birlik', 'ittihad'],
    ),
    SituationTheme(
      themeCode: 'hastalik_sabir',
      parentCategory: 'saglik',
      displayTitleTr: 'Hastalık ve Sabır',
      risaleConcepts: <String>['sifa'],
      triggerKeywordsNormalized: <String>['hastalik', 'hasta'],
    ),
    SituationTheme(
      themeCode: 'sabir_musibet',
      parentCategory: 'imtihan',
      displayTitleTr: 'Sabır ve Musibet',
      risaleConcepts: <String>['sabir'],
      triggerKeywordsNormalized: <String>['sabir', 'musibet'],
    ),
    SituationTheme(
      themeCode: 'yas_vefat_ayrilik',
      parentCategory: 'olum',
      displayTitleTr: 'Yas ve Vefat',
      risaleConcepts: <String>['taziye'],
      triggerKeywordsNormalized: <String>['oldu', 'vefat', 'yas'],
    ),
  ];

  test('avoids mid-word and stopword false positives (kin/sikintisi, ecel/geceleri, birlik/birlikte)', () async {
    final rizikHits = await extractor.extractThemeCodes(
      userText: 'Geçim sıkıntısı yüzünden geceleri uyuyamıyorum, rızık daralıyor.',
      availableThemes: themes,
    );
    expect(rizikHits, contains('gecim_rizik_kaygisi'));
    expect(rizikHits, isNot(contains('affetme_husumet')));
    expect(rizikHits, isNot(contains('olum_korkusu_beka')));

    final birlikHits = await extractor.extractThemeCodes(
      userText: 'Risale-i Nur ile birlikte nefes egzersizi önerir misin?',
      availableThemes: themes,
    );
    expect(birlikHits, isNot(contains('vatan_millet_birlik')));
  });

  test('matches Turkish inflected stems (hastalığım -> hastalik, sabrım -> sabir, öldü -> oldu)', () async {
    final sickHits = await extractor.extractThemeCodes(
      userText: 'Uzun süredir devam eden hastalığım yüzünden sabrım tükeniyor.',
      availableThemes: themes,
    );
    expect(sickHits, containsAll(<String>['hastalik_sabir', 'sabir_musibet']));

    final griefHits = await extractor.extractThemeCodes(
      userText: 'Yakınım dün öldü, çok üzgünüm.',
      availableThemes: themes,
    );
    expect(griefHits, contains('yas_vefat_ayrilik'));
  });
}
