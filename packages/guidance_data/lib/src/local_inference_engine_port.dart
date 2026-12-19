import 'package:core_domain/core_domain.dart';
import 'package:guidance_domain/guidance_domain.dart';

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

/// Optional OCP extension for fluent conversational engines (local Metal Gemma 3 / Qwen,
/// official ChatGPT OAuth PKCE, or user-configured BYOK APIs) supporting natural warm
/// Turkish multi-paragraph JSON responses without rigid character-capped GBNF choking.
abstract interface class ConversationalInferenceEnginePort
    implements LocalInferenceEnginePort {
  Future<Result<String, DomainFailure>> generateConversationalJson({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.5,
    ReasoningEffort reasoningEffort = ReasoningEffort.medium,
  });
}
