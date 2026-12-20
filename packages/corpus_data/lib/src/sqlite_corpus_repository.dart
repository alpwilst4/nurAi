import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:sqlite3/sqlite3.dart';

import 'int8_vector_math.dart';
import 'turkish_text_normalizer.dart';

/// Production SQLite + FTS5 + INT8 Vector + Situation-Graph read-only adapter for signed corpus_pack.db.
/// Opens the database strictly in read-only mode so no application code or AI flow can ever mutate text.
final class SqliteCorpusRepository
    implements
        CorpusReadPort,
        HybridSearchPort,
        SituationGraphPort,
        LexiconLookupPort,
        PassageAlignmentPort {
  SqliteCorpusRepository._({
    required Database db,
    TurkishTextNormalizer? normalizer,
    QueryEmbedderPort? queryEmbedder,
  })  : _db = db,
        _normalizer = normalizer ?? const TurkishTextNormalizer(),
        _queryEmbedder = queryEmbedder;

  factory SqliteCorpusRepository.openReadOnly(
    String dbPath, {
    TurkishTextNormalizer? normalizer,
    QueryEmbedderPort? queryEmbedder,
  }) {
    final db = sqlite3.open(dbPath, mode: OpenMode.readOnly);
    return SqliteCorpusRepository._(
      db: db,
      normalizer: normalizer,
      queryEmbedder: queryEmbedder,
    );
  }

  /// Selects the canonical edition per `(work_id, lang_code)` when one exists,
  /// and otherwise allows display-licensed editions (e.g. AR/EN editions marked
  /// `is_canonical = 0` in multilingual packs) without duplicating any language.
  static const String _canonicalPerWorkLangPredicate = '''
    (
      e.is_canonical = 1
      OR NOT EXISTS (
        SELECT 1 FROM editions e2
        JOIN rights_matrix r2 ON r2.edition_id = e2.edition_id
        WHERE e2.work_id = e.work_id
          AND e2.lang_code = e.lang_code
          AND e2.is_canonical = 1
          AND r2.allow_display = 1
      )
    )
  ''';

  final Database _db;
  final TurkishTextNormalizer _normalizer;
  final QueryEmbedderPort? _queryEmbedder;
  List<({String normHeadword, LexiconEntry entry})>? _lexiconIndexCache;

  void close() => _db.dispose();

  /// Reads pack metadata (`pack_id`, `manifest_version`, `lang_code`) from the active SQLite file.
  Map<String, String> readPackMetadata() {
    try {
      final rows = _db.select('SELECT key, value FROM pack_metadata');
      return <String, String>{
        for (final r in rows) (r['key'] as String): (r['value'] as String),
      };
    } catch (_) {
      return const <String, String>{};
    }
  }

  /// Lists distinct vector `embedding_model_rev` identifiers indexed inside this pack.
  Set<String> listInstalledEmbeddingRevisions() {
    try {
      final rows = _db.select(
        'SELECT DISTINCT embedding_model_rev FROM passage_vectors_meta',
      );
      return rows.map((r) => r['embedding_model_rev'] as String).toSet();
    } catch (_) {
      return const <String>{};
    }
  }

  @override
  Future<Result<List<WorkSummary>, DomainFailure>> listWorks({
    String? langCode,
  }) async {
    try {
      final hasLang = langCode != null && langCode.trim().isNotEmpty;
      final langClause = hasLang ? 'AND e.lang_code = ?' : '';
      final args = hasLang ? <Object?>[langCode.trim().toLowerCase()] : const <Object?>[];

      final rows = _db.select(
        '''
        SELECT
          w.work_id,
          w.canonical_title,
          e.edition_id,
          e.publisher_name,
          e.lang_code,
          e.publication_year,
          r.license_doc_ref,
          COUNT(p.passage_id) AS passage_count
        FROM works w
        JOIN passages p ON p.work_id = w.work_id
        JOIN editions e ON e.edition_id = p.edition_id
        JOIN rights_matrix r ON r.edition_id = e.edition_id
        WHERE r.allow_display = 1 AND $_canonicalPerWorkLangPredicate $langClause
        GROUP BY w.work_id, e.edition_id
        ORDER BY w.sort_order ASC, w.canonical_title ASC
        ''',
        args,
      );

      final list = rows
          .map(
            (row) => WorkSummary(
              workId: row['work_id'] as String,
              canonicalTitle: row['canonical_title'] as String,
              editionId: row['edition_id'] as String,
              publisherName: row['publisher_name'] as String,
              langCode: row['lang_code'] as String,
              passageCount: row['passage_count'] as int,
              publicationYear: row['publication_year'] as int?,
              licenseDocRef: row['license_doc_ref'] as String?,
            ),
          )
          .toList(growable: false);

      return Success<List<WorkSummary>, DomainFailure>(list);
    } catch (e) {
      return FailureResult<List<WorkSummary>, DomainFailure>(
        CorpusNotFoundFailure('Failed to list works from SQLite: $e'),
      );
    }
  }

  @override
  Future<Result<List<String>, DomainFailure>> listAvailableLanguagesForWork(
    String workId,
  ) async {
    try {
      final rows = _db.select(
        '''
        SELECT DISTINCT e.lang_code
        FROM editions e
        JOIN rights_matrix r ON r.edition_id = e.edition_id
        JOIN passages p ON p.edition_id = e.edition_id
        WHERE e.work_id = ? AND $_canonicalPerWorkLangPredicate AND r.allow_display = 1
        ''',
        <Object?>[workId],
      );
      const preferredOrder = <String>['tr', 'ar', 'en'];
      final found = rows
          .map((r) => (r['lang_code'] as String).toLowerCase())
          .toSet();
      final ordered = <String>[
        for (final lang in preferredOrder)
          if (found.contains(lang)) lang,
        ...found.where((l) => !preferredOrder.contains(l)).toList()..sort(),
      ];
      return Success<List<String>, DomainFailure>(ordered);
    } catch (e) {
      return FailureResult<List<String>, DomainFailure>(
        CorpusNotFoundFailure('Failed to list languages for $workId: $e'),
      );
    }
  }

  @override
  Future<Result<List<Passage>, DomainFailure>> listPassagesForWork(
    String workId, {
    String? langCode,
  }) async {
    try {
      var effectiveLang = langCode?.trim().toLowerCase();
      if (effectiveLang == null || effectiveLang.isEmpty) {
        final langsRes = await listAvailableLanguagesForWork(workId);
        if (langsRes case Success<List<String>, DomainFailure>(:final value)) {
          if (value.isNotEmpty) {
            effectiveLang = value.first;
          }
        }
      }

      final hasLang = effectiveLang != null && effectiveLang.isNotEmpty;
      final langClause = hasLang ? 'AND e.lang_code = ?' : '';
      final args = hasLang ? <Object?>[workId, effectiveLang] : <Object?>[workId];

      final rows = _db.select(
        '''
        SELECT
          p.*,
          w.canonical_title,
          e.publisher_name
        FROM passages p
        JOIN works w ON w.work_id = p.work_id
        JOIN editions e ON e.edition_id = p.edition_id
        JOIN rights_matrix r ON r.edition_id = e.edition_id
        WHERE p.work_id = ? AND $_canonicalPerWorkLangPredicate AND r.allow_display = 1 $langClause
        ORDER BY p.seq_no ASC
        ''',
        args,
      );
      return Success<List<Passage>, DomainFailure>(
        rows.map(_mapPassage).toList(growable: false),
      );
    } catch (e) {
      return FailureResult<List<Passage>, DomainFailure>(
        CorpusNotFoundFailure('Failed to read passages for work $workId: $e'),
      );
    }
  }

  @override
  Future<Result<Passage, DomainFailure>> getPassageById(PassageId id) async {
    try {
      final rows = _db.select(
        '''
        SELECT
          p.*,
          w.canonical_title,
          e.publisher_name
        FROM passages p
        JOIN works w ON w.work_id = p.work_id
        JOIN editions e ON e.edition_id = p.edition_id
        JOIN rights_matrix r ON r.edition_id = e.edition_id
        WHERE p.passage_id = ? AND r.allow_display = 1
        LIMIT 1
        ''',
        <Object?>[id.value],
      );
      if (rows.isEmpty) {
        return FailureResult<Passage, DomainFailure>(
          CorpusNotFoundFailure('Passage not found or not licensed: $id'),
        );
      }
      return Success<Passage, DomainFailure>(_mapPassage(rows.first));
    } catch (e) {
      return FailureResult<Passage, DomainFailure>(
        CorpusNotFoundFailure('SQLite read error for $id: $e'),
      );
    }
  }

  @override
  Future<Result<List<Passage>, DomainFailure>> getPassagesByIds(
    List<PassageId> ids,
  ) async {
    if (ids.isEmpty) {
      return const Success<List<Passage>, DomainFailure>(<Passage>[]);
    }
    try {
      final placeholders = List<String>.filled(ids.length, '?').join(',');
      final rows = _db.select(
        '''
        SELECT
          p.*,
          w.canonical_title,
          e.publisher_name
        FROM passages p
        JOIN works w ON w.work_id = p.work_id
        JOIN editions e ON e.edition_id = p.edition_id
        JOIN rights_matrix r ON r.edition_id = e.edition_id
        WHERE p.passage_id IN ($placeholders) AND r.allow_display = 1
        ''',
        ids.map((id) => id.value).toList(growable: false),
      );
      return Success<List<Passage>, DomainFailure>(
        rows.map(_mapPassage).toList(growable: false),
      );
    } catch (e) {
      return FailureResult<List<Passage>, DomainFailure>(
        CorpusNotFoundFailure('SQLite batch read error: $e'),
      );
    }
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
    try {
      final rows = _db.select(
        '''
        SELECT
          p.*,
          w.canonical_title,
          e.publisher_name
        FROM passages p
        JOIN works w ON w.work_id = p.work_id
        JOIN editions e ON e.edition_id = p.edition_id
        JOIN rights_matrix r ON r.edition_id = e.edition_id
        WHERE p.edition_id = ?
          AND p.work_id = ?
          AND p.seq_no BETWEEN ? AND ?
          AND r.allow_display = 1
        ORDER BY p.seq_no ASC
        ''',
        <Object?>[
          center.editionId,
          center.workId,
          center.seqNo - window,
          center.seqNo + window,
        ],
      );
      return Success<List<Passage>, DomainFailure>(
        rows.map(_mapPassage).toList(growable: false),
      );
    } catch (e) {
      return FailureResult<List<Passage>, DomainFailure>(
        CorpusNotFoundFailure('SQLite neighbor read error: $e'),
      );
    }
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
    try {
      final hasLang = langCode != null && langCode.trim().isNotEmpty;
      final langNorm = hasLang ? langCode.trim().toLowerCase() : null;
      final langClause = hasLang ? 'AND e.lang_code = ?' : '';
      final workIdList = workIds
          .map((w) => w.trim())
          .where((w) => w.isNotEmpty)
          .toList(growable: false);
      final hasWorkFilter = workIdList.isNotEmpty;
      final workPlaceholders = List<String>.filled(workIdList.length, '?').join(',');
      final workClause = hasWorkFilter ? 'AND p.work_id IN ($workPlaceholders)' : '';
      final cleanChapterFilters = chapterFilters
          .map((c) => c.trim())
          .where((c) => c.isNotEmpty)
          .toList(growable: false);
      final fetchLimit = 60 + excludePassageIds.length;
      final excludedIdValues = excludePassageIds.map((e) => e.value).toSet();

      // Reciprocal Rank Fusion (k = 60) across Chapter-Pinning + Situation-Graph + Two-Tier FTS5 + INT8 Vector.
      const rrfK = 60.0;
      final rrfScores = <String, double>{};
      final passageById = <String, Passage>{};
      final chapterMatchedIds = <String>{};

      // Signal 0: Strict Segment-Boundary Chapter Pinning (e.g. "2. Mektup" != "12. Mektup")
      if (cleanChapterFilters.isNotEmpty) {
        final candidateChapterRows = _db.select(
          '''
          SELECT
            p.*,
            w.canonical_title,
            e.publisher_name
          FROM passages p
          JOIN works w ON w.work_id = p.work_id
          JOIN editions e ON e.edition_id = p.edition_id
          JOIN rights_matrix r ON r.edition_id = e.edition_id
          WHERE $_canonicalPerWorkLangPredicate
            AND r.allow_display = 1
            $workClause
            $langClause
          ORDER BY p.seq_no ASC
          ''',
          <Object?>[
            if (hasWorkFilter) ...workIdList,
            if (hasLang) langNorm,
          ],
        );

        final chapterMatchCache = <String, bool>{};
        var chapterRank = 0;
        for (final row in candidateChapterRows) {
          final rawChapterPath = (row['chapter_path'] as String?) ?? '';
          final isMatch = chapterMatchCache.putIfAbsent(
            rawChapterPath,
            () => _normalizer.matchesChapterFilters(
              rawChapterPath,
              cleanChapterFilters,
            ),
          );
          if (!isMatch) continue;
          final passage = _mapPassage(row);
          passageById[passage.id.value] = passage;
          chapterMatchedIds.add(passage.id.value);
          // High base score so pure chapter requests ("2. Mektup'tan anlat") succeed
          // in canonical order, while topical hits inside the chapter rise to the top.
          final orderBonus = (0.14 - (chapterRank * 0.003)).clamp(0.0, 0.14);
          rrfScores[passage.id.value] = 0.78 + orderBonus;
          chapterRank++;
        }
      }

      // Signal 1: Curated Situation-to-Passage Graph
      if (themeCodes.isNotEmpty) {
        final placeholders =
            List<String>.filled(themeCodes.length, '?').join(',');
        final themeRows = _db.select(
          '''
          SELECT
            p.*,
            w.canonical_title,
            e.publisher_name,
            spl.relevance_rank
          FROM situation_passage_links spl
          JOIN passages p ON p.passage_id = spl.passage_id
          JOIN works w ON w.work_id = p.work_id
          JOIN editions e ON e.edition_id = p.edition_id
          JOIN rights_matrix r ON r.edition_id = e.edition_id
          WHERE spl.theme_code IN ($placeholders)
            AND $_canonicalPerWorkLangPredicate
            AND r.allow_display = 1
            $workClause
            $langClause
          ORDER BY spl.relevance_rank ASC
          LIMIT ?
          ''',
          <Object?>[
            ...themeCodes,
            if (hasWorkFilter) ...workIdList,
            if (hasLang) langNorm,
            fetchLimit,
          ],
        );
        for (var i = 0; i < themeRows.length; i++) {
          final passage = _mapPassage(themeRows[i]);
          passageById[passage.id.value] = passage;
          // Higher weight for editorial-approved situation matches
          rrfScores[passage.id.value] =
              (rrfScores[passage.id.value] ?? 0.0) + (35.0 / (rrfK + i + 1));
        }
      }

      // Signal 2A: High-precision multi-term AND + chapter-path weighted FTS5
      final coreTerms = _normalizer.tokenizeCoreTerms(query).toList()
        ..sort((a, b) => b.length.compareTo(a.length));
      final uniquePrefixTerms = <String>[];
      for (final term in coreTerms) {
        if (term.length < 3) continue;
        final isSubVariant = uniquePrefixTerms.any(
          (kept) => term.startsWith(kept) || kept.startsWith(term),
        );
        if (!isSubVariant) {
          uniquePrefixTerms.add(term);
        }
        if (uniquePrefixTerms.length >= 4) break;
      }

      if (uniquePrefixTerms.length >= 2) {
        final andExpr = uniquePrefixTerms.map((t) => '"$t"*').join(' AND ');
        final andRows = _db.select(
          '''
          SELECT
            p.*,
            w.canonical_title,
            e.publisher_name,
            bm25(passages_fts, 0.0, 4.0, 1.0) AS rank_score
          FROM passages_fts f
          JOIN passages p ON p.passage_id = f.passage_id
          JOIN works w ON w.work_id = p.work_id
          JOIN editions e ON e.edition_id = p.edition_id
          JOIN rights_matrix r ON r.edition_id = e.edition_id
          WHERE passages_fts MATCH ?
            AND $_canonicalPerWorkLangPredicate
            AND r.allow_display = 1
            AND r.allow_fts_index = 1
            $workClause
            $langClause
          ORDER BY rank_score ASC
          LIMIT ?
          ''',
          <Object?>[
            andExpr,
            if (hasWorkFilter) ...workIdList,
            if (hasLang) langNorm,
            fetchLimit,
          ],
        );

        for (var i = 0; i < andRows.length; i++) {
          final passage = _mapPassage(andRows[i]);
          passageById[passage.id.value] = passage;
          rrfScores[passage.id.value] =
              (rrfScores[passage.id.value] ?? 0.0) + (30.0 / (rrfK + i + 1));
        }
      }

      // Signal 2C: Conceptual Risale/lügat term boost (e.g. "büyük günahlar" -> kebair/masiyet/fisk/takva)
      final conceptualTerms = _normalizer.expandConceptualRisaleTerms(query);
      if (conceptualTerms.isNotEmpty) {
        final conceptExpr = conceptualTerms
            .take(4)
            .map((t) => '"$t"*')
            .join(' OR ');
        final conceptRows = _db.select(
          '''
          SELECT
            p.*,
            w.canonical_title,
            e.publisher_name,
            bm25(passages_fts, 0.0, 4.0, 1.0) AS rank_score
          FROM passages_fts f
          JOIN passages p ON p.passage_id = f.passage_id
          JOIN works w ON w.work_id = p.work_id
          JOIN editions e ON e.edition_id = p.edition_id
          JOIN rights_matrix r ON r.edition_id = e.edition_id
          WHERE passages_fts MATCH ?
            AND $_canonicalPerWorkLangPredicate
            AND r.allow_display = 1
            AND r.allow_fts_index = 1
            $workClause
            $langClause
          ORDER BY rank_score ASC
          LIMIT ?
          ''',
          <Object?>[
            conceptExpr,
            if (hasWorkFilter) ...workIdList,
            if (hasLang) langNorm,
            fetchLimit,
          ],
        );

        for (var i = 0; i < conceptRows.length; i++) {
          final passage = _mapPassage(conceptRows[i]);
          passageById[passage.id.value] = passage;
          rrfScores[passage.id.value] =
              (rrfScores[passage.id.value] ?? 0.0) + (28.0 / (rrfK + i + 1));
        }
      }

      // Signal 2B: Bidirectional lexicon-expanded FTS5 OR search (chapter-weighted BM25)
      final expandedTerms = _expandTokensWithLexicon(query);
      if (expandedTerms.isNotEmpty) {
        final ftsExpr = expandedTerms.take(24).map((t) => '"$t"*').join(' OR ');
        final ftsRows = _db.select(
          '''
          SELECT
            p.*,
            w.canonical_title,
            e.publisher_name,
            bm25(passages_fts, 0.0, 4.0, 1.0) AS rank_score
          FROM passages_fts f
          JOIN passages p ON p.passage_id = f.passage_id
          JOIN works w ON w.work_id = p.work_id
          JOIN editions e ON e.edition_id = p.edition_id
          JOIN rights_matrix r ON r.edition_id = e.edition_id
          WHERE passages_fts MATCH ?
            AND $_canonicalPerWorkLangPredicate
            AND r.allow_display = 1
            AND r.allow_fts_index = 1
            $workClause
            $langClause
          ORDER BY rank_score ASC
          LIMIT ?
          ''',
          <Object?>[
            ftsExpr,
            if (hasWorkFilter) ...workIdList,
            if (hasLang) langNorm,
            fetchLimit,
          ],
        );

        for (var i = 0; i < ftsRows.length; i++) {
          final passage = _mapPassage(ftsRows[i]);
          passageById[passage.id.value] = passage;
          rrfScores[passage.id.value] =
              (rrfScores[passage.id.value] ?? 0.0) + (25.0 / (rrfK + i + 1));
        }
      }

      // Signal 3: Flat INT8 Vector Scan (strictly matching embedding_model_rev + rights flag)
      final embedder = _queryEmbedder;
      if (embedder != null && query.trim().isNotEmpty) {
        final coreForEmbed = _normalizer.buildCoreSearchQuery(query);
        final embedInput = conceptualTerms.isNotEmpty
            ? '$coreForEmbed ${conceptualTerms.take(3).join(' ')}'
            : coreForEmbed;
        final queryVec = await embedder.embedQueryInt8(embedInput);
        final vecRows = _db.select(
          '''
          SELECT
            p.*,
            w.canonical_title,
            e.publisher_name,
            v.vector_blob
          FROM passage_vectors_meta v
          JOIN passages p ON p.passage_id = v.passage_id
          JOIN works w ON w.work_id = p.work_id
          JOIN editions e ON e.edition_id = p.edition_id
          JOIN rights_matrix r ON r.edition_id = e.edition_id
          WHERE v.embedding_model_rev = ?
            AND v.dimensions = ?
            AND $_canonicalPerWorkLangPredicate
            AND r.allow_display = 1
            AND r.allow_vector_index = 1
            $workClause
            $langClause
          ''',
          <Object?>[
            embedder.modelRevision,
            embedder.dimensions,
            if (hasWorkFilter) ...workIdList,
            if (hasLang) langNorm,
          ],
        );

        final vecScored = <({Passage passage, double sim})>[];
        for (final row in vecRows) {
          final rawBlob = row['vector_blob'] as Uint8List;
          final int8Vec = Int8List.sublistView(rawBlob);
          final sim = Int8VectorMath.cosineSimilarity(queryVec, int8Vec);
          if (sim > 0.05) {
            vecScored.add((passage: _mapPassage(row), sim: sim));
          }
        }
        vecScored.sort((a, b) => b.sim.compareTo(a.sim));

        for (var i = 0; i < vecScored.length && i < fetchLimit; i++) {
          final passage = vecScored[i].passage;
          passageById[passage.id.value] = passage;
          rrfScores[passage.id.value] =
              (rrfScores[passage.id.value] ?? 0.0) + (20.0 / (rrfK + i + 1));
        }
      }

      // Targeted work overview floor: when a user explicitly asks about a work
      // (e.g. "Ta'lîkât ne anlatıyor?"), top up with opening passages if needed.
      if (hasWorkFilter && rrfScores.length < limit) {
        final overviewRows = _db.select(
          '''
          SELECT
            p.*,
            w.canonical_title,
            e.publisher_name
          FROM passages p
          JOIN works w ON w.work_id = p.work_id
          JOIN editions e ON e.edition_id = p.edition_id
          JOIN rights_matrix r ON r.edition_id = e.edition_id
          WHERE p.work_id IN ($workPlaceholders)
            AND $_canonicalPerWorkLangPredicate
            AND r.allow_display = 1
            $langClause
          ORDER BY p.seq_no ASC
          LIMIT ?
          ''',
          <Object?>[
            ...workIdList,
            if (hasLang) langNorm,
            limit + excludedIdValues.length,
          ],
        );
        for (var i = 0; i < overviewRows.length; i++) {
          final passage = _mapPassage(overviewRows[i]);
          if (rrfScores.containsKey(passage.id.value)) continue;
          passageById[passage.id.value] = passage;
          rrfScores[passage.id.value] = (0.55 - (i * 0.01)).clamp(0.30, 0.55);
        }
      }

      final restrictToMatchedChapters = chapterMatchedIds.isNotEmpty;
      final ranked = rrfScores.entries
          .where(
            (entry) =>
                !restrictToMatchedChapters ||
                chapterMatchedIds.contains(entry.key),
          )
          .toList()
        ..sort((a, b) => b.value.compareTo(a.value));

      // Deduplicate anthology reprints sharing duplicateClusterId or normalized text prefix,
      // and exclude already-shown passages (along with their reprint clusters/prefixes).
      final seenClusters = <String>{};
      final seenFingerprints = <String>{};
      for (final excludedId in excludedIdValues) {
        final excluded = passageById[excludedId];
        if (excluded == null) continue;
        final c = excluded.duplicateClusterId;
        if (c != null && c.isNotEmpty) seenClusters.add(c);
        final fp = _normalizer.normalize(excluded.originalText);
        if (fp.isNotEmpty) {
          seenFingerprints.add(fp.length > 160 ? fp.substring(0, 160) : fp);
        }
      }
      final results = <VerifiedCitation>[];
      for (final entry in ranked) {
        if (excludedIdValues.contains(entry.key)) continue;
        final passage = passageById[entry.key]!;
        final cluster = passage.duplicateClusterId;
        final fp = _normalizer.normalize(passage.originalText);
        final prefix = fp.length > 160 ? fp.substring(0, 160) : fp;
        if (cluster != null && cluster.isNotEmpty && seenClusters.contains(cluster)) {
          continue;
        }
        if (prefix.isNotEmpty && seenFingerprints.contains(prefix)) {
          continue;
        }
        if (cluster != null && cluster.isNotEmpty) seenClusters.add(cluster);
        if (prefix.isNotEmpty) seenFingerprints.add(prefix);
        results.add(
          VerifiedCitation(
            passage: passage,
            retrievalScore: entry.value.clamp(0.0, 1.0),
          ),
        );
        if (results.length >= limit) break;
      }

      return Success<List<VerifiedCitation>, DomainFailure>(results);
    } catch (e) {
      return FailureResult<List<VerifiedCitation>, DomainFailure>(
        CorpusNotFoundFailure('SQLite FTS5 hybrid search failed: $e'),
      );
    }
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
    try {
      final targetCount = count.clamp(1, 7);
      final langNorm = (langCode != null && langCode.trim().isNotEmpty)
          ? langCode.trim().toLowerCase()
          : 'tr';
      final workIdList = workIds
          .map((w) => w.trim())
          .where((w) => w.isNotEmpty)
          .toList(growable: false);
      final hasWorkFilter = workIdList.isNotEmpty;
      final workPlaceholders =
          List<String>.filled(workIdList.length, '?').join(',');
      final workClause =
          hasWorkFilter ? 'AND p.work_id IN ($workPlaceholders)' : '';
      final cleanChapterFilters = chapterFilters
          .map((c) => c.trim())
          .where((c) => c.isNotEmpty)
          .toList(growable: false);
      final excludedIdValues = excludePassageIds.map((e) => e.value).toSet();

      final seenClusters = <String>{};
      final seenFingerprints = <String>{};
      if (excludedIdValues.isNotEmpty) {
        final exList = excludedIdValues.toList(growable: false);
        final exPlaceholders = List<String>.filled(exList.length, '?').join(',');
        final exRows = _db.select(
          '''
          SELECT duplicate_cluster_id, substr(original_text, 1, 240) AS text_head
          FROM passages
          WHERE passage_id IN ($exPlaceholders)
          ''',
          exList,
        );
        for (final row in exRows) {
          final cluster = row['duplicate_cluster_id'] as String?;
          if (cluster != null && cluster.isNotEmpty) {
            seenClusters.add(cluster);
          }
          final fp = _normalizer.normalize((row['text_head'] as String?) ?? '');
          if (fp.isNotEmpty) {
            seenFingerprints.add(fp.length > 160 ? fp.substring(0, 160) : fp);
          }
        }
      }

      List<({Passage passage, bool isCurated})> loadCandidates({
        required int minLen,
        required int maxLen,
        required bool requireAuthorRole,
      }) {
        final roleClause =
            requireAuthorRole ? "AND p.speaker_role = 'author'" : '';
        final rows = _db.select(
          '''
          SELECT
            p.*,
            w.canonical_title,
            e.publisher_name,
            CASE WHEN spl.passage_id IS NOT NULL THEN 1 ELSE 0 END AS is_curated
          FROM passages p
          JOIN works w ON w.work_id = p.work_id
          JOIN editions e ON e.edition_id = p.edition_id
          JOIN rights_matrix r ON r.edition_id = e.edition_id
          LEFT JOIN (
            SELECT DISTINCT passage_id FROM situation_passage_links
          ) spl ON spl.passage_id = p.passage_id
          WHERE $_canonicalPerWorkLangPredicate
            AND r.allow_display = 1
            AND e.lang_code = ?
            $roleClause
            AND length(p.original_text) BETWEEN ? AND ?
            AND LOWER(p.chapter_path) NOT LIKE '%fihrist%'
            AND LOWER(p.chapter_path) NOT LIKE '%içindekiler%'
            $workClause
          ORDER BY p.work_id ASC, p.seq_no ASC
          ''',
          <Object?>[
            langNorm,
            minLen,
            maxLen,
            if (hasWorkFilter) ...workIdList,
          ],
        );

        final chapterCache = <String, bool>{};
        final list = <({Passage passage, bool isCurated})>[];
        for (final row in rows) {
          final idVal = row['passage_id'] as String;
          if (excludedIdValues.contains(idVal)) continue;
          if (cleanChapterFilters.isNotEmpty) {
            final rawChapter = (row['chapter_path'] as String?) ?? '';
            final ok = chapterCache.putIfAbsent(
              rawChapter,
              () => _normalizer.matchesChapterFilters(
                rawChapter,
                cleanChapterFilters,
              ),
            );
            if (!ok) continue;
          }
          list.add((
            passage: _mapPassage(row),
            isCurated: (row['is_curated'] as int? ?? 0) == 1,
          ));
        }
        return list;
      }

      var candidates = loadCandidates(
        minLen: 160,
        maxLen: 4800,
        requireAuthorRole: true,
      );
      if (candidates.length < targetCount) {
        candidates = loadCandidates(
          minLen: 60,
          maxLen: 16000,
          requireAuthorRole: false,
        );
      }
      if (candidates.isEmpty) {
        return const Success<List<VerifiedCitation>, DomainFailure>(
          <VerifiedCitation>[],
        );
      }

      final rng = Random(seed ^ (excludedIdValues.length * 0x9E3779B9));
      final isScoped = hasWorkFilter || cleanChapterFilters.isNotEmpty;

      // Bucket either by chapter_path (when scoped to a specific work/chapter)
      // or by work_id (when sampling a mixed selection across the whole corpus).
      final buckets = <String, List<({Passage passage, bool isCurated})>>{};
      for (final item in candidates) {
        final key = isScoped ? item.passage.chapterPath : item.passage.workId;
        (buckets[key] ??= <({Passage passage, bool isCurated})>[]).add(item);
      }

      final prioritizedKeys = <String>[];
      final secondaryKeys = <String>[];
      for (final entry in buckets.entries) {
        final list = entry.value;
        final curated = list.where((x) => x.isCurated).toList()..shuffle(rng);
        final others = list.where((x) => !x.isCurated).toList()..shuffle(rng);
        buckets[entry.key] = <({Passage passage, bool isCurated})>[
          ...curated,
          ...others,
        ];
        final isRichBucket =
            curated.isNotEmpty || (!isScoped && list.length >= 6);
        if (isRichBucket) {
          prioritizedKeys.add(entry.key);
        } else {
          secondaryKeys.add(entry.key);
        }
      }
      prioritizedKeys.shuffle(rng);
      secondaryKeys.shuffle(rng);
      final orderedKeys = <String>[...prioritizedKeys, ...secondaryKeys];

      final selected = <Passage>[];
      final bucketCursor = <String, int>{
        for (final k in orderedKeys) k: 0,
      };

      bool tryAccept(Passage passage) {
        final cluster = passage.duplicateClusterId;
        if (cluster != null &&
            cluster.isNotEmpty &&
            seenClusters.contains(cluster)) {
          return false;
        }
        final head = passage.originalText.length > 240
            ? passage.originalText.substring(0, 240)
            : passage.originalText;
        final fp = _normalizer.normalize(head);
        final prefix = fp.length > 160 ? fp.substring(0, 160) : fp;
        if (prefix.isNotEmpty && seenFingerprints.contains(prefix)) {
          return false;
        }
        if (cluster != null && cluster.isNotEmpty) seenClusters.add(cluster);
        if (prefix.isNotEmpty) seenFingerprints.add(prefix);
        selected.add(passage);
        return true;
      }

      // Round-robin across distinct works (mixed mode) or distinct chapters (book mode).
      var madeProgress = true;
      while (selected.length < targetCount && madeProgress) {
        madeProgress = false;
        for (final key in orderedKeys) {
          if (selected.length >= targetCount) break;
          final list = buckets[key]!;
          var cursor = bucketCursor[key]!;
          while (cursor < list.length) {
            final candidate = list[cursor].passage;
            cursor++;
            bucketCursor[key] = cursor;
            if (tryAccept(candidate)) {
              madeProgress = true;
              break;
            }
          }
        }
      }

      final citations = <VerifiedCitation>[
        for (var i = 0; i < selected.length; i++)
          VerifiedCitation(
            passage: selected[i],
            retrievalScore: (0.92 - (i * 0.02)).clamp(0.75, 0.92),
          ),
      ];
      return Success<List<VerifiedCitation>, DomainFailure>(citations);
    } catch (e) {
      return FailureResult<List<VerifiedCitation>, DomainFailure>(
        CorpusNotFoundFailure('SQLite diverse passage sampling failed: $e'),
      );
    }
  }

  @override
  Future<Result<List<SituationTheme>, DomainFailure>> getAllThemes() async {
    try {
      final rows = _db.select('SELECT * FROM situation_themes ORDER BY theme_code ASC');
      final themes = rows.map((row) {
        final conceptsRaw = (row['risale_concepts_csv'] as String?) ?? '';
        final triggersRaw =
            (row['trigger_keywords_normalized'] as String?) ?? '';
        return SituationTheme(
          themeCode: row['theme_code'] as String,
          parentCategory: row['parent_category'] as String,
          displayTitleTr: row['display_title_tr'] as String,
          risaleConcepts: conceptsRaw
              .split(',')
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList(growable: false),
          triggerKeywordsNormalized: triggersRaw
              .split(',')
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList(growable: false),
        );
      }).toList(growable: false);
      return Success<List<SituationTheme>, DomainFailure>(themes);
    } catch (e) {
      return FailureResult<List<SituationTheme>, DomainFailure>(
        CorpusNotFoundFailure('Failed to load situation themes: $e'),
      );
    }
  }

  @override
  Future<Result<List<VerifiedBridgeCard>, DomainFailure>>
      getActiveCardsForThemes(List<String> themeCodes) async {
    if (themeCodes.isEmpty) {
      return const Success<List<VerifiedBridgeCard>, DomainFailure>(
        <VerifiedBridgeCard>[],
      );
    }
    try {
      final placeholders = List<String>.filled(themeCodes.length, '?').join(',');
      final rows = _db.select(
        '''
        SELECT * FROM verified_bridge_cards
        WHERE theme_code IN ($placeholders) AND is_revoked = 0
        ''',
        themeCodes,
      );

      final cards = rows.map((row) {
        final decoded =
            jsonDecode(row['cited_passage_ids_json'] as String) as List<dynamic>;
        final citedIds = decoded
            .whereType<String>()
            .map(PassageId.new)
            .toList(growable: false);
        return VerifiedBridgeCard(
          cardId: row['card_id'] as String,
          themeCode: row['theme_code'] as String,
          titleTr: row['title_tr'] as String,
          summaryStrictTr: row['summary_strict_tr'] as String,
          citedPassageIds: citedIds,
          reviewer1Id: row['reviewer_1_id'] as String,
          reviewer2Id: row['reviewer_2_id'] as String,
          isRevoked: (row['is_revoked'] as int) == 1,
        );
      }).toList(growable: false);

      return Success<List<VerifiedBridgeCard>, DomainFailure>(cards);
    } catch (e) {
      return FailureResult<List<VerifiedBridgeCard>, DomainFailure>(
        CorpusNotFoundFailure('Failed to load bridge cards: $e'),
      );
    }
  }

  @override
  Future<Result<List<LexiconEntry>, DomainFailure>> lookupTerm(
    String rawTerm,
  ) async {
    final norm = _normalizer.normalize(rawTerm);
    if (norm.isEmpty) {
      return const Success<List<LexiconEntry>, DomainFailure>(<LexiconEntry>[]);
    }
    try {
      final rows = _db.select(
        '''
        SELECT DISTINCT l.*
        FROM lexicon_entries l
        LEFT JOIN lexicon_synonyms s ON s.entry_id = l.entry_id
        WHERE l.normalized_headword = ?
           OR s.synonym_normalized = ?
           OR l.normalized_headword LIKE ?
        LIMIT 10
        ''',
        <Object?>[norm, norm, '$norm%'],
      );

      final entries = rows
          .map(
            (row) => LexiconEntry(
              entryId: row['entry_id'] as String,
              headword: row['headword'] as String,
              shortGloss: row['short_gloss'] as String,
              sourceLicense: row['source_license'] as String,
              ottomanScript: row['ottoman_script'] as String?,
              rootOrigin: row['root_origin'] as String?,
              contextualNote: row['contextual_note'] as String?,
            ),
          )
          .toList(growable: false);

      return Success<List<LexiconEntry>, DomainFailure>(entries);
    } catch (e) {
      return FailureResult<List<LexiconEntry>, DomainFailure>(
        CorpusNotFoundFailure('Lexicon lookup failed: $e'),
      );
    }
  }

  @override
  Future<Result<List<LexiconEntry>, DomainFailure>> findTermsInText(
    String text, {
    int limit = 10,
  }) async {
    final normText = _normalizer.normalize(text);
    if (normText.isEmpty) {
      return const Success<List<LexiconEntry>, DomainFailure>(<LexiconEntry>[]);
    }
    try {
      _lexiconIndexCache ??= _db.select('SELECT * FROM lexicon_entries').map(
        (row) {
          final entry = LexiconEntry(
            entryId: row['entry_id'] as String,
            headword: row['headword'] as String,
            shortGloss: row['short_gloss'] as String,
            sourceLicense: row['source_license'] as String,
            ottomanScript: row['ottoman_script'] as String?,
            rootOrigin: row['root_origin'] as String?,
            contextualNote: row['contextual_note'] as String?,
          );
          final normHw = (row['normalized_headword'] as String?) ??
              _normalizer.normalize(entry.headword);
          return (normHeadword: normHw, entry: entry);
        },
      ).where((item) => item.normHeadword.length >= 3).toList(growable: false);

      final stemmedTokens = _normalizer.tokenizeWithStems(text);
      final matched = <LexiconEntry>[];
      final seenHeadwords = <String>{};
      for (final item in _lexiconIndexCache!) {
        if (seenHeadwords.contains(item.normHeadword)) continue;
        if (_normalizer.matchesNormalizedKeyword(
          normalizedText: normText,
          stemmedTokens: stemmedTokens,
          normalizedKeyword: item.normHeadword,
        )) {
          seenHeadwords.add(item.normHeadword);
          matched.add(item.entry);
          if (matched.length >= limit) break;
        }
      }
      return Success<List<LexiconEntry>, DomainFailure>(matched);
    } catch (e) {
      return FailureResult<List<LexiconEntry>, DomainFailure>(
        CorpusNotFoundFailure('Lexicon text scan failed: $e'),
      );
    }
  }

  @override
  Future<Result<List<AlignedTranslation>, DomainFailure>>
      getApprovedAlignments({
    required PassageId sourcePassageId,
    String? targetLangCode,
  }) async {
    try {
      final args = <Object?>[sourcePassageId.value];
      final langClause = targetLangCode != null ? 'AND te.lang_code = ?' : '';
      if (targetLangCode != null) args.add(targetLangCode);

      final rows = _db.select(
        '''
        SELECT
          a.alignment_id,
          a.source_passage_id,
          a.target_passage_id,
          a.relation_type,
          a.confidence_score,
          a.approval_status,
          sp.sha256_utf8 AS source_sha,
          se.lang_code AS source_lang,
          tp.original_text AS target_text,
          tp.sha256_utf8 AS target_sha,
          te.lang_code AS target_lang,
          te.script_code AS target_script,
          te.publisher_name AS target_publisher,
          te.translator_name AS target_translator
        FROM passage_alignments a
        JOIN passages sp ON sp.passage_id = a.source_passage_id
        JOIN editions se ON se.edition_id = sp.edition_id
        JOIN passages tp ON tp.passage_id = a.target_passage_id
        JOIN editions te ON te.edition_id = tp.edition_id
        JOIN rights_matrix tr ON tr.edition_id = te.edition_id
        WHERE a.source_passage_id = ?
          AND a.approval_status = 'approved'
          AND tr.allow_display = 1
          $langClause
        ORDER BY te.lang_code ASC
        ''',
        args,
      );

      final aligned = <AlignedTranslation>[];
      for (final row in rows) {
        final sourceLang = row['source_lang'] as String;
        final targetLang = row['target_lang'] as String;
        final sourceSha = row['source_sha'] as String;
        final targetSha = row['target_sha'] as String;
        // R47 Guard: Reject Turkish fallback text disguised as another language.
        if (sourceLang != targetLang && sourceSha == targetSha) {
          continue;
        }
        aligned.add(
          AlignedTranslation(
            alignmentId: row['alignment_id'] as String,
            sourcePassageId: PassageId(row['source_passage_id'] as String),
            targetPassageId: PassageId(row['target_passage_id'] as String),
            targetLangCode: targetLang,
            targetScriptCode: row['target_script'] as String,
            targetText: row['target_text'] as String,
            publisherName: row['target_publisher'] as String,
            translatorName: row['target_translator'] as String?,
            relationType: _parseRelation(row['relation_type'] as String),
            confidenceScore: (row['confidence_score'] as num).toDouble(),
            approvalStatus: AlignmentApprovalStatus.approved,
          ),
        );
      }

      return Success<List<AlignedTranslation>, DomainFailure>(aligned);
    } catch (e) {
      return FailureResult<List<AlignedTranslation>, DomainFailure>(
        CorpusNotFoundFailure('SQLite alignment lookup failed: $e'),
      );
    }
  }

  @override
  Future<Result<List<AlignedTranslation>, DomainFailure>>
      getHighConfidenceParallelPassages({
    required PassageId sourcePassageId,
    String? targetLangCode,
    double minConfidence = 0.90,
  }) async {
    try {
      final hasLang = targetLangCode != null && targetLangCode.trim().isNotEmpty;
      final langNorm = hasLang ? targetLangCode.trim().toLowerCase() : null;
      final langClause = hasLang ? 'AND te.lang_code = ?' : '';
      final args = <Object?>[
        sourcePassageId.value,
        sourcePassageId.value,
        minConfidence,
        if (hasLang) langNorm,
      ];

      final rows = _db.select(
        '''
        SELECT
          a.alignment_id,
          CASE
            WHEN a.source_passage_id = ? THEN a.source_passage_id
            ELSE a.target_passage_id
          END AS source_passage_id,
          CASE
            WHEN a.source_passage_id = ? THEN a.target_passage_id
            ELSE a.source_passage_id
          END AS target_passage_id,
          a.relation_type,
          a.confidence_score,
          a.approval_status,
          sp.sha256_utf8 AS source_sha,
          se.lang_code AS source_lang,
          tp.original_text AS target_text,
          tp.sha256_utf8 AS target_sha,
          te.lang_code AS target_lang,
          te.script_code AS target_script,
          te.publisher_name AS target_publisher,
          te.translator_name AS target_translator
        FROM passage_alignments a
        JOIN passages sp ON sp.passage_id = CASE
          WHEN a.source_passage_id = ? THEN a.source_passage_id
          ELSE a.target_passage_id
        END
        JOIN editions se ON se.edition_id = sp.edition_id
        JOIN passages tp ON tp.passage_id = CASE
          WHEN a.source_passage_id = ? THEN a.target_passage_id
          ELSE a.source_passage_id
        END
        JOIN editions te ON te.edition_id = tp.edition_id
        JOIN rights_matrix tr ON tr.edition_id = te.edition_id
        WHERE (a.source_passage_id = ? OR a.target_passage_id = ?)
          AND a.approval_status IN ('approved', 'candidate')
          AND a.confidence_score >= ?
          AND tr.allow_display = 1
          $langClause
        ORDER BY
          CASE WHEN a.approval_status = 'approved' THEN 0 ELSE 1 END ASC,
          a.confidence_score DESC,
          te.lang_code ASC
        ''',
        <Object?>[
          sourcePassageId.value,
          sourcePassageId.value,
          sourcePassageId.value,
          sourcePassageId.value,
          ...args,
        ],
      );

      final aligned = <AlignedTranslation>[];
      for (final row in rows) {
        final sourceLang = row['source_lang'] as String;
        final targetLang = row['target_lang'] as String;
        final sourceSha = row['source_sha'] as String;
        final targetSha = row['target_sha'] as String;
        // R47 Guard: Reject identical text disguised as a different language.
        if (sourceLang != targetLang && sourceSha == targetSha) {
          continue;
        }
        final statusRaw = (row['approval_status'] as String?) ?? 'candidate';
        final status = switch (statusRaw) {
          'approved' => AlignmentApprovalStatus.approved,
          'rejected' => AlignmentApprovalStatus.rejected,
          _ => AlignmentApprovalStatus.candidate,
        };
        aligned.add(
          AlignedTranslation(
            alignmentId: row['alignment_id'] as String,
            sourcePassageId: PassageId(row['source_passage_id'] as String),
            targetPassageId: PassageId(row['target_passage_id'] as String),
            targetLangCode: targetLang,
            targetScriptCode: row['target_script'] as String,
            targetText: row['target_text'] as String,
            publisherName: row['target_publisher'] as String,
            translatorName: row['target_translator'] as String?,
            relationType: _parseRelation(row['relation_type'] as String),
            confidenceScore: (row['confidence_score'] as num).toDouble(),
            approvalStatus: status,
          ),
        );
      }

      return Success<List<AlignedTranslation>, DomainFailure>(aligned);
    } catch (e) {
      return FailureResult<List<AlignedTranslation>, DomainFailure>(
        CorpusNotFoundFailure('SQLite parallel passage lookup failed: $e'),
      );
    }
  }

  AlignmentRelationType _parseRelation(String raw) {
    return switch (raw) {
      '1:n' => AlignmentRelationType.oneToMany,
      'n:m' => AlignmentRelationType.manyToMany,
      'approximate' => AlignmentRelationType.approximate,
      _ => AlignmentRelationType.oneToOne,
    };
  }

  List<String> _expandTokensWithLexicon(String rawQuery) {
    final expanded = <String>{
      ..._normalizer.tokenizeCoreTerms(rawQuery),
      ..._normalizer.expandConceptualRisaleTerms(rawQuery),
    };
    if (expanded.isEmpty) return const <String>[];

    final lookupList = expanded.toList(growable: false);
    final placeholders = List<String>.filled(lookupList.length, '?').join(',');

    // Modern TR synonym -> Ottoman headword
    final headwordRows = _db.select(
      '''
      SELECT DISTINCT l.normalized_headword
      FROM lexicon_synonyms s
      JOIN lexicon_entries l ON l.entry_id = s.entry_id
      WHERE s.synonym_normalized IN ($placeholders)
      ''',
      lookupList,
    );
    for (final row in headwordRows) {
      final hw = (row['normalized_headword'] as String?) ?? '';
      if (hw.length >= 2) expanded.add(hw);
      if (expanded.length >= 24) break;
    }

    // Ottoman headword -> modern TR synonyms (bidirectional expansion)
    if (expanded.length < 24) {
      final synonymRows = _db.select(
        '''
        SELECT DISTINCT s.synonym_normalized
        FROM lexicon_entries l
        JOIN lexicon_synonyms s ON s.entry_id = l.entry_id
        WHERE l.normalized_headword IN ($placeholders)
        ''',
        lookupList,
      );
      for (final row in synonymRows) {
        final syn = (row['synonym_normalized'] as String?) ?? '';
        if (syn.length >= 3 && !syn.contains(' ')) expanded.add(syn);
        if (expanded.length >= 24) break;
      }
    }

    return expanded.take(24).toList(growable: false);
  }

  Passage _mapPassage(Row row) {
    return Passage(
      id: PassageId(row['passage_id'] as String),
      editionId: row['edition_id'] as String,
      workId: row['work_id'] as String,
      workTitle: row['canonical_title'] as String,
      publisherName: row['publisher_name'] as String,
      chapterPath: row['chapter_path'] as String,
      seqNo: row['seq_no'] as int,
      pageRef: row['page_ref'] as String,
      originalText: row['original_text'] as String,
      sha256Utf8: Sha256Hex(row['sha256_utf8'] as String),
      speakerRole: _parseSpeakerRole(row['speaker_role'] as String),
      speakerName: row['speaker_name'] as String,
      recipientName: row['recipient_name'] as String?,
      duplicateClusterId: row['duplicate_cluster_id'] as String?,
    );
  }

  SpeakerRole _parseSpeakerRole(String raw) {
    return switch (raw) {
      'recipient' => SpeakerRole.recipient,
      'quoted_person' => SpeakerRole.quotedPerson,
      'quran_verse' => SpeakerRole.quranVerse,
      'hadith' => SpeakerRole.hadith,
      'prayer' => SpeakerRole.prayer,
      'editorial_header' => SpeakerRole.editorialHeader,
      _ => SpeakerRole.author,
    };
  }
}
