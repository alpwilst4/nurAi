import 'dart:math' as math;
import 'dart:typed_data';

import 'package:corpus_domain/corpus_domain.dart';

/// DIP port for native ONNX Runtime / LiteRT semantic text embedder
/// (e.g., `intfloat/multilingual-e5-small` or `google/embeddinggemma-2` Matryoshka 256-dim).
abstract interface class NativeEmbeddingRunnerPort {
  Future<bool> isModelReady(String modelRevision);

  /// Computes a float32 query embedding vector for the given text (prefix applied by caller).
  Future<List<double>> embedFloat32({
    required String modelRevision,
    required String inputText,
    required int targetDimensions,
  });
}

/// Real neural semantic query embedder adapter with deterministic L2-normalization
/// and symmetric INT8 quantization (`[-127, 127]`) matching `ml/scripts/compute_corpus_embeddings.py`.
final class NativeSemanticQueryEmbedder implements QueryEmbedderPort {
  const NativeSemanticQueryEmbedder({
    required NativeEmbeddingRunnerPort runner,
    required this.modelRevision,
    this.dimensions = 256,
    this.queryPrefix = 'query: ',
  }) : _runner = runner;

  final NativeEmbeddingRunnerPort _runner;

  @override
  final String modelRevision;

  @override
  final int dimensions;

  /// E5-family models expect `"query: "` prefix on queries and `"passage: "` on passages.
  final String queryPrefix;

  Future<bool> isReady() => _runner.isModelReady(modelRevision);

  @override
  Future<List<int>> embedQueryInt8(String normalizedQuery) async {
    final prefixed =
        queryPrefix.isEmpty ? normalizedQuery : '$queryPrefix$normalizedQuery';
    final raw = await _runner.embedFloat32(
      modelRevision: modelRevision,
      inputText: prefixed,
      targetDimensions: dimensions,
    );
    return quantizeFloat32ToInt8(raw, targetDimensions: dimensions);
  }

  /// Truncates (Matryoshka), L2-normalizes, and quantizes to INT8 `[-127, 127]`.
  static Int8List quantizeFloat32ToInt8(
    List<double> raw, {
    int targetDimensions = 256,
  }) {
    final out = Int8List(targetDimensions);
    final usableLen = math.min(raw.length, targetDimensions);
    if (usableLen == 0) return out;

    var sumSq = 0.0;
    for (var i = 0; i < usableLen; i++) {
      final v = raw[i];
      sumSq += v * v;
    }
    final norm = math.sqrt(sumSq);
    if (norm == 0.0) return out;

    for (var i = 0; i < usableLen; i++) {
      out[i] = ((raw[i] / norm) * 127.0).round().clamp(-127, 127);
    }
    return out;
  }
}

/// Selects the active embedder whose `modelRevision` is present in `corpus_pack.db`,
/// automatically choosing neural ONNX/LiteRT when installed and falling back safely.
final class RevisionMatchedQueryEmbedder implements QueryEmbedderPort {
  RevisionMatchedQueryEmbedder({
    required this.activeEmbedder,
  });

  final QueryEmbedderPort activeEmbedder;

  static Future<RevisionMatchedQueryEmbedder> selectForPack({
    required Set<String> packVectorRevisions,
    required List<NativeSemanticQueryEmbedder> neuralCandidates,
    required QueryEmbedderPort fallbackEmbedder,
  }) async {
    for (final candidate in neuralCandidates) {
      if (packVectorRevisions.contains(candidate.modelRevision) &&
          await candidate.isReady()) {
        return RevisionMatchedQueryEmbedder(activeEmbedder: candidate);
      }
    }
    return RevisionMatchedQueryEmbedder(activeEmbedder: fallbackEmbedder);
  }

  @override
  String get modelRevision => activeEmbedder.modelRevision;

  @override
  int get dimensions => activeEmbedder.dimensions;

  @override
  Future<List<int>> embedQueryInt8(String normalizedQuery) {
    return activeEmbedder.embedQueryInt8(normalizedQuery);
  }
}
