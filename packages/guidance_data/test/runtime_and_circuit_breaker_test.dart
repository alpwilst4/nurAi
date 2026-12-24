import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:guidance_domain/guidance_domain.dart';
import 'package:test/test.dart';

final class _FakeLlamaRunner implements LlamaNativeRunnerPort {
  _FakeLlamaRunner({required this.loaded, this.response, this.delayMs = 0});

  final bool loaded;
  final String? response;
  final int delayMs;
  int cancelCalls = 0;
  String? capturedGrammar;

  @override
  Future<bool> isModelLoaded() async => loaded;

  @override
  Future<String> runCompletionWithGbnf({
    required String modelPath,
    required String prompt,
    required String gbnfGrammar,
    required int maxTokens,
    required int contextTokens,
    required double temperature,
  }) async {
    capturedGrammar = gbnfGrammar;
    if (delayMs > 0) {
      await Future<void>.delayed(Duration(milliseconds: delayMs));
    }
    return response ?? '{}';
  }

  @override
  Future<void> cancelActiveRun() async {
    cancelCalls++;
  }
}

final class _FakeLiteRtBridge implements LiteRtPlatformBridgePort {
  _FakeLiteRtBridge({required this.ready, this.response});

  final bool ready;
  final String? response;
  int abortCalls = 0;

  @override
  Future<bool> isPackageReady() async => ready;

  @override
  Future<String> generateStructuredResponse({
    required String taskBundlePath,
    required String systemInstruction,
    required String userPayload,
    required String jsonSchema,
    required int maxOutputTokens,
  }) async {
    return response ?? '{}';
  }

  @override
  Future<void> abortSession() async {
    abortCalls++;
  }
}

final class _AlwaysFailResponder implements GroundedResponderPort {
  int calls = 0;

  @override
  Future<Result<GroundedAnswer, DomainFailure>> composeAnswer(
    GroundedResponseRequest request,
  ) async {
    calls++;
    return const FailureResult<GroundedAnswer, DomainFailure>(
      InferenceUnavailableFailure('Simulated OOM/timeout'),
    );
  }
}

void main() {
  test('ClosedWorldGrammarSpec builds dynamic GBNF and strict JSON Schema enum whitelist', () {
    final allowed = <PassageId>[
      PassageId('SYN-TR-YEIS-001'),
      PassageId('SYN-TR-RIZK-003'),
    ];
    final gbnf = ClosedWorldGrammarSpec.buildDynamicGbnf(
      allowedPassageIds: allowed,
      allowedThemeCodes: const <String>['umutsuzluk_basarisizlik'],
    );
    expect(gbnf, contains('SYN-TR-YEIS-001'));
    expect(gbnf, contains('SYN-TR-RIZK-003'));
    expect(gbnf, contains('umutsuzluk_basarisizlik'));

    final schema = ClosedWorldGrammarSpec.buildStrictJsonSchema(
      allowedPassageIds: allowed,
      allowedThemeCodes: const <String>['umutsuzluk_basarisizlik'],
    );
    expect(schema['additionalProperties'], isFalse);
  });

  test('LlamaCppGbnfEngineAdapter enforces timeout cancellation, unloaded guard, and happy path', () async {
    final okRunner = _FakeLlamaRunner(
      loaded: true,
      response: '{"detected_theme_codes":[],"claims":[],"abstain":true}',
    );
    final okAdapter = LlamaCppGbnfEngineAdapter(
      nativeRunner: okRunner,
      modelFilePath: '/models/qwen3.5-2b-q4_k_m.gguf',
    );
    final res0 = await okAdapter.generateConstrainedJson(
      systemInstruction: 'sys',
      promptPayload: 'usr',
      jsonGrammarSchema: 'root ::= "{}"',
      maxOutputTokens: 128,
    );
    expect(res0.isSuccess, isTrue);
    expect(okRunner.capturedGrammar, 'root ::= "{}"');

    final unloaded = LlamaCppGbnfEngineAdapter(
      nativeRunner: _FakeLlamaRunner(loaded: false),
      modelFilePath: '/models/qwen3.5-2b-q4_k_m.gguf',
    );
    final res1 = await unloaded.generateConstrainedJson(
      systemInstruction: 'sys',
      promptPayload: 'usr',
      jsonGrammarSchema: 'root ::= "{}"',
      maxOutputTokens: 128,
    );
    expect(res1.isFailure, isTrue);

    final slowRunner = _FakeLlamaRunner(loaded: true, delayMs: 250);
    final slowAdapter = LlamaCppGbnfEngineAdapter(
      nativeRunner: slowRunner,
      modelFilePath: '/models/qwen3.5-2b-q4_k_m.gguf',
      timeout: const Duration(milliseconds: 30),
    );
    final res2 = await slowAdapter.generateConstrainedJson(
      systemInstruction: 'sys',
      promptPayload: 'usr',
      jsonGrammarSchema: 'root ::= "{}"',
      maxOutputTokens: 128,
    );
    expect(res2.isFailure, isTrue);
    expect(slowRunner.cancelCalls, 1);
  });

  test('LiteRtLmEngineAdapter returns structured output when Gemma mobile bundle is ready', () async {
    final adapter = LiteRtLmEngineAdapter(
      platformBridge: _FakeLiteRtBridge(
        ready: true,
        response: '{"detected_theme_codes":[],"claims":[],"abstain":true}',
      ),
      taskBundlePath: '/models/gemma4-e2b-text.litertlm',
    );
    final res = await adapter.generateConstrainedJson(
      systemInstruction: 'sys',
      promptPayload: 'usr',
      jsonGrammarSchema: '{}',
      maxOutputTokens: 128,
    );
    expect(res.isSuccess, isTrue);
  });

  test('CircuitBreakingGroundedResponder opens circuit after 2 failures and skips failing LLM', () async {
    final failing = _AlwaysFailResponder();
    final breaker = CircuitBreakingGroundedResponder(
      primaryLlmResponder: failing,
      safeFallbackResponder: const EditorCardOnlyResponder(
        defaultReason: 'circuit_breaker_safe_fallback',
      ),
      maxConsecutiveFailures: 2,
    );

    const request = GroundedResponseRequest(
      userText: 'Test narrative',
      detectedThemeCodes: <String>['umutsuzluk_basarisizlik'],
      verifiedCitations: <VerifiedCitation>[],
      approvedEditorCards: <VerifiedBridgeCard>[],
    );

    // Failures 1 & 2 trigger fallback and open circuit
    final r1 = await breaker.composeAnswer(request);
    final r2 = await breaker.composeAnswer(request);
    expect(r1.isSuccess, isTrue);
    expect(r2.isSuccess, isTrue);
    expect(breaker.healthSnapshot.isCircuitOpen, isTrue);
    expect(failing.calls, 2);

    // Call 3 must bypass failing primary completely
    final r3 = await breaker.composeAnswer(request);
    expect(r3.isSuccess, isTrue);
    expect(failing.calls, 2);
    expect(breaker.healthSnapshot.lastFailureMessage, 'Simulated OOM/timeout');

    // Explicit resetCircuit() clears tripped state immediately
    breaker.resetCircuit();
    expect(breaker.healthSnapshot.isCircuitOpen, isFalse);
    expect(breaker.healthSnapshot.lastFailureMessage, isNull);
    await breaker.composeAnswer(request);
    expect(failing.calls, 3);
  });

  test('CircuitBreakingGroundedResponder half-open cooldown probes primary and recovers on success', () async {
    var shouldFail = true;
    var calls = 0;
    var now = DateTime.utc(2026, 12, 24, 12, 0, 0);

    final responder = _ToggleResponder(
      onCall: () {
        calls++;
        if (shouldFail) {
          return const FailureResult<GroundedAnswer, DomainFailure>(
            InferenceUnavailableFailure('Gemini API HTTP 429'),
          );
        }
        return const Success<GroundedAnswer, DomainFailure>(
          VerifiedBridgeAnswer(
            detectedThemeCodes: <String>['umutsuzluk_basarisizlik'],
            verifiedCitations: <VerifiedCitation>[],
            verifiedClaims: <VerifiedClaim>[],
            editorCards: <VerifiedBridgeCard>[],
            companionReply: 'Recovered reply',
          ),
        );
      },
    );

    final breaker = CircuitBreakingGroundedResponder(
      primaryLlmResponder: responder,
      safeFallbackResponder: const EditorCardOnlyResponder(
        defaultReason: 'circuit_breaker_safe_source_mode',
      ),
      maxConsecutiveFailures: 2,
      cooldownDuration: const Duration(seconds: 45),
      nowProvider: () => now,
    );

    const request = GroundedResponseRequest(
      userText: 'Test narrative',
      detectedThemeCodes: <String>['umutsuzluk_basarisizlik'],
      verifiedCitations: <VerifiedCitation>[],
      approvedEditorCards: <VerifiedBridgeCard>[],
    );

    // 2 failures trip circuit
    await breaker.composeAnswer(request);
    await breaker.composeAnswer(request);
    expect(breaker.healthSnapshot.isCircuitOpen, isTrue);
    expect(calls, 2);

    // Before cooldown elapses: bypassed
    now = now.add(const Duration(seconds: 20));
    final bypassed = await breaker.composeAnswer(request);
    expect(
      (bypassed as Success<GroundedAnswer, DomainFailure>).value,
      isA<EditorCardOnlyAnswer>(),
    );
    expect(calls, 2);

    // After cooldown elapses with primary still failing: probes once and stays open
    now = now.add(const Duration(seconds: 30));
    final stillFailing = await breaker.composeAnswer(request);
    expect(
      (stillFailing as Success<GroundedAnswer, DomainFailure>).value,
      isA<EditorCardOnlyAnswer>(),
    );
    expect(calls, 3);
    expect(breaker.healthSnapshot.isCircuitOpen, isTrue);

    // After second cooldown with primary recovered: probes, succeeds, closes circuit
    shouldFail = false;
    now = now.add(const Duration(seconds: 46));
    final recovered = await breaker.composeAnswer(request);
    expect(
      (recovered as Success<GroundedAnswer, DomainFailure>).value,
      isA<VerifiedBridgeAnswer>(),
    );
    expect(calls, 4);
    expect(breaker.healthSnapshot.isCircuitOpen, isFalse);
    expect(breaker.healthSnapshot.lastFailureMessage, isNull);
  });
}

final class _ToggleResponder implements GroundedResponderPort {
  _ToggleResponder({required this.onCall});

  final Result<GroundedAnswer, DomainFailure> Function() onCall;

  @override
  Future<Result<GroundedAnswer, DomainFailure>> composeAnswer(
    GroundedResponseRequest request,
  ) async =>
      onCall();
}
