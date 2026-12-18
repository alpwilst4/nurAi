import 'package:core_domain/core_domain.dart';

import 'local_inference_engine_port.dart';

/// Low-level FFI / background Isolate runner port for llama.cpp + GGUF (Qwen3.5-2B / 4B).
/// Keeps C/C++ bindings strictly decoupled from domain & application logic (DIP).
abstract interface class LlamaNativeRunnerPort {
  Future<bool> isModelLoaded();

  Future<String> runCompletionWithGbnf({
    required String modelPath,
    required String prompt,
    required String gbnfGrammar,
    required int maxTokens,
    required int contextTokens,
    required double temperature,
  });

  Future<void> cancelActiveRun();
}

/// OCP Adapter #1: llama.cpp + GBNF runtime bridge enforcing zero-temperature deterministic
/// sampling, strict GBNF grammar locking, and hard timeout cancellation.
final class LlamaCppGbnfEngineAdapter implements LocalInferenceEnginePort {
  const LlamaCppGbnfEngineAdapter({
    required LlamaNativeRunnerPort nativeRunner,
    required this.modelFilePath,
    this.contextTokens = 2048,
    this.timeout = const Duration(seconds: 12),
  }) : _nativeRunner = nativeRunner;

  final LlamaNativeRunnerPort _nativeRunner;
  final String modelFilePath;
  final int contextTokens;
  final Duration timeout;

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) async {
    try {
      final loaded = await _nativeRunner.isModelLoaded();
      if (!loaded) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('llama.cpp GGUF model is not loaded'),
        );
      }

      final fullPrompt =
          '<|im_start|>system\n$systemInstruction<|im_end|>\n'
          '<|im_start|>user\n$promptPayload<|im_end|>\n'
          '<|im_start|>assistant\n';

      final output = await _nativeRunner
          .runCompletionWithGbnf(
            modelPath: modelFilePath,
            prompt: fullPrompt,
            gbnfGrammar: jsonGrammarSchema,
            maxTokens: maxOutputTokens,
            contextTokens: contextTokens,
            temperature: 0.0,
          )
          .timeout(timeout);

      return Success<String, DomainFailure>(output);
    } catch (e) {
      await _nativeRunner.cancelActiveRun();
      return FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('llama.cpp execution aborted: $e'),
      );
    }
  }
}

/// Low-level Kotlin/Swift bridge port for Google LiteRT-LM (Gemma 4 E2B / E4B text-only mobile).
abstract interface class LiteRtPlatformBridgePort {
  Future<bool> isPackageReady();

  Future<String> generateStructuredResponse({
    required String taskBundlePath,
    required String systemInstruction,
    required String userPayload,
    required String jsonSchema,
    required int maxOutputTokens,
  });

  Future<void> abortSession();
}

/// OCP Adapter #2: LiteRT-LM runtime bridge for Gemma 4 E2B / E4B mobile text bundles.
final class LiteRtLmEngineAdapter implements LocalInferenceEnginePort {
  const LiteRtLmEngineAdapter({
    required LiteRtPlatformBridgePort platformBridge,
    required this.taskBundlePath,
    this.timeout = const Duration(seconds: 12),
  }) : _platformBridge = platformBridge;

  final LiteRtPlatformBridgePort _platformBridge;
  final String taskBundlePath;
  final Duration timeout;

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) async {
    try {
      final ready = await _platformBridge.isPackageReady();
      if (!ready) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('LiteRT-LM Gemma mobile package not ready'),
        );
      }

      final output = await _platformBridge
          .generateStructuredResponse(
            taskBundlePath: taskBundlePath,
            systemInstruction: systemInstruction,
            userPayload: promptPayload,
            jsonSchema: jsonGrammarSchema,
            maxOutputTokens: maxOutputTokens,
          )
          .timeout(timeout);

      return Success<String, DomainFailure>(output);
    } catch (e) {
      await _platformBridge.abortSession();
      return FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('LiteRT-LM execution aborted: $e'),
      );
    }
  }
}
