import 'dart:math';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';

import 'turkish_text_normalizer.dart';

/// Legally clean synthetic in-memory corpus adapter implementing all 4 ISP corpus ports.
/// Used for immediate engineering development and CI verification while formal publisher
/// permissions are finalized in parallel (contains ZERO copyrighted publisher text).
final class SyntheticCorpusRepository
    implements
        CorpusReadPort,
        HybridSearchPort,
        SituationGraphPort,
        LexiconLookupPort,
        PassageAlignmentPort {
  SyntheticCorpusRepository({
    TurkishTextNormalizer? normalizer,
    CitationIntegrityVerifier? integrityVerifier,
    List<Passage>? customPassages,
  })  : _normalizer = normalizer ?? const TurkishTextNormalizer(),
        _verifier = integrityVerifier ?? const CitationIntegrityVerifier() {
    _passages = customPassages ?? _buildSyntheticPassages(_verifier);
  }

  final TurkishTextNormalizer _normalizer;
  final CitationIntegrityVerifier _verifier;
  late final List<Passage> _passages;

  static final List<SituationTheme> _themes = <SituationTheme>[
    const SituationTheme(
      themeCode: 'umutsuzluk_basarisizlik',
      parentCategory: 'zorluk_imtihan',
      displayTitleTr: 'Umutsuzluk, Yeis ve Zorluk Karşısında Metanet',
      risaleConcepts: <String>['yeis', 'sabir', 'hikmet', 'tevekkul'],
      triggerKeywordsNormalized: <String>[
        'umutsuzluk',
        'umitsizlik',
        'yeis',
        'yes',
        'sinav',
        'kazanamadim',
        'basarisiz',
        'degersiz',
        'umudumu',
        'caresiz',
      ],
    ),
    const SituationTheme(
      themeCode: 'gecim_rizik_kaygisi',
      parentCategory: 'gecim_iktisat',
      displayTitleTr: 'Geçim Kaygısı, İktisat ve Tevekkül',
      risaleConcepts: <String>['rizik', 'tevekkul', 'iktisat', 'sukur'],
      triggerKeywordsNormalized: <String>[
        'isimi kaybettim',
        'issiz',
        'gecim',
        'para',
        'borc',
        'rizik',
        'iktisat',
        'gelecek kaygisi',
      ],
    ),
    const SituationTheme(
      themeCode: 'kirginlik_kuskunluk_kin',
      parentCategory: 'insan_iliskileri',
      displayTitleTr: 'Kırgınlık, Öfke ve Kardeşlik (Uhuvvet)',
      risaleConcepts: <String>['uhuvvet', 'ihlas', 'af', 'muhabbet'],
      triggerKeywordsNormalized: <String>[
        'kirgin',
        'kuskun',
        'kin',
        'ofke',
        'arkamdan konustu',
        'arkadasim',
        'uhuvvet',
        'haksiz',
      ],
    ),
    const SituationTheme(
      themeCode: 'vesvese_takinti_suphe',
      parentCategory: 'manevi_denge',
      displayTitleTr: 'Vesvese ve Zihnî Takıntılar',
      risaleConcepts: <String>['vesvese', 'tahkiki iman', 'tefekkur'],
      triggerKeywordsNormalized: <String>[
        'vesvese',
        'takinti',
        'kafamdan atamiyorum',
        'suphe',
        'namazda vesvese',
      ],
    ),
  ];

  static final Map<String, List<String>> _themeToPassageIds =
      <String, List<String>>{
    'umutsuzluk_basarisizlik': <String>['SYN-TR-YEIS-001', 'SYN-TR-SABR-002'],
    'gecim_rizik_kaygisi': <String>['SYN-TR-RIZK-003', 'SYN-TR-YEIS-001'],
    'kirginlik_kuskunluk_kin': <String>['SYN-TR-UHUV-004'],
    'vesvese_takinti_suphe': <String>['SYN-TR-VESV-005'],
  };

  static final List<VerifiedBridgeCard> _cards = <VerifiedBridgeCard>[
    VerifiedBridgeCard(
      cardId: 'CARD-YEIS-001',
      themeCode: 'umutsuzluk_basarisizlik',
      titleTr: 'Yeis (Umutsuzluk) ve Sabır Çerçevesi (Sentetik Test Kartı)',
      summaryStrictTr:
          'İlgili sentetik kanıt pasajlarında yeis kavramının manevi gayreti kıran bir engel '
          'olduğu, sabır ve hikmet perspektifiyle karşılanması gerektiği vurgulanır.',
      citedPassageIds: <PassageId>[
        PassageId('SYN-TR-YEIS-001'),
        PassageId('SYN-TR-SABR-002'),
      ],
      reviewer1Id: 'editor-test-1',
      reviewer2Id: 'editor-test-2',
    ),
    VerifiedBridgeCard(
      cardId: 'CARD-RIZK-002',
      themeCode: 'gecim_rizik_kaygisi',
      titleTr: 'Rızık, Tevekkül ve İktisat Çerçevesi (Sentetik Test Kartı)',
      summaryStrictTr:
          'Bağlı pasajda tevekkülün sebeplere teşebbüsü terk etmek değil, çalışma sonrası '
          'sonucu Rahmet ve Hikmete ısmarlamak olduğu belirtilir.',
      citedPassageIds: <PassageId>[PassageId('SYN-TR-RIZK-003')],
      reviewer1Id: 'editor-test-1',
      reviewer2Id: 'editor-test-2',
    ),
    VerifiedBridgeCard(
      cardId: 'CARD-UHUV-003',
      themeCode: 'kirginlik_kuskunluk_kin',
      titleTr: 'Uhuvvet ve Adavet Çerçevesi (Sentetik Test Kartı)',
      summaryStrictTr:
          'Bağlı pasajda adavet ve kin yerine ortak bağlara odaklanmanın ve insaf ölçüsünü '
          'korumanın önemi ele alınır.',
      citedPassageIds: <PassageId>[PassageId('SYN-TR-UHUV-004')],
      reviewer1Id: 'editor-test-1',
      reviewer2Id: 'editor-test-2',
    ),
    VerifiedBridgeCard(
      cardId: 'CARD-VESV-004',
      themeCode: 'vesvese_takinti_suphe',
      titleTr: 'Vesvesenin Mahiyeti Çerçevesi (Sentetik Test Kartı)',
      summaryStrictTr:
          'Bağlı pasajda vesvesenin büyütülüp ehemmiyet verildikçe şiştiği, ehemmiyet '
          'verilmedikçe söndüğü ifade edilir.',
      citedPassageIds: <PassageId>[PassageId('SYN-TR-VESV-005')],
      reviewer1Id: 'editor-test-1',
      reviewer2Id: 'editor-test-2',
    ),
  ];

  static final List<LexiconEntry> _lexicon = <LexiconEntry>[
    const LexiconEntry(
      entryId: 'LEX-001',
      headword: "ye's",
      ottomanScript: 'يأس',
      rootOrigin: 'Arapça',
      shortGloss: 'Ümitsizlik, karamsarlık, ümidi kesme hâli.',
      contextualNote: 'Külliyatta umutsuzluk bağlamında sık geçer.',
      sourceLicense: 'SYNTHETIC-TEST-MIT',
    ),
    const LexiconEntry(
      entryId: 'LEX-002',
      headword: 'tevekkül',
      ottomanScript: 'توكل',
      rootOrigin: 'Arapça',
      shortGloss:
          'Gerekli sebeplere başvurduktan sonra sonucu Allah’a bırakmak.',
      contextualNote: 'Çalışmayı terk etmek anlamında kullanılmaz.',
      sourceLicense: 'SYNTHETIC-TEST-MIT',
    ),
    const LexiconEntry(
      entryId: 'LEX-003',
      headword: 'uhuvvet',
      ottomanScript: 'اخوت',
      rootOrigin: 'Arapça',
      shortGloss: 'Kardeşlik bağı, dayanışma ve dostluk.',
      sourceLicense: 'SYNTHETIC-TEST-MIT',
    ),
  ];

  static List<Passage> _buildSyntheticPassages(
    CitationIntegrityVerifier verifier,
  ) {
    Passage make({
      required String id,
      required String workId,
      required String workTitle,
      required String chapterPath,
      required int seqNo,
      required String pageRef,
      required String text,
    }) {
      return Passage(
        id: PassageId(id),
        editionId: 'SYN-ED-TR-2026',
        workId: workId,
        workTitle: workTitle,
        publisherName: 'Sentetik Test Fikstürü (Yasal Temiz)',
        chapterPath: chapterPath,
        seqNo: seqNo,
        pageRef: pageRef,
        originalText: text,
        sha256Utf8: verifier.computeUtf8Sha256(text),
        speakerRole: SpeakerRole.author,
        speakerName: 'Sentetik Test Kaydı',
      );
    }

    return <Passage>[
      make(
        id: 'SYN-TR-YEIS-001',
        workId: 'SYN-WORK-01',
        workTitle: 'Sentetik Test Kitabı — Kavramlar',
        chapterPath: 'Yeis ve Ümit Bölümü',
        seqNo: 1,
        pageRef: 's. 12',
        text:
            '[SENTETİK TEST METNİ] Yeis ve ümitsizlik insanın azmini kıran bir engeldir; '
            'zorluklar karşısında hikmet ve ümit nazarıyla bakmak esastır.',
      ),
      make(
        id: 'SYN-TR-SABR-002',
        workId: 'SYN-WORK-01',
        workTitle: 'Sentetik Test Kitabı — Kavramlar',
        chapterPath: 'Sabır ve Metanet Bölümü',
        seqNo: 2,
        pageRef: 's. 13',
        text:
            '[SENTETİK TEST METNİ] Sabır kuvveti geçmişe ve geleceğe dağıtılmayıp '
            'bulunulan ana teksif edildiğinde darlık hafifler.',
      ),
      make(
        id: 'SYN-TR-RIZK-003',
        workId: 'SYN-WORK-02',
        workTitle: 'Sentetik Test Kitabı — İktisat ve Tevekkül',
        chapterPath: 'Tevekkül ve Rızık Bölümü',
        seqNo: 1,
        pageRef: 's. 45',
        text:
            '[SENTETİK TEST METNİ] Tevekkül sebepleri bütün bütün reddetmek değildir; '
            'iktisat ve çalışma ile sebeplere riayet edip neticeyi Rahmete bırakmaktır.',
      ),
      make(
        id: 'SYN-TR-UHUV-004',
        workId: 'SYN-WORK-03',
        workTitle: 'Sentetik Test Kitabı — Uhuvvet',
        chapterPath: 'Kardeşlik ve İnsaf Bölümü',
        seqNo: 1,
        pageRef: 's. 78',
        text:
            '[SENTETİK TEST METNİ] Kırgınlık ve adavet yerine uhuvvet bağlarını '
            'gözetmek, insaf ölçüsüyle hareket etmek kalbe huzur verir.',
      ),
      make(
        id: 'SYN-TR-VESV-005',
        workId: 'SYN-WORK-04',
        workTitle: 'Sentetik Test Kitabı — Vesvese',
        chapterPath: 'Vesvese Mahiyeti Bölümü',
        seqNo: 1,
        pageRef: 's. 104',
        text:
            '[SENTETİK TEST METNİ] Vesvese ehemmiyet verildikçe büyür; ehemmiyet '
            'vermeyip geçildiğinde küçülür ve kaybolur.',
      ),
    ];
  }

  @override
  Future<Result<List<WorkSummary>, DomainFailure>> listWorks({
    String? langCode,
  }) async {
    if (langCode != null &&
        langCode.trim().isNotEmpty &&
        langCode.trim().toLowerCase() != 'tr') {
      return const Success<List<WorkSummary>, DomainFailure>(<WorkSummary>[]);
    }
    final grouped = <String, List<Passage>>{};
    for (final p in _passages) {
      grouped.putIfAbsent(p.workId, () => <Passage>[]).add(p);
    }
    final works = grouped.entries.map((entry) {
      final first = entry.value.first;
      return WorkSummary(
        workId: first.workId,
        canonicalTitle: first.workTitle,
        editionId: first.editionId,
        publisherName: first.publisherName,
        langCode: 'tr',
        passageCount: entry.value.length,
        publicationYear: 2026,
        licenseDocRef: 'SYNTHETIC-MIT-FIXTURE-2026',
      );
    }).toList(growable: false);
    return Success<List<WorkSummary>, DomainFailure>(works);
  }

  @override
  Future<Result<List<String>, DomainFailure>> listAvailableLanguagesForWork(
    String workId,
  ) async {
    final hasAny = _passages.any((p) => p.workId == workId);
    return Success<List<String>, DomainFailure>(
      hasAny ? const <String>['tr'] : const <String>[],
    );
  }

  @override
  Future<Result<List<Passage>, DomainFailure>> listPassagesForWork(
    String workId, {
    String? langCode,
  }) async {
    if (langCode != null &&
        langCode.trim().isNotEmpty &&
        langCode.trim().toLowerCase() != 'tr') {
      return const Success<List<Passage>, DomainFailure>(<Passage>[]);
    }
    final matched = _passages
        .where((p) => p.workId == workId)
        .toList(growable: false)
      ..sort((a, b) => a.seqNo.compareTo(b.seqNo));
    return Success<List<Passage>, DomainFailure>(matched);
  }

  @override
  Future<Result<Passage, DomainFailure>> getPassageById(PassageId id) async {
    for (final p in _passages) {
      if (p.id == id) {
        return Success<Passage, DomainFailure>(p);
      }
    }
    return FailureResult<Passage, DomainFailure>(
      CorpusNotFoundFailure('Passage not found: $id'),
    );
  }

  @override
  Future<Result<List<Passage>, DomainFailure>> getPassagesByIds(
    List<PassageId> ids,
  ) async {
    final idSet = ids.toSet();
    final found =
        _passages.where((p) => idSet.contains(p.id)).toList(growable: false);
    return Success<List<Passage>, DomainFailure>(found);
  }

  @override
  Future<Result<List<Passage>, DomainFailure>> getNeighborPassages({
    required PassageId centerId,
    int window = 1,
  }) async {
    final centerRes = await getPassageById(centerId);
    if (centerRes case FailureResult<Passage, DomainFailure>(:final failure)) {
      return FailureResult<List<Passage>, DomainFailure>(failure);
    }
    final center = (centerRes as Success<Passage, DomainFailure>).value;
    final neighbors = _passages
        .where(
          (p) =>
              p.editionId == center.editionId &&
              p.workId == center.workId &&
              (p.seqNo - center.seqNo).abs() <= window,
        )
        .toList(growable: false)
      ..sort((a, b) => a.seqNo.compareTo(b.seqNo));
    return Success<List<Passage>, DomainFailure>(neighbors);
  }

  @override
  Future<Result<List<VerifiedCitation>, DomainFailure>> searchPassages({
    required String query,
    required List<String> themeCodes,
    int limit = 5,
    String? langCode,
    Set<PassageId> excludePassageIds = const <PassageId>{},
    Set<String> workIds = const <String>{},
    List<String> chapterFilters = const <String>[],
  }) async {
    final queryTokens = _normalizer.tokenize(query);
    final expandedTokens = <String>{...queryTokens};

    // Dictionary expansion (e.g., umutsuzluk -> yeis)
    if (queryTokens.contains('umutsuzluk') || queryTokens.contains('umitsizlik')) {
      expandedTokens.add('yeis');
    }

    final themeBoostedIds = <String>{
      for (final code in themeCodes) ...?_themeToPassageIds[code],
    };

    final cleanChapters = chapterFilters
        .map((c) => c.trim())
        .where((c) => c.isNotEmpty)
        .toList(growable: false);

    final chapterMatched = cleanChapters.isEmpty
        ? const <Passage>[]
        : _passages
            .where(
              (p) =>
                  !excludePassageIds.contains(p.id) &&
                  (workIds.isEmpty || workIds.contains(p.workId)) &&
                  _normalizer.matchesChapterFilters(p.chapterPath, cleanChapters),
            )
            .toList(growable: false);

    final candidatePool = chapterMatched.isNotEmpty ? chapterMatched : _passages;
    final hasChapterPin = chapterMatched.isNotEmpty;

    final scored = <VerifiedCitation>[];
    for (var i = 0; i < candidatePool.length; i++) {
      final passage = candidatePool[i];
      if (excludePassageIds.contains(passage.id)) continue;
      if (workIds.isNotEmpty && !workIds.contains(passage.workId)) continue;
      final passageTokens = _normalizer.tokenize(
        '${passage.chapterPath} ${passage.originalText}',
      );
      final overlap = expandedTokens.intersection(passageTokens).length;
      final lexicalScore = expandedTokens.isEmpty
          ? 0.0
          : overlap / expandedTokens.length;
      final themeScore = themeBoostedIds.contains(passage.id.value) ? 0.65 : 0.0;
      final chapterScore =
          hasChapterPin ? (0.85 - (i * 0.01)).clamp(0.70, 0.85) : 0.0;
      final combined =
          (chapterScore + themeScore + lexicalScore).clamp(0.0, 1.0);
      if (combined > 0.0) {
        scored.add(
          VerifiedCitation(passage: passage, retrievalScore: combined),
        );
      }
    }

    if (workIds.isNotEmpty && scored.isEmpty) {
      final fallback = _passages
          .where((p) => workIds.contains(p.workId) && !excludePassageIds.contains(p.id))
          .toList(growable: false)
        ..sort((a, b) => a.seqNo.compareTo(b.seqNo));
      for (var i = 0; i < fallback.length && i < limit; i++) {
        scored.add(
          VerifiedCitation(
            passage: fallback[i],
            retrievalScore: (0.55 - (i * 0.01)).clamp(0.30, 0.55),
          ),
        );
      }
    }

    scored.sort((a, b) => b.retrievalScore.compareTo(a.retrievalScore));
    return Success<List<VerifiedCitation>, DomainFailure>(
      scored.take(limit).toList(growable: false),
    );
  }

  @override
  Future<Result<List<VerifiedCitation>, DomainFailure>> sampleDiversePassages({
    required int count,
    Set<String> workIds = const <String>{},
    List<String> chapterFilters = const <String>[],
    String? langCode,
    Set<PassageId> excludePassageIds = const <PassageId>{},
    int seed = 0,
  }) async {
    final targetCount = count.clamp(1, 7);
    final cleanChapters = chapterFilters
        .map((c) => c.trim())
        .where((c) => c.isNotEmpty)
        .toList(growable: false);

    final eligible = _passages
        .where(
          (p) =>
              !excludePassageIds.contains(p.id) &&
              (workIds.isEmpty || workIds.contains(p.workId)) &&
              (cleanChapters.isEmpty ||
                  _normalizer.matchesChapterFilters(
                    p.chapterPath,
                    cleanChapters,
                  )),
        )
        .toList(growable: false);
    if (eligible.isEmpty) {
      return const Success<List<VerifiedCitation>, DomainFailure>(
        <VerifiedCitation>[],
      );
    }

    final rng = Random(seed ^ (excludePassageIds.length * 0x9E3779B9));
    final isScoped = workIds.isNotEmpty || cleanChapters.isNotEmpty;
    final buckets = <String, List<Passage>>{};
    for (final p in eligible) {
      final key = isScoped ? p.chapterPath : p.workId;
      (buckets[key] ??= <Passage>[]).add(p);
    }
    final keys = buckets.keys.toList()..shuffle(rng);
    for (final k in keys) {
      buckets[k]!.shuffle(rng);
    }

    final selected = <Passage>[];
    final cursors = <String, int>{for (final k in keys) k: 0};
    var progress = true;
    while (selected.length < targetCount && progress) {
      progress = false;
      for (final k in keys) {
        if (selected.length >= targetCount) break;
        final list = buckets[k]!;
        final idx = cursors[k]!;
        if (idx < list.length) {
          selected.add(list[idx]);
          cursors[k] = idx + 1;
          progress = true;
        }
      }
    }

    return Success<List<VerifiedCitation>, DomainFailure>(<VerifiedCitation>[
      for (var i = 0; i < selected.length; i++)
        VerifiedCitation(
          passage: selected[i],
          retrievalScore: (0.92 - (i * 0.02)).clamp(0.75, 0.92),
        ),
    ]);
  }

  @override
  Future<Result<List<SituationTheme>, DomainFailure>> getAllThemes() async {
    return Success<List<SituationTheme>, DomainFailure>(_themes);
  }

  @override
  Future<Result<List<VerifiedBridgeCard>, DomainFailure>>
      getActiveCardsForThemes(List<String> themeCodes) async {
    final themeSet = themeCodes.toSet();
    final matched = _cards
        .where((c) => !c.isRevoked && themeSet.contains(c.themeCode))
        .toList(growable: false);
    return Success<List<VerifiedBridgeCard>, DomainFailure>(matched);
  }

  static final List<AlignedTranslation> _alignments = <AlignedTranslation>[
    AlignedTranslation(
      alignmentId: 'ALN-YEIS-EN-001',
      sourcePassageId: PassageId('SYN-TR-YEIS-001'),
      targetPassageId: PassageId('SYN-EN-YEIS-001'),
      targetLangCode: 'en',
      targetScriptCode: 'Latn',
      targetText:
          '[SYNTHETIC TEST TRANSLATION] Despair (ye\'s) breaks human resolve; '
          'facing hardship with wisdom and hope is foundational.',
      publisherName: 'Synthetic English Test Edition',
      translatorName: 'Synthetic Test Translator',
      relationType: AlignmentRelationType.oneToOne,
      confidenceScore: 0.99,
      approvalStatus: AlignmentApprovalStatus.approved,
    ),
    AlignedTranslation(
      alignmentId: 'ALN-YEIS-AR-001',
      sourcePassageId: PassageId('SYN-TR-YEIS-001'),
      targetPassageId: PassageId('SYN-AR-YEIS-001'),
      targetLangCode: 'ar',
      targetScriptCode: 'Arab',
      targetText:
          '[نص اختباري اصطناعي] اليأس عائق يكسر العزيمة، والأصل مواجهة الشدائد بالحكمة والأمل.',
      publisherName: 'الطبعة الاختبارية العربية الاصطناعية',
      translatorName: 'مترجم اختباري',
      relationType: AlignmentRelationType.oneToOne,
      confidenceScore: 0.98,
      approvalStatus: AlignmentApprovalStatus.approved,
    ),
  ];

  @override
  Future<Result<List<AlignedTranslation>, DomainFailure>>
      getApprovedAlignments({
    required PassageId sourcePassageId,
    String? targetLangCode,
  }) async {
    final matches = _alignments
        .where(
          (a) =>
              a.sourcePassageId == sourcePassageId &&
              a.approvalStatus == AlignmentApprovalStatus.approved &&
              (targetLangCode == null || a.targetLangCode == targetLangCode),
        )
        .toList(growable: false);
    return Success<List<AlignedTranslation>, DomainFailure>(matches);
  }

  @override
  Future<Result<List<AlignedTranslation>, DomainFailure>>
      getHighConfidenceParallelPassages({
    required PassageId sourcePassageId,
    String? targetLangCode,
    double minConfidence = 0.90,
  }) async {
    final matches = _alignments
        .where(
          (a) =>
              (a.sourcePassageId == sourcePassageId ||
                  a.targetPassageId == sourcePassageId) &&
              a.approvalStatus != AlignmentApprovalStatus.rejected &&
              a.confidenceScore >= minConfidence &&
              (targetLangCode == null || a.targetLangCode == targetLangCode),
        )
        .toList(growable: false);
    return Success<List<AlignedTranslation>, DomainFailure>(matches);
  }

  @override
  Future<Result<List<LexiconEntry>, DomainFailure>> lookupTerm(
    String rawTerm,
  ) async {
    final norm = _normalizer.normalize(rawTerm);
    final matched = _lexicon
        .where(
          (entry) =>
              _normalizer.normalize(entry.headword) == norm ||
              _normalizer.normalize(entry.shortGloss).contains(norm),
        )
        .toList(growable: false);
    return Success<List<LexiconEntry>, DomainFailure>(matched);
  }

  @override
  Future<Result<List<LexiconEntry>, DomainFailure>> findTermsInText(
    String text, {
    int limit = 10,
  }) async {
    final normText = _normalizer.normalize(text);
    final stemmedTokens = _normalizer.tokenizeWithStems(text);
    final matched = <LexiconEntry>[];
    for (final entry in _lexicon) {
      final normHw = _normalizer.normalize(entry.headword);
      if (_normalizer.matchesNormalizedKeyword(
        normalizedText: normText,
        stemmedTokens: stemmedTokens,
        normalizedKeyword: normHw,
      )) {
        matched.add(entry);
        if (matched.length >= limit) break;
      }
    }
    return Success<List<LexiconEntry>, DomainFailure>(matched);
  }
}
