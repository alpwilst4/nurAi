import 'package:core_domain/core_domain.dart';

/// DIP Driver Interface for on-device LLM runtimes (LiteRT-LM for Gemma 4 E2B,
/// llama.cpp + GBNF for Qwen3.5-2B/4B). Zero network, zero tools, zero file access.
abstract interface class LocalInferenceEnginePort {
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  });
}
