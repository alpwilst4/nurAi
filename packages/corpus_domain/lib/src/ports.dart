import 'package:core_domain/core_domain.dart';

import 'entities.dart';

/// ISP Port 1: Read-only access to canonical works, passages, and surrounding context.
abstract interface class CorpusReadPort {
  Future<Result<List<WorkSummary>, DomainFailure>> listWorks({
    String? langCode,
  });

  Future<Result<List<Passage>, DomainFailure>> listPassagesForWork(
    String workId, {
    String? langCode,
  });

  /// Lists distinct licensed canonical language codes available for [workId] (e.g. `['tr', 'ar', 'en']`).
  Future<Result<List<String>, DomainFailure>> listAvailableLanguagesForWork(
    String workId,
  );

  Future<Result<Passage, DomainFailure>> getPassageById(PassageId id);

  Future<Result<List<Passage>, DomainFailure>> getPassagesByIds(
    List<PassageId> ids,
  );

  /// Fetches immediate preceding and following paragraphs ("Once ve Sonra").
  Future<Result<List<Passage>, DomainFailure>> getNeighborPassages({
    required PassageId centerId,
    int window = 1,
  });
}

/// ISP Port 2: Hybrid local retrieval (FTS5 + Dictionary Expansion + optional INT8 Vector).
abstract interface class HybridSearchPort {
  Future<Result<List<VerifiedCitation>, DomainFailure>> searchPassages({
    required String query,
    required List<String> themeCodes,
    int limit = 5,
    String? langCode,
    Set<PassageId> excludePassageIds = const <PassageId>{},
    Set<String> workIds = const <String>{},
    List<String> chapterFilters = const <String>[],
  });

  /// Samples [count] substantive, non-duplicate author passages either across
  /// distinct works (when [workIds] is empty) or across distinct chapters within
  /// [workIds] / [chapterFilters], prioritizing curated gems while respecting
  /// [excludePassageIds] and deterministic [seed] variation.
  Future<Result<List<VerifiedCitation>, DomainFailure>> sampleDiversePassages({
    required int count,
    Set<String> workIds = const <String>{},
    List<String> chapterFilters = const <String>[],
    String? langCode,
    Set<PassageId> excludePassageIds = const <PassageId>{},
    int seed = 0,
  });
}

/// ISP Port 3: Curated life-situation ontology & dual-reviewed bridge cards.
abstract interface class SituationGraphPort {
  Future<Result<List<SituationTheme>, DomainFailure>> getAllThemes();

  Future<Result<List<VerifiedBridgeCard>, DomainFailure>> getActiveCardsForThemes(
    List<String> themeCodes,
  );
}

/// ISP Port 4: Lexicon lookup independent of chatbot/AI.
abstract interface class LexiconLookupPort {
  Future<Result<List<LexiconEntry>, DomainFailure>> lookupTerm(String rawTerm);

  /// Scans [text] offline for known Ottoman/Risale lexicon headwords using word boundaries.
  Future<Result<List<LexiconEntry>, DomainFailure>> findTermsInText(
    String text, {
    int limit = 10,
  });
}

/// ISP Port 5: On-device quantized INT8 query embedder (e.g., EmbeddingGemma / multilingual-e5-small).
/// Enforces strict model revision matching so vectors from incompatible models are never mixed.
abstract interface class QueryEmbedderPort {
  String get modelRevision;
  int get dimensions;
  Future<List<int>> embedQueryInt8(String normalizedQuery);
}

/// ISP Port 6: Read-only multilingual paragraph alignment lookup (Phase 4 / v2.0).
/// Enforces R47: never returns Turkish fallback text disguised as a target-language translation.
abstract interface class PassageAlignmentPort {
  Future<Result<List<AlignedTranslation>, DomainFailure>>
      getApprovedAlignments({
    required PassageId sourcePassageId,
    String? targetLangCode,
  });

  /// Fetches high-confidence parallel passages (including `candidate` alignments)
  /// strictly for auxiliary RAG meaning-verification context, enforcing R47
  /// (never returning identical text disguised as a different language).
  Future<Result<List<AlignedTranslation>, DomainFailure>>
      getHighConfidenceParallelPassages({
    required PassageId sourcePassageId,
    String? targetLangCode,
    double minConfidence = 0.90,
  });
}
