import 'package:core_domain/core_domain.dart';

import 'entities.dart';

/// ISP Port 1: Read-only access to canonical works, passages, and surrounding context.
abstract interface class CorpusReadPort {
  Future<Result<List<WorkSummary>, DomainFailure>> listWorks();

  Future<Result<List<Passage>, DomainFailure>> listPassagesForWork(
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
}
