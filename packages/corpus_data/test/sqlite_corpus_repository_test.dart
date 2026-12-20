import 'dart:io';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:test/test.dart';

void main() {
  late SqliteCorpusRepository repo;
  const verifier = CitationIntegrityVerifier();

  setUp(() {
    final dbPath = _resolveSyntheticPackPath();
    repo = SqliteCorpusRepository.openReadOnly(dbPath);
  });

  tearDown(() {
    repo.close();
  });

  test('lists licensed works and passages from real signed SQLite pack', () async {
    final worksRes = await repo.listWorks();
    expect(worksRes.isSuccess, isTrue);
    final works = (worksRes as Success<List<WorkSummary>, DomainFailure>).value;
    expect(works.length, greaterThanOrEqualTo(2));

    final passagesRes = await repo.listPassagesForWork(works.first.workId);
    expect(passagesRes.isSuccess, isTrue);
    final passages = (passagesRes as Success<List<Passage>, DomainFailure>).value;
    expect(passages, isNotEmpty);

    // Every passage read from disk must pass UTF-8 SHA-256 verification
    for (final p in passages) {
      expect(verifier.verifyPassage(p).isSuccess, isTrue);
    }
  });

  test('FTS5 + lexicon synonym expansion finds "ye\'s" passage when user searches "umutsuzluk"', () async {
    final res = await repo.searchPassages(
      query: 'umutsuzluk',
      themeCodes: const <String>[],
      limit: 5,
    );
    expect(res.isSuccess, isTrue);
    final hits = (res as Success<List<VerifiedCitation>, DomainFailure>).value;
    expect(hits, isNotEmpty);
    expect(hits.first.passage.id.value, 'SYN-TR-YEIS-001');
  });

  test('Turkish stopword filtering + morphological stem expansion resolves inflected narrative query', () async {
    final res = await repo.searchPassages(
      query: 'Uzun süredir devam eden umutsuzluğum yüzünden ne yapmalıyım?',
      themeCodes: const <String>[],
      limit: 5,
    );
    expect(res.isSuccess, isTrue);
    final hits = (res as Success<List<VerifiedCitation>, DomainFailure>).value;
    expect(hits, isNotEmpty);
    expect(hits.first.passage.id.value, 'SYN-TR-YEIS-001');
  });

  test('situation graph + bridge cards return dual-reviewed cards for narrative theme', () async {
    final themesRes = await repo.getAllThemes();
    expect(themesRes.isSuccess, isTrue);
    final themes = (themesRes as Success<List<SituationTheme>, DomainFailure>).value;
    expect(
      themes.any((t) => t.themeCode == 'umutsuzluk_basarisizlik'),
      isTrue,
    );

    final cardsRes = await repo.getActiveCardsForThemes(
      const <String>['umutsuzluk_basarisizlik'],
    );
    expect(cardsRes.isSuccess, isTrue);
    final cards =
        (cardsRes as Success<List<VerifiedBridgeCard>, DomainFailure>).value;
    expect(cards.length, 1);
    expect(cards.first.cardId, 'CARD-YEIS-001');
  });

  test('lexicon lookup resolves synonym "umutsuzluk" to "ye\'s" entry', () async {
    final res = await repo.lookupTerm('umutsuzluk');
    expect(res.isSuccess, isTrue);
    final entries = (res as Success<List<LexiconEntry>, DomainFailure>).value;
    expect(entries, isNotEmpty);
    expect(entries.first.headword, "ye's");
    expect(entries.first.ottomanScript, 'يأس');
  });

  test('3-way RRF fuses INT8 vector similarity (fuzzy typo "tevekkul" -> "tevekl") without mixing model revs', () async {
    final vecRepo = SqliteCorpusRepository.openReadOnly(
      _resolveSyntheticPackPath(),
      queryEmbedder: const HashedTrigramInt8Embedder(),
    );
    addTearDown(vecRepo.close);

    // Deliberately typoed query where exact FTS fails, INT8 trigram cosine catches it
    final res = await vecRepo.searchPassages(
      query: 'tevekl iktsat rahmt',
      themeCodes: const <String>[],
      limit: 3,
    );
    expect(res.isSuccess, isTrue);
    final hits = (res as Success<List<VerifiedCitation>, DomainFailure>).value;
    expect(hits, isNotEmpty);
    expect(hits.first.passage.id.value, 'SYN-TR-RIZK-003');
  });

  test('PassageAlignmentPort returns approved EN & AR RTL alignments from real SQLite pack', () async {
    final res = await repo.getApprovedAlignments(
      sourcePassageId: PassageId('SYN-TR-YEIS-001'),
    );
    expect(res.isSuccess, isTrue);
    final alignments =
        (res as Success<List<AlignedTranslation>, DomainFailure>).value;
    expect(alignments.length, 2);

    final ar = alignments.firstWhere((a) => a.targetLangCode == 'ar');
    final en = alignments.firstWhere((a) => a.targetLangCode == 'en');
    expect(ar.isRtl, isTrue);
    expect(en.isRtl, isFalse);
    expect(ar.targetText, contains('اليأس'));
  });

  test('language isolation separates TR/AR/EN works and passages and scans lexicon terms', () async {
    final trWorksRes = await repo.listWorks(langCode: 'tr');
    final trWorks = (trWorksRes as Success<List<WorkSummary>, DomainFailure>).value;
    expect(trWorks, isNotEmpty);
    expect(trWorks.every((w) => w.langCode == 'tr'), isTrue);

    final workId = trWorks.first.workId;
    final langsRes = await repo.listAvailableLanguagesForWork(workId);
    final langs = (langsRes as Success<List<String>, DomainFailure>).value;
    expect(langs, contains('tr'));

    // Passing langCode: 'tr' strictly isolates Turkish passages; default (null) also never mixes languages
    final trPassagesRes = await repo.listPassagesForWork(workId, langCode: 'tr');
    final trPassages = (trPassagesRes as Success<List<Passage>, DomainFailure>).value;
    final defaultPassagesRes = await repo.listPassagesForWork(workId);
    final defaultPassages = (defaultPassagesRes as Success<List<Passage>, DomainFailure>).value;
    expect(trPassages, isNotEmpty);
    expect(defaultPassages.length, equals(trPassages.length));

    final termsRes = await repo.findTermsInText(
      "Ye's ve ümitsizlik yerine tevekkül ile sabır göstermek esastır.",
    );
    final terms = (termsRes as Success<List<LexiconEntry>, DomainFailure>).value;
    expect(terms.map((t) => t.headword.toLowerCase()), contains("ye's"));
  });

  test('excludePassageIds pages to unseen passages without repeating already-shown ones', () async {
    final firstRes = await repo.searchPassages(
      query: 'umutsuzluk sabır tevekkül',
      themeCodes: const <String>[
        'umutsuzluk_basarisizlik',
        'gecim_rizik_kaygisi',
      ],
      limit: 1,
      langCode: 'tr',
    );
    final firstHits = (firstRes as Success<List<VerifiedCitation>, DomainFailure>).value;
    expect(firstHits.length, equals(1));
    final firstId = firstHits.first.passage.id;

    final secondRes = await repo.searchPassages(
      query: 'umutsuzluk sabır tevekkül',
      themeCodes: const <String>[
        'umutsuzluk_basarisizlik',
        'gecim_rizik_kaygisi',
      ],
      limit: 5,
      langCode: 'tr',
      excludePassageIds: <PassageId>{firstId},
    );
    final secondHits = (secondRes as Success<List<VerifiedCitation>, DomainFailure>).value;
    expect(secondHits, isNotEmpty);
    expect(secondHits.any((c) => c.passage.id == firstId), isFalse);
  });

  test('unlocks non-canonical AR/EN editions without duplicating canonical TR editions', () async {
    final worksRes = await repo.listWorks();
    final works = (worksRes as Success<List<WorkSummary>, DomainFailure>).value;
    final workLangPairs = works.map((w) => '${w.workId}:${w.langCode}').toList();
    expect(workLangPairs.length, equals(workLangPairs.toSet().length));
    expect(works.any((w) => w.langCode == 'tr'), isTrue);
    expect(works.any((w) => w.langCode == 'ar'), isTrue);
    expect(works.any((w) => w.langCode == 'en'), isTrue);

    final langsRes = await repo.listAvailableLanguagesForWork('SYN-WORK-01');
    final langs = (langsRes as Success<List<String>, DomainFailure>).value;
    expect(langs, containsAll(<String>['tr', 'ar', 'en']));

    final arSearch = await repo.searchPassages(
      query: 'اليأس',
      themeCodes: const <String>[],
      langCode: 'ar',
      limit: 5,
    );
    expect(arSearch.isSuccess, isTrue);

    final scopedSearch = await repo.searchPassages(
      query: 'mantik olmayan genel soru',
      themeCodes: const <String>[],
      workIds: const <String>{'SYN-WORK-01'},
      langCode: 'tr',
      limit: 2,
    );
    final scopedHits =
        (scopedSearch as Success<List<VerifiedCitation>, DomainFailure>).value;
    expect(scopedHits, isNotEmpty);
    expect(scopedHits.every((c) => c.passage.workId == 'SYN-WORK-01'), isTrue);

    final parallelRes = await repo.getHighConfidenceParallelPassages(
      sourcePassageId: PassageId('SYN-TR-YEIS-001'),
      targetLangCode: 'ar',
      minConfidence: 0.90,
    );
    final parallels =
        (parallelRes as Success<List<AlignedTranslation>, DomainFailure>).value;
    expect(parallels, isNotEmpty);
    expect(parallels.first.targetLangCode, equals('ar'));
  });
}

String _resolveSyntheticPackPath() {
  var current = Directory.current;
  for (var i = 0; i < 4; i++) {
    final candidate = File(
      '${current.path}${Platform.pathSeparator}services${Platform.pathSeparator}corpus-packager${Platform.pathSeparator}out${Platform.pathSeparator}synthetic-tr-test-v1.db',
    );
    if (candidate.existsSync()) return candidate.path;
    current = current.parent;
  }
  throw StateError('synthetic-tr-test-v1.db not found; run pnpm run build-synthetic-pack first.');
}
