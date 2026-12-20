import 'dart:math';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';

import 'entities.dart';
import 'ports.dart';

/// Builds a 100% offline hybrid 3-tier question pool strictly grounded in `corpus_pack.db`.
///
/// - Tier 3 (`deepComprehension`): Curated "Burada ne anlatılmak istenmiş?" questions
///   matched to SHA-256 verified passages in the installed pack.
/// - Tier 1 (`lexicalAnchor`): Ottoman/Risale concept questions derived deterministically
///   from `LexiconLookupPort.findTermsInText`.
/// - Tier 2 (`themeContext`): Theme/context questions derived deterministically from
///   `SituationGraphPort` themes and linked passages.
final class HybridQuestionPoolBuilder {
  HybridQuestionPoolBuilder({
    required CuratedQuestionBankPort curatedBank,
    required CorpusReadPort corpusRead,
    required HybridSearchPort hybridSearch,
    required SituationGraphPort situationGraph,
    required LexiconLookupPort lexiconLookup,
    required CitationIntegrityVerifier integrityVerifier,
  })  : _curatedBank = curatedBank,
        _corpusRead = corpusRead,
        _hybridSearch = hybridSearch,
        _situationGraph = situationGraph,
        _lexiconLookup = lexiconLookup,
        _verifier = integrityVerifier;

  final CuratedQuestionBankPort _curatedBank;
  final CorpusReadPort _corpusRead;
  final HybridSearchPort _hybridSearch;
  final SituationGraphPort _situationGraph;
  final LexiconLookupPort _lexiconLookup;
  final CitationIntegrityVerifier _verifier;
  final Map<String, List<LearningQuestion>> _poolCache =
      <String, List<LearningQuestion>>{};

  /// Clears cached question pools (e.g., after a corpus pack update).
  void clearCache() => _poolCache.clear();

  /// Fallback glossary definitions used ONLY as distractors when a tiny pack
  /// (e.g., synthetic test fixtures) has fewer than 4 lexicon entries.
  static const List<String> _fallbackLexiconDistractors = <String>[
    'Nefsin geçici arzularına uyma ve ölçüsüz davranma hâli.',
    'İşleri sebep-sonuç bağından tamamen kopuk olarak terk etmek.',
    'Yalnızca dünyevî karşılık ve övgü bekleyerek hareket etme eğilimi.',
    'Başkalarının kusurlarını araştırıp büyütmeye yönelik olumsuz bakış.',
    'Hakka teslimiyet yerine olayları sürekli şikâyetle karşılama durumu.',
    'İhtiyaçtan fazla harcama ve ölçüsüz tüketim alışkanlığı.',
  ];

  static const List<String> _fallbackThemeDistractors = <String>[
    'İktisat, İsraf ve Kanaat Dengesi',
    'Sabır, Musibet ve Metanet',
    'İhlas, Tevazu ve Hizmet Ölçüsü',
    'Kardeşlik, İnsaf ve Hüsn-ü Zan',
    'Şükür, Nimet ve Tefekkür',
    'Kader, Teslimiyet ve Hikmet',
  ];

  Future<List<LearningQuestion>> buildPool({
    String? workIdFilter,
    String? themeCodeFilter,
    String langCode = 'tr',
    int maxGeneratedPerTier = 24,
  }) async {
    final cacheKey =
        '${workIdFilter?.trim() ?? ''}|${themeCodeFilter?.trim() ?? ''}|$langCode|$maxGeneratedPerTier';
    final cached = _poolCache[cacheKey];
    if (cached != null) return cached;

    final questions = <LearningQuestion>[];
    final passageTermsCache = <String, List<LexiconEntry>>{};
    final workIds = (workIdFilter != null && workIdFilter.trim().isNotEmpty)
        ? <String>{workIdFilter.trim()}
        : const <String>{};

    // 1. Load & verify Tier 3 curated questions against installed corpus_pack.db
    final curatedRes = await _curatedBank.loadTemplates();
    final templates = curatedRes.fold(
      onSuccess: (items) => items,
      onFailure: (_) => const <CuratedQuestionTemplate>[],
    );
    final filteredTemplates = templates.where((t) {
      if (workIds.isNotEmpty && !workIds.contains(t.workId)) return false;
      if (themeCodeFilter != null &&
          themeCodeFilter.isNotEmpty &&
          t.themeCode != themeCodeFilter) {
        return false;
      }
      return t.options.length == 4;
    }).toList(growable: false);

    if (filteredTemplates.isNotEmpty) {
      final uniquePassageIds = filteredTemplates
          .map((t) => t.passageId)
          .toSet()
          .toList(growable: false);
      final passagesRes = await _corpusRead.getPassagesByIds(uniquePassageIds);
      final passages = passagesRes.fold(
        onSuccess: (items) => items,
        onFailure: (_) => const <Passage>[],
      );
      final passageMap = <String, Passage>{
        for (final p in passages) p.id.value: p,
      };

      for (final tpl in filteredTemplates) {
        final passage = passageMap[tpl.passageId.value];
        if (passage == null) continue;
        final verified = _verifier.verifyPassage(passage);
        if (verified is! Success<Passage, DomainFailure>) continue;
        List<LexiconEntry> terms;
        final cachedTerms = passageTermsCache[passage.id.value];
        if (cachedTerms != null) {
          terms = cachedTerms;
        } else {
          final lexRes = await _lexiconLookup.findTermsInText(
            passage.originalText,
            limit: 6,
          );
          terms = lexRes.fold(
            onSuccess: (items) => items,
            onFailure: (_) => const <LexiconEntry>[],
          );
          passageTermsCache[passage.id.value] = terms;
        }
        questions.add(
          LearningQuestion(
            questionId: tpl.questionId,
            passage: passage,
            tier: tpl.tier,
            sourceKind: QuestionSourceKind.curated,
            themeCode: tpl.themeCode,
            conceptKeys: tpl.conceptKeys.isNotEmpty
                ? tpl.conceptKeys
                : <String>[tpl.themeCode],
            promptTr: tpl.promptTr,
            options: tpl.options,
            correctOptionId: tpl.correctOptionId,
            explanationTr: tpl.explanationTr,
            passageLexiconTerms: terms.take(5).toList(growable: false),
          ),
        );
      }
    }

    // 2. Load themes for Tier 2 generation and theme fallback mapping
    final themesRes = await _situationGraph.getAllThemes();
    final themes = themesRes.fold(
      onSuccess: (items) => items,
      onFailure: (_) => const <SituationTheme>[],
    );

    // 3. Build Tier 2 (Theme & Context) deterministically from SituationGraphPort
    final targetThemes = (themeCodeFilter != null && themeCodeFilter.isNotEmpty)
        ? themes.where((t) => t.themeCode == themeCodeFilter).toList()
        : themes;
    final usedThemePassages = <String>{};
    var generatedTier2 = 0;

    for (final theme in targetThemes) {
      if (generatedTier2 >= maxGeneratedPerTier) break;
      // Query the indexed situation_passage_links graph first (empty query
      // skips expensive full-table FTS5 + INT8 vector scans).
      final graphRes = await _hybridSearch.searchPassages(
        query: '',
        themeCodes: <String>[theme.themeCode],
        limit: 2,
        langCode: langCode,
        workIds: workIds,
      );
      var hits = graphRes.fold(
        onSuccess: (items) => items,
        onFailure: (_) => const <VerifiedCitation>[],
      );
      if (hits.isEmpty && questions.length < 10) {
        final fallbackRes = await _hybridSearch.searchPassages(
          query: theme.risaleConcepts.take(2).join(' '),
          themeCodes: <String>[theme.themeCode],
          limit: 2,
          langCode: langCode,
          workIds: workIds,
        );
        hits = fallbackRes.fold(
          onSuccess: (items) => items,
          onFailure: (_) => const <VerifiedCitation>[],
        );
      }
      for (final hit in hits) {
        if (generatedTier2 >= maxGeneratedPerTier) break;
        final passage = hit.passage;
        if (passage.originalText.trim().length < 60) continue;
        if (!usedThemePassages.add('${theme.themeCode}:${passage.id.value}')) {
          continue;
        }
        final verified = _verifier.verifyPassage(passage);
        if (verified is! Success<Passage, DomainFailure>) continue;

        final distractors = _pickDistinctStrings(
          correct: theme.displayTitleTr,
          candidates: <String>[
            for (final other in themes)
              if (other.themeCode != theme.themeCode) other.displayTitleTr,
          ],
          fallbacks: _fallbackThemeDistractors,
          count: 3,
          seed: theme.themeCode.hashCode ^ passage.id.value.hashCode,
        );
        if (distractors.length < 3) continue;

        List<LexiconEntry> terms;
        final cachedTerms = passageTermsCache[passage.id.value];
        if (cachedTerms != null) {
          terms = cachedTerms;
        } else {
          final lexRes = await _lexiconLookup.findTermsInText(
            passage.originalText,
            limit: 6,
          );
          terms = lexRes.fold(
            onSuccess: (items) => items,
            onFailure: (_) => const <LexiconEntry>[],
          );
          passageTermsCache[passage.id.value] = terms;
        }

        final conceptKeys = <String>[
          ...theme.risaleConcepts.take(2).map(_normConcept),
          theme.themeCode,
        ].where((k) => k.isNotEmpty).toSet().toList(growable: false);

        questions.add(
          LearningQuestion(
            questionId: 'GEN-T2-${theme.themeCode}-${passage.id.value}',
            passage: passage,
            tier: QuestionTier.themeContext,
            sourceKind: QuestionSourceKind.themeGenerated,
            themeCode: theme.themeCode,
            conceptKeys: conceptKeys,
            promptTr:
                'Bu pasajda ağırlıklı olarak hangi temel tema ve hakikat vurgulanmaktadır?',
            options: <QuestionOption>[
              QuestionOption(id: 'a', textTr: theme.displayTitleTr),
              QuestionOption(id: 'b', textTr: distractors[0]),
              QuestionOption(id: 'c', textTr: distractors[1]),
              QuestionOption(id: 'd', textTr: distractors[2]),
            ],
            correctOptionId: 'a',
            explanationTr:
                'Bu bölüm "${theme.displayTitleTr}" temasıyla bağlantılıdır; '
                'öne çıkan temel kavramlar: ${theme.risaleConcepts.take(4).join(', ')}.',
            passageLexiconTerms: terms.take(5).toList(growable: false),
          ),
        );
        generatedTier2++;
      }
    }

    // 4. Build Tier 1 (Lexicon & Concept Anchor) deterministically from passages
    // Reuse curated passages so every Tier 3 concept gets a Tier 1 anchor for RLL spiral!
    final curatedPassages = <String, Passage>{
      for (final q in questions)
        if (q.sourceKind == QuestionSourceKind.curated)
          q.passage.id.value: q.passage,
    };
    final samplePassages = curatedPassages.length < maxGeneratedPerTier
        ? (await _hybridSearch.sampleDiversePassages(
            count: 7,
            workIds: workIds,
            langCode: langCode,
            seed: workIdFilter.hashCode ^ themeCodeFilter.hashCode,
          ))
            .fold(
            onSuccess: (hits) => hits.map((h) => h.passage).toList(),
            onFailure: (_) => <Passage>[],
          )
        : const <Passage>[];
    final candidatePassages = <Passage>[
      ...curatedPassages.values,
      ...samplePassages,
    ];

    final allSeenLexicon = <String, LexiconEntry>{};
    final passageToTerms = <String, List<LexiconEntry>>{};
    for (final p in candidatePassages) {
      if (passageToTerms.containsKey(p.id.value)) continue;
      final verified = _verifier.verifyPassage(p);
      if (verified is! Success<Passage, DomainFailure>) continue;
      List<LexiconEntry> terms;
      final cachedTerms = passageTermsCache[p.id.value];
      if (cachedTerms != null) {
        terms = cachedTerms;
      } else {
        final lexRes = await _lexiconLookup.findTermsInText(
          p.originalText,
          limit: 6,
        );
        terms = lexRes.fold(
          onSuccess: (items) => items,
          onFailure: (_) => const <LexiconEntry>[],
        );
        passageTermsCache[p.id.value] = terms;
      }
      if (terms.isNotEmpty) {
        passageToTerms[p.id.value] = terms;
        for (final t in terms) {
          allSeenLexicon[t.entryId] = t;
        }
      }
    }

    final allGlosses = allSeenLexicon.values
        .map((e) => _cleanGloss(e.shortGloss))
        .where((g) => g.isNotEmpty)
        .toSet()
        .toList(growable: false);
    final usedLexPairs = <String>{};
    var generatedTier1 = 0;

    for (final p in candidatePassages) {
      if (generatedTier1 >= maxGeneratedPerTier) break;
      final terms = passageToTerms[p.id.value];
      if (terms == null || terms.isEmpty) continue;

      final matchingTheme = _findBestThemeForTerms(themes, terms);
      if (themeCodeFilter != null &&
          themeCodeFilter.isNotEmpty &&
          matchingTheme?.themeCode != themeCodeFilter) {
        continue;
      }

      for (final term in terms.take(2)) {
        if (generatedTier1 >= maxGeneratedPerTier) break;
        final correctGloss = _cleanGloss(term.shortGloss);
        if (correctGloss.length < 8) continue;
        final pairKey = '${p.id.value}:${term.entryId}';
        if (!usedLexPairs.add(pairKey)) continue;

        final distractors = _pickDistinctStrings(
          correct: correctGloss,
          candidates: <String>[
            for (final g in allGlosses)
              if (_normConcept(g) != _normConcept(correctGloss)) g,
          ],
          fallbacks: _fallbackLexiconDistractors,
          count: 3,
          seed: term.entryId.hashCode ^ p.id.value.hashCode,
        );
        if (distractors.length < 3) continue;

        final normHead = _normConcept(term.headword);
        final noteSuffix = (term.contextualNote != null &&
                term.contextualNote!.trim().isNotEmpty)
            ? ' ${term.contextualNote!.trim()}'
            : '';

        questions.add(
          LearningQuestion(
            questionId: 'GEN-T1-${term.entryId}-${p.id.value}',
            passage: p,
            tier: QuestionTier.lexicalAnchor,
            sourceKind: QuestionSourceKind.lexiconGenerated,
            themeCode: matchingTheme?.themeCode ?? 'genel_kavramlar',
            conceptKeys: <String>[
              normHead,
              if (matchingTheme != null) matchingTheme.themeCode,
            ],
            promptTr:
                'Bu pasajda geçen "${term.headword}" kavramı neyi ifade eder?',
            options: <QuestionOption>[
              QuestionOption(id: 'a', textTr: correctGloss),
              QuestionOption(id: 'b', textTr: distractors[0]),
              QuestionOption(id: 'c', textTr: distractors[1]),
              QuestionOption(id: 'd', textTr: distractors[2]),
            ],
            correctOptionId: 'a',
            explanationTr: '"${term.headword}": $correctGloss$noteSuffix',
            passageLexiconTerms: terms,
          ),
        );
        generatedTier1++;
      }
    }

    final frozen = List<LearningQuestion>.unmodifiable(questions);
    _poolCache[cacheKey] = frozen;
    return frozen;
  }

  SituationTheme? _findBestThemeForTerms(
    List<SituationTheme> themes,
    List<LexiconEntry> terms,
  ) {
    final normTerms = terms.map((e) => _normConcept(e.headword)).toSet();
    for (final theme in themes) {
      for (final concept in theme.risaleConcepts) {
        if (normTerms.contains(_normConcept(concept))) {
          return theme;
        }
      }
    }
    return themes.isNotEmpty ? themes.first : null;
  }

  List<String> _pickDistinctStrings({
    required String correct,
    required List<String> candidates,
    required List<String> fallbacks,
    required int count,
    required int seed,
  }) {
    final normSeen = <String>{_normConcept(correct)};
    final pool = List<String>.from(candidates)..shuffle(Random(seed));
    final picked = <String>[];

    for (final c in pool) {
      final clean = c.trim();
      if (clean.isEmpty) continue;
      if (normSeen.add(_normConcept(clean))) {
        picked.add(clean);
        if (picked.length >= count) return picked;
      }
    }
    for (final f in fallbacks) {
      final clean = f.trim();
      if (normSeen.add(_normConcept(clean))) {
        picked.add(clean);
        if (picked.length >= count) return picked;
      }
    }
    return picked;
  }

  static String _cleanGloss(String raw) {
    final trimmed = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (trimmed.length <= 140) return trimmed;
    return '${trimmed.substring(0, 137).trimRight()}…';
  }

  static String _normConcept(String raw) {
    return raw
        .replaceAll('İ', 'i')
        .replaceAll('I', 'i')
        .replaceAll('ı', 'i')
        .toLowerCase()
        .replaceAll('ç', 'c')
        .replaceAll('ğ', 'g')
        .replaceAll('ö', 'o')
        .replaceAll('ş', 's')
        .replaceAll('ü', 'u')
        .replaceAll('â', 'a')
        .replaceAll('î', 'i')
        .replaceAll('û', 'u')
        .replaceAll("'", '')
        .replaceAll('’', '')
        .trim();
  }
}
