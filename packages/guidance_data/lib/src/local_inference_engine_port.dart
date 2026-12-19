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

/// Optional OCP extension for fluent conversational engines (local Metal Gemma 3 / Qwen,
/// official ChatGPT OAuth PKCE, or user-configured BYOK APIs) supporting natural warm
/// Turkish multi-paragraph JSON responses without rigid character-capped GBNF choking.
abstract interface class ConversationalInferenceEnginePort
    implements LocalInferenceEnginePort {
  Future<Result<String, DomainFailure>> generateConversationalJson({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
  });
}

/// Optional OCP extension for engines capable of streaming raw JSON tokens incrementally
/// (SSE from NurAI Cloud Run proxy, ChatGPT Responses API, local llama-server, or BYOK APIs).
/// Returns the complete accumulated raw JSON string upon completion so final closed-world
/// parsing and entailment verification run identically to non-streaming calls.
abstract interface class StreamingConversationalInferenceEnginePort
    implements ConversationalInferenceEnginePort {
  Future<Result<String, DomainFailure>> generateConversationalJsonStream({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
    required void Function(String rawDelta) onRawDelta,
  });
}
