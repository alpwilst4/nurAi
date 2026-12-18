import 'package:corpus_data/corpus_data.dart';
import 'package:test/test.dart';

final class _FakeNativeEmbeddingRunner implements NativeEmbeddingRunnerPort {
  _FakeNativeEmbeddingRunner({required this.readyModels});

  final Set<String> readyModels;
  String? lastInputText;

  @override
  Future<bool> isModelReady(String modelRevision) async {
    return readyModels.contains(modelRevision);
  }

  @override
  Future<List<double>> embedFloat32({
    required String modelRevision,
    required String inputText,
    required int targetDimensions,
  }) async {
    lastInputText = inputText;
    // Deterministic 384-dim mock vector truncated to targetDimensions via Matryoshka slice
    return List<double>.generate(
      384,
      (i) => i == 0 ? 3.0 : (i == 1 ? 4.0 : 0.0),
    );
  }
}

void main() {
  test(
    'NativeSemanticQueryEmbedder applies E5 query prefix and L2-normalizes to INT8',
    () async {
      final runner = _FakeNativeEmbeddingRunner(
        readyModels: {'multilingual-e5-small-int8-256'},
      );
      final embedder = NativeSemanticQueryEmbedder(
        runner: runner,
        modelRevision: 'multilingual-e5-small-int8-256',
      );

      final vec = await embedder.embedQueryInt8('umutsuzluk ve tevekkul');
      expect(runner.lastInputText, equals('query: umutsuzluk ve tevekkul'));
      expect(vec.length, equals(256));
      // [3, 4, 0...] normalized -> [0.6, 0.8] * 127 -> [76, 102]
      expect(vec[0], equals(76));
      expect(vec[1], equals(102));
      expect(vec[2], equals(0));
    },
  );

  test(
    'RevisionMatchedQueryEmbedder picks neural embedder when pack matches, else fallback',
    () async {
      final runner = _FakeNativeEmbeddingRunner(
        readyModels: {'embeddinggemma-2-int8-256'},
      );
      final neural = NativeSemanticQueryEmbedder(
        runner: runner,
        modelRevision: 'embeddinggemma-2-int8-256',
        queryPrefix: '',
      );
      const fallback = HashedTrigramInt8Embedder();

      final matched = await RevisionMatchedQueryEmbedder.selectForPack(
        packVectorRevisions: {'embeddinggemma-2-int8-256'},
        neuralCandidates: [neural],
        fallbackEmbedder: fallback,
      );
      expect(matched.modelRevision, equals('embeddinggemma-2-int8-256'));

      final mismatched = await RevisionMatchedQueryEmbedder.selectForPack(
        packVectorRevisions: {'hashed-trigram-int8-v1'},
        neuralCandidates: [neural],
        fallbackEmbedder: fallback,
      );
      expect(mismatched.modelRevision, equals('hashed-trigram-int8-v1'));
    },
  );
}
