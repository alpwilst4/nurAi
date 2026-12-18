import 'dart:math' as math;
import 'dart:typed_data';

import 'package:corpus_domain/corpus_domain.dart';

import 'turkish_text_normalizer.dart';

/// Fast flat INT8 cosine similarity scorer for 256-dim quantized embeddings
/// (50,000 passages x 256 bytes = 12.8 MB, PDF Section 11).
final class Int8VectorMath {
  const Int8VectorMath._();

  static double cosineSimilarity(List<int> a, Int8List b) {
    if (a.length != b.length || a.isEmpty) return 0.0;
    var dot = 0;
    var normA = 0;
    var normB = 0;
    for (var i = 0; i < a.length; i++) {
      final va = a[i];
      final vb = b[i];
      dot += va * vb;
      normA += va * va;
      normB += vb * vb;
    }
    if (normA == 0 || normB == 0) return 0.0;
    return dot / (math.sqrt(normA) * math.sqrt(normB));
  }
}

/// Deterministic 256-dim INT8 character-trigram embedder matching corpus-packager's
/// test vector generator (`hashed-trigram-int8-v1`). Replaced in production by ONNX /
/// LiteRT EmbeddingGemma 1/2 or multilingual-e5-small via DIP without changing SQLite search logic.
final class HashedTrigramInt8Embedder implements QueryEmbedderPort {
  const HashedTrigramInt8Embedder({
    TurkishTextNormalizer? normalizer,
  }) : _normalizer = normalizer ?? const TurkishTextNormalizer();

  final TurkishTextNormalizer _normalizer;

  @override
  String get modelRevision => 'hashed-trigram-int8-v1';

  @override
  int get dimensions => 256;

  @override
  Future<List<int>> embedQueryInt8(String normalizedQuery) async {
    return computeInt8Vector(_normalizer.normalize(normalizedQuery));
  }

  static Int8List computeInt8Vector(String normalizedText) {
    final accum = List<double>.filled(256, 0.0);
    final padded = ' $normalizedText ';
    if (padded.length >= 3) {
      for (var i = 0; i <= padded.length - 3; i++) {
        final h = _fnv1a32(padded.substring(i, i + 3));
        final bucket = h & 0xFF;
        final sign = ((h >> 8) & 1) == 0 ? 1.0 : -1.0;
        accum[bucket] += sign;
      }
    }

    var sumSq = 0.0;
    for (final v in accum) {
      sumSq += v * v;
    }
    final norm = math.sqrt(sumSq);
    final result = Int8List(256);
    if (norm == 0.0) return result;

    for (var i = 0; i < 256; i++) {
      final scaled = ((accum[i] / norm) * 127.0).round().clamp(-127, 127);
      result[i] = scaled;
    }
    return result;
  }

  static int _fnv1a32(String s) {
    var hash = 0x811c9dc5;
    for (var i = 0; i < s.length; i++) {
      hash ^= s.codeUnitAt(i);
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash;
  }
}
