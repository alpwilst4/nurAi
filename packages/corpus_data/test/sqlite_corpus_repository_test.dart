import 'dart:io';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:sqlite3/sqlite3.dart';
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

  test('matchesChapterFilters enforces strict segment boundaries (2 != 12/22) and sampleDiversePassages diversifies works/chapters', () async {
    const normalizer = TurkishTextNormalizer();
    expect(
      normalizer.matchesChapterFilters(
        'İkinci Mektup',
        const <String>['ikinci mektup|2 mektup'],
      ),
      isTrue,
    );
    expect(
      normalizer.matchesChapterFilters(
        'On İkinci Mektup',
        const <String>['ikinci mektup|2 mektup'],
      ),
      isFalse,
    );
    expect(
      normalizer.matchesChapterFilters(
        'Yirmi İkinci Mektup',
        const <String>['ikinci mektup|2 mektup'],
      ),
      isFalse,
    );
    expect(
      normalizer.matchesChapterFilters(
        'On Altıncı Mektup / Birinci Nokta',
        const <String>['on altinci mektup|16 mektup', 'birinci nokta|1 nokta'],
      ),
      isTrue,
    );
    expect(
      normalizer.matchesChapterFilters(
        'On Altıncı Mektup / On Birinci Nokta',
        const <String>['on altinci mektup|16 mektup', 'birinci nokta|1 nokta'],
      ),
      isFalse,
    );
    expect(
      normalizer.matchesChapterFilters(
        'Büyük Cevşen / 2. Bâb',
        const <String>['ikinci bab|2 bab|الباب 2'],
      ),
      isTrue,
    );
    expect(
      normalizer.matchesChapterFilters(
        'Büyük Cevşen / 12. Bâb',
        const <String>['ikinci bab|2 bab|الباب 2'],
      ),
      isFalse,
    );

    final mixedSampleRes = await repo.sampleDiversePassages(
      count: 3,
      langCode: 'tr',
      seed: 42,
    );
    final mixedSample =
        (mixedSampleRes as Success<List<VerifiedCitation>, DomainFailure>)
            .value;
    expect(mixedSample, isNotEmpty);
    final mixedWorkIds = mixedSample.map((c) => c.passage.workId).toSet();
    expect(mixedWorkIds.length, equals(mixedSample.length));

    final v3Path = _resolveOptionalV3PackPath();
    if (v3Path != null) {
      final v3Repo = SqliteCorpusRepository.openReadOnly(v3Path);
      try {
        final secondLetterRes = await v3Repo.searchPassages(
          query: '2. mektuptan bir şeyler anlat',
          themeCodes: const <String>[],
          workIds: const <String>{'WORK-MEKTUBAT'},
          chapterFilters: const <String>['ikinci mektup|2 mektup'],
          langCode: 'tr',
          limit: 5,
        );
        final secondLetterHits =
            (secondLetterRes as Success<List<VerifiedCitation>, DomainFailure>)
                .value;
        expect(secondLetterHits, isNotEmpty);
        expect(
          secondLetterHits.every(
            (c) =>
                c.passage.chapterPath.startsWith('İkinci Mektup') &&
                !c.passage.chapterPath.contains('On İkinci') &&
                !c.passage.chapterPath.contains('Yirmi İkinci'),
          ),
          isTrue,
        );

        final mixedV3Res = await v3Repo.sampleDiversePassages(
          count: 4,
          langCode: 'tr',
          seed: 7,
        );
        final mixedV3 =
            (mixedV3Res as Success<List<VerifiedCitation>, DomainFailure>)
                .value;
        expect(mixedV3.length, equals(4));
        expect(mixedV3.map((c) => c.passage.workId).toSet().length, equals(4));

        final mektubatCuratedRes = await v3Repo.sampleDiversePassages(
          count: 3,
          workIds: const <String>{'WORK-MEKTUBAT'},
          langCode: 'tr',
          seed: 11,
        );
        final mektubatCurated = (mektubatCuratedRes
                as Success<List<VerifiedCitation>, DomainFailure>)
            .value;
        expect(mektubatCurated.length, equals(3));
        expect(
          mektubatCurated.every((c) => c.passage.workId == 'WORK-MEKTUBAT'),
          isTrue,
        );
        expect(
          mektubatCurated.map((c) => c.passage.chapterPath).toSet().length,
          equals(3),
        );
      } finally {
        v3Repo.close();
      }
    }
  });

  test('strips inflected author names and bridges modern Turkish doctrinal queries to Risale terms', () async {
    const normalizer = TurkishTextNormalizer();

    final gunahCore = normalizer.tokenizeCoreTerms(
      "Said Nursî'ye göre en büyük günahlar nedir?",
    );
    expect(gunahCore, isNot(contains('said')));
    expect(gunahCore, isNot(contains('nursiye')));
    expect(gunahCore, isNot(contains('nursi')));
    expect(gunahCore, contains('buyuk'));
    expect(gunahCore.any((t) => t.startsWith('gunah')), isTrue);

    final sunnetCore = normalizer.tokenizeCoreTerms(
      "Bediüzzaman'a göre ve Üstad'ın düşüncelerine göre sünnet nedir?",
    );
    expect(sunnetCore, isNot(contains('bediuzzaman')));
    expect(sunnetCore, isNot(contains('bediuzzamana')));
    expect(sunnetCore, isNot(contains('ustad')));
    expect(sunnetCore, isNot(contains('ustadin')));
    expect(sunnetCore, isNot(contains('dusuncelerine')));
    expect(sunnetCore, contains('sunnet'));

    final gunahBridge = normalizer.expandConceptualRisaleTerms(
      "Said Nursî'ye göre en büyük günahlar nedir?",
    );
    expect(gunahBridge, containsAll(<String>['kebair', 'masiyet', 'takva']));

    final detachedSunnetCore = normalizer.tokenizeCoreTerms(
      'Said Nursi ye gore sunnetlere neden uyulmalidir?',
    );
    expect(detachedSunnetCore, isNot(contains('said')));
    expect(detachedSunnetCore, isNot(contains('nursi')));
    expect(detachedSunnetCore, isNot(contains('ye')));
    expect(detachedSunnetCore.any((t) => t.startsWith('sunnet')), isTrue);

    final sunnetBridge = normalizer.expandConceptualRisaleTerms(
      'Said Nursi ye gore sunnetlere neden uyulmalidir?',
    );
    expect(
      sunnetBridge,
      containsAll(<String>['sunnet', 'seniyye', 'muhabbetullah', 'ittiba']),
    );

    // Verify in-memory SQLite ranks doctrinal kebâir passage ahead of Lahika mentioning Said Nursî
    final tempDir = await Directory.systemTemp.createTemp('nurai_doctrinal_test_');
    final dbPath = '${tempDir.path}${Platform.pathSeparator}doctrinal.db';
    try {
      final db = sqlite3.open(dbPath);
      db.execute('''
        CREATE TABLE works (
          work_id TEXT PRIMARY KEY,
          canonical_title TEXT NOT NULL,
          sort_order INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE editions (
          edition_id TEXT PRIMARY KEY,
          work_id TEXT NOT NULL,
          lang_code TEXT NOT NULL,
          publisher_name TEXT NOT NULL,
          publication_year INTEGER,
          is_canonical INTEGER NOT NULL DEFAULT 1
        );
        CREATE TABLE rights_matrix (
          edition_id TEXT PRIMARY KEY,
          allow_display INTEGER NOT NULL,
          allow_fts_index INTEGER NOT NULL,
          allow_vector_index INTEGER NOT NULL,
          license_doc_ref TEXT
        );
        CREATE TABLE passages (
          passage_id TEXT PRIMARY KEY,
          edition_id TEXT NOT NULL,
          work_id TEXT NOT NULL,
          chapter_path TEXT NOT NULL,
          seq_no INTEGER NOT NULL,
          page_ref TEXT NOT NULL,
          original_text TEXT NOT NULL,
          sha256_utf8 TEXT NOT NULL,
          speaker_role TEXT NOT NULL,
          speaker_name TEXT NOT NULL,
          recipient_name TEXT,
          duplicate_cluster_id TEXT
        );
        CREATE VIRTUAL TABLE passages_fts USING fts5(
          passage_id UNINDEXED,
          chapter_path,
          normalized_text
        );
        CREATE TABLE lexicon_entries (
          entry_id TEXT PRIMARY KEY,
          headword TEXT NOT NULL,
          normalized_headword TEXT NOT NULL,
          short_gloss TEXT NOT NULL,
          source_license TEXT NOT NULL
        );
        CREATE TABLE lexicon_synonyms (
          entry_id TEXT NOT NULL,
          synonym_normalized TEXT NOT NULL
        );
      ''');

      db.execute(
        '''
        INSERT INTO works (work_id, canonical_title, sort_order) VALUES
          ('WORK-MEKTUBAT', 'Mektubat', 1),
          ('WORK-LAHIKA', 'Emirdağ Lâhikası', 2);
        ''',
      );
      db.execute(
        '''
        INSERT INTO editions (edition_id, work_id, lang_code, publisher_name, is_canonical) VALUES
          ('ED-MEK', 'WORK-MEKTUBAT', 'tr', 'Test', 1),
          ('ED-LAH', 'WORK-LAHIKA', 'tr', 'Test', 1);
        ''',
      );
      db.execute(
        '''
        INSERT INTO rights_matrix (edition_id, allow_display, allow_fts_index, allow_vector_index) VALUES
          ('ED-MEK', 1, 1, 1),
          ('ED-LAH', 1, 1, 1);
        ''',
      );
      db.execute(
        '''
        INSERT INTO passages VALUES
          ('P-KEBAIR', 'ED-MEK', 'WORK-MEKTUBAT', 'Yirmi İkinci Mektup', 1, 's. 1',
           'Bu zamanda kebâir ve mâsiyet o kadar çoğalmış ki takva ile korunmak zaruridir.',
           '0000000000000000000000000000000000000000000000000000000000000001', 'author', 'Bediüzzaman', NULL, NULL),
          ('P-LAHIKA', 'ED-LAH', 'WORK-LAHIKA', 'Mektup', 1, 's. 2',
           'Bediüzzaman Said Nursî hazretleri bu sabah şehre selam gönderdi.',
           '0000000000000000000000000000000000000000000000000000000000000002', 'recipient', 'Talebe', NULL, NULL);
        ''',
      );
      db.execute(
        '''
        INSERT INTO passages_fts VALUES
          ('P-KEBAIR', 'yirmi ikinci mektup', 'bu zamanda kebair ve masiyet o kadar cogalmis ki takva ile korunmak zaruridir'),
          ('P-LAHIKA', 'mektup', 'bediuzzaman said nursi hazretleri bu sabah sehre selam gonderdi');
        ''',
      );
      db.dispose();

      final memRepo = SqliteCorpusRepository.openReadOnly(dbPath);
      try {
        final searchRes = await memRepo.searchPassages(
          query: "Said Nursî'ye göre en büyük günahlar nedir?",
          themeCodes: const <String>[],
          langCode: 'tr',
          limit: 5,
        );
        expect(searchRes.isSuccess, isTrue, reason: '$searchRes');
        final hits =
            (searchRes as Success<List<VerifiedCitation>, DomainFailure>).value;
        expect(hits, isNotEmpty);
        expect(hits.first.passage.id.value, equals('P-KEBAIR'));
      } finally {
        memRepo.close();
      }
    } finally {
      await tempDir.delete(recursive: true);
    }
  });
}

String? _resolveOptionalV3PackPath() {
  var current = Directory.current;
  for (var i = 0; i < 4; i++) {
    final candidate = File(
      '${current.path}${Platform.pathSeparator}ml${Platform.pathSeparator}data${Platform.pathSeparator}neural_pack_v3${Platform.pathSeparator}dev-tr-ar-en-neural-v3.db',
    );
    if (candidate.existsSync()) return candidate.path;
    current = current.parent;
  }
  return null;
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
