import 'dart:io';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_data/corpus_data.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:nurai_mobile/services/native_device_runtime_bridge.dart';
import 'package:nurai_mobile/services/on_device_benchmark_runner.dart';

final class _MockInferenceEngine implements LocalInferenceEnginePort {
  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) async {
    return const Success<String, DomainFailure>(
      '{"detected_theme_codes":["umutsuzluk_basarisizlik"],"claims":[],"abstain":true}',
    );
  }
}

final class _MockTelemetryPort implements DeviceTelemetryPort {
  const _MockTelemetryPort();

  @override
  Future<DeviceTelemetrySnapshot> readTelemetry() async {
    return const DeviceTelemetrySnapshot(
      totalRamMb: 8192,
      availableRamMb: 4096,
      isMemoryUnderPressure: false,
      isThermallyThrottled: false,
      batteryPercent: 95,
      isLowBattery: false,
      platform: 'android',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const llmChannel = MethodChannel('com.nurai/local_llm');
  const embedderChannel = MethodChannel('com.nurai/semantic_embedder');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(llmChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(embedderChannel, null);
  });

  test('MethodChannelRuntimeCapabilitiesBridge parses native capability flags', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(llmChannel, (call) async {
      if (call.method == 'getRuntimeCapabilities') {
        return <String, Object?>{
          'llamaNativeLinked': true,
          'liteRtNativeLinked': false,
          'embedderNativeLinked': true,
          'platform': 'android',
        };
      }
      return null;
    });

    const bridge = MethodChannelRuntimeCapabilitiesBridge();
    final caps = await bridge.readCapabilities();
    expect(caps.llamaNativeLinked, isTrue);
    expect(caps.liteRtNativeLinked, isFalse);
    expect(caps.embedderNativeLinked, isTrue);
    expect(caps.hasAnyLlmRuntime, isTrue);
    expect(caps.summaryLabel, contains('llama.cpp'));
    expect(caps.summaryLabel, contains('Nöral Embedder'));
  });

  test('MethodChannelLlamaRunner, LiteRtBridge, and SemanticEmbeddingRunner dispatch over channels', () async {
    final tempDir = Directory.systemTemp.createTempSync('nurai_native_bridge_');
    try {
      final gguf = File('${tempDir.path}/model.gguf')..writeAsBytesSync(const <int>[1, 2, 3, 4]);
      final litert = File('${tempDir.path}/gemma.litertlm')
        ..writeAsBytesSync(const <int>[1, 2, 3, 4]);
      var cancelled = false;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(llmChannel, (call) async {
        switch (call.method) {
          case 'isLlamaReady':
          case 'isLiteRtReady':
            return true;
          case 'runLlamaGbnf':
            return '{"abstain":true,"claims":[]}';
          case 'runLiteRtStructured':
            return '{"abstain":false,"claims":[]}';
          case 'cancel':
            cancelled = true;
            return null;
          default:
            return null;
        }
      });

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(embedderChannel, (call) async {
        if (call.method == 'isModelReady') return true;
        if (call.method == 'embedFloat32') {
          return List<double>.filled(256, 0.25);
        }
        return null;
      });

      final llama = MethodChannelLlamaRunner(modelPath: gguf.path);
      expect(await llama.isModelLoaded(), isTrue);
      expect(
        await llama.runCompletionWithGbnf(
          modelPath: gguf.path,
          prompt: 'p',
          gbnfGrammar: 'root ::= "{}"',
          maxTokens: 64,
          contextTokens: 2048,
          temperature: 0.0,
        ),
        '{"abstain":true,"claims":[]}',
      );
      await llama.cancelActiveRun();
      expect(cancelled, isTrue);

      final litertBridge = MethodChannelLiteRtBridge(taskBundlePath: litert.path);
      expect(await litertBridge.isPackageReady(), isTrue);
      expect(
        await litertBridge.generateStructuredResponse(
          taskBundlePath: litert.path,
          systemInstruction: 'sys',
          userPayload: 'user',
          jsonSchema: 'root ::= "{}"',
          maxOutputTokens: 64,
        ),
        '{"abstain":false,"claims":[]}',
      );

      const embedRunner = MethodChannelSemanticEmbeddingRunner();
      expect(await embedRunner.isModelReady('multilingual-e5-small-int8-256'), isTrue);
      final vec = await embedRunner.embedFloat32(
        modelRevision: 'multilingual-e5-small-int8-256',
        inputText: 'query: test',
        targetDimensions: 256,
      );
      expect(vec.length, 256);
    } finally {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('AutoSelectingLocalInferenceEngine prefers .litertlm over .gguf and handles empty dir', () async {
    final tempDir = Directory.systemTemp.createTempSync('nurai_autoselect_');
    try {
      final emptyEngine = AutoSelectingLocalInferenceEngine(modelsDirectory: tempDir);
      final emptyRes = await emptyEngine.generateConstrainedJson(
        systemInstruction: 's',
        promptPayload: 'p',
        jsonGrammarSchema: 'g',
        maxOutputTokens: 32,
      );
      expect(emptyRes.isFailure, isTrue);

      final gguf = File('${tempDir.path}/a_model.gguf')..writeAsBytesSync(const [1]);
      final litert = File('${tempDir.path}/b_model.litertlm')..writeAsBytesSync(const [2]);
      String? pickedKind;

      final engine = AutoSelectingLocalInferenceEngine(
        modelsDirectory: tempDir,
        llamaFactory: (path) => throw StateError('Should prefer litertlm over $path'),
        liteRtFactory: (path) {
          pickedKind = path;
          return _FakeLiteRtBridge();
        },
      );
      final okRes = await engine.generateConstrainedJson(
        systemInstruction: 's',
        promptPayload: 'p',
        jsonGrammarSchema: 'g',
        maxOutputTokens: 32,
      );
      expect(okRes.isSuccess, isTrue);
      expect(pickedKind, litert.path);
      expect(gguf.existsSync(), isTrue);
    } finally {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('OnDeviceBenchmarkRunner emits metrics compatible with evaluate_mobile_benchmark.py', () async {
    final runner = OnDeviceBenchmarkRunner(
      inferenceEngine: _MockInferenceEngine(),
      telemetryPort: const _MockTelemetryPort(),
      queryEmbedder: const HashedTrigramInt8Embedder(),
    );

    final report = await runner.runBenchmark(
      deviceName: 'Pixel-8-Test',
      modelName: 'qwen3.5-2b-q4_k_m',
      warmupRuns: 1,
      timedRuns: 3,
    );
    final jsonMap = report.toEvaluateMobileBenchmarkJson();
    expect(jsonMap['device_name'], 'Pixel-8-Test');
    expect(jsonMap['ram_gb'], 8);
    expect(jsonMap['model_name'], 'qwen3.5-2b-q4_k_m');
    expect(jsonMap['successful_runs'], 3);
    expect(jsonMap['total_runs'], 3);
    expect(jsonMap['transitions_tested'], 100);
    expect(jsonMap['oom_crash_count'], 0);
    expect((jsonMap['warm_p95_ttft_sec'] as num) >= 0.0, isTrue);
    expect((jsonMap['median_decode_tok_per_sec'] as num) > 0.0, isTrue);
  });
}

final class _FakeLiteRtBridge implements LiteRtPlatformBridgePort {
  @override
  Future<void> abortSession() async {}

  @override
  Future<String> generateStructuredResponse({
    required String taskBundlePath,
    required String systemInstruction,
    required String userPayload,
    required String jsonSchema,
    required int maxOutputTokens,
  }) async {
    return '{"abstain":true,"claims":[]}';
  }

  @override
  Future<bool> isPackageReady() async => true;
}
