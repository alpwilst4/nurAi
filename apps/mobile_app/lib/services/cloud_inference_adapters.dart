import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:http/http.dart' as http;

/// OpenAI Chat Completions adapter used for BOTH:
/// 1) Official "Sign in with ChatGPT" OAuth PKCE tokens (`chatgpt.tokens.use.direct`)
/// 2) User-provided OpenAI API keys (BYOK)
final class OpenAiCompatibleInferenceAdapter
    implements ConversationalInferenceEnginePort {
  OpenAiCompatibleInferenceAdapter({
    required Future<String?> Function() tokenProvider,
    this.model = 'gpt-4.1-mini',
    Uri? endpoint,
    this.timeout = const Duration(seconds: 35),
    http.Client? client,
  })  : _tokenProvider = tokenProvider,
        _endpoint = endpoint ??
            Uri.parse('https://api.openai.com/v1/chat/completions'),
        _client = client ?? http.Client();

  final Future<String?> Function() _tokenProvider;
  final String model;
  final Uri _endpoint;
  final Duration timeout;
  final http.Client _client;

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) {
    return generateConversationalJson(
      systemInstruction: systemInstruction,
      promptPayload: promptPayload,
      maxOutputTokens: maxOutputTokens,
      temperature: 0.0,
    );
  }

  @override
  Future<Result<String, DomainFailure>> generateConversationalJson({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
  }) async {
    final token = (await _tokenProvider())?.trim() ?? '';
    if (token.isEmpty) {
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('OpenAI / ChatGPT erişim belirteci eksik.'),
      );
    }

    try {
      final resp = await _client
          .post(
            _endpoint,
            headers: <String, String>{
              'authorization': 'Bearer $token',
              'content-type': 'application/json',
              'accept': 'application/json',
            },
            body: jsonEncode(<String, Object?>{
              'model': model,
              'temperature': temperature,
              'max_tokens': maxOutputTokens,
              'response_format': const <String, String>{'type': 'json_object'},
              'messages': <Map<String, String>>[
                <String, String>{'role': 'system', 'content': systemInstruction},
                <String, String>{'role': 'user', 'content': promptPayload},
              ],
            }),
          )
          .timeout(timeout);

      if (resp.statusCode != 200) {
        return FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure(
            'OpenAI API HTTP ${resp.statusCode} döndürdü.',
          ),
        );
      }

      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is! Map<String, Object?>) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('OpenAI yanıtı geçersiz JSON.'),
        );
      }
      final choices = decoded['choices'];
      if (choices is! List<Object?> || choices.isEmpty) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('OpenAI boş yanıt döndürdü.'),
        );
      }
      final msg = (choices.first as Map<String, Object?>?)?['message'];
      final content = msg is Map<String, Object?> ? msg['content'] : null;
      if (content is! String || content.trim().isEmpty) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('OpenAI metin içeriği boş.'),
        );
      }
      return Success<String, DomainFailure>(content.trim());
    } catch (e) {
      return FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('OpenAI bağlantı hatası: $e'),
      );
    }
  }
}

/// Google Gemini Developer API adapter (supports free tier Google AI Studio BYOK keys).
final class GeminiApiInferenceAdapter
    implements ConversationalInferenceEnginePort {
  GeminiApiInferenceAdapter({
    required this.apiKey,
    this.model = 'gemini-2.5-flash',
    this.timeout = const Duration(seconds: 35),
    http.Client? client,
  }) : _client = client ?? http.Client();

  final String apiKey;
  final String model;
  final Duration timeout;
  final http.Client _client;

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) {
    return generateConversationalJson(
      systemInstruction: systemInstruction,
      promptPayload: promptPayload,
      maxOutputTokens: maxOutputTokens,
      temperature: 0.0,
    );
  }

  @override
  Future<Result<String, DomainFailure>> generateConversationalJson({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
  }) async {
    final cleanKey = apiKey.trim();
    if (cleanKey.isEmpty) {
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('Gemini API anahtarı eksik.'),
      );
    }

    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/${Uri.encodeComponent(model)}:generateContent',
    );
    try {
      final resp = await _client
          .post(
            uri,
            headers: <String, String>{
              'x-goog-api-key': cleanKey,
              'content-type': 'application/json',
              'accept': 'application/json',
            },
            body: jsonEncode(<String, Object?>{
              'system_instruction': <String, Object?>{
                'parts': <Map<String, String>>[
                  <String, String>{'text': systemInstruction},
                ],
              },
              'contents': <Map<String, Object?>>[
                <String, Object?>{
                  'role': 'user',
                  'parts': <Map<String, String>>[
                    <String, String>{'text': promptPayload},
                  ],
                },
              ],
              'generationConfig': <String, Object?>{
                'temperature': temperature,
                'maxOutputTokens': maxOutputTokens,
                'responseMimeType': 'application/json',
              },
            }),
          )
          .timeout(timeout);

      if (resp.statusCode != 200) {
        return FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure(
            'Gemini API HTTP ${resp.statusCode} döndürdü.',
          ),
        );
      }

      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is! Map<String, Object?>) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('Gemini yanıtı geçersiz JSON.'),
        );
      }
      final candidates = decoded['candidates'];
      if (candidates is! List<Object?> || candidates.isEmpty) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('Gemini boş yanıt döndürdü.'),
        );
      }
      final content = (candidates.first as Map<String, Object?>?)?['content'];
      final parts =
          content is Map<String, Object?> ? content['parts'] : null;
      if (parts is! List<Object?> || parts.isEmpty) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('Gemini metin parçası boş.'),
        );
      }
      final text = (parts.first as Map<String, Object?>?)?['text'];
      if (text is! String || text.trim().isEmpty) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('Gemini metin içeriği boş.'),
        );
      }
      return Success<String, DomainFailure>(text.trim());
    } catch (e) {
      return FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('Gemini bağlantı hatası: $e'),
      );
    }
  }
}

/// Official Anthropic Messages API adapter (strictly `x-api-key` BYOK; never consumer OAuth).
final class ClaudeApiInferenceAdapter
    implements ConversationalInferenceEnginePort {
  ClaudeApiInferenceAdapter({
    required this.apiKey,
    this.model = 'claude-sonnet-4-20250514',
    this.timeout = const Duration(seconds: 35),
    http.Client? client,
  }) : _client = client ?? http.Client();

  final String apiKey;
  final String model;
  final Duration timeout;
  final http.Client _client;

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) {
    return generateConversationalJson(
      systemInstruction: systemInstruction,
      promptPayload: promptPayload,
      maxOutputTokens: maxOutputTokens,
      temperature: 0.0,
    );
  }

  @override
  Future<Result<String, DomainFailure>> generateConversationalJson({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
  }) async {
    final cleanKey = apiKey.trim();
    if (cleanKey.isEmpty) {
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('Claude API anahtarı eksik.'),
      );
    }

    try {
      final resp = await _client
          .post(
            Uri.parse('https://api.anthropic.com/v1/messages'),
            headers: <String, String>{
              'x-api-key': cleanKey,
              'anthropic-version': '2023-06-01',
              'content-type': 'application/json',
              'accept': 'application/json',
            },
            body: jsonEncode(<String, Object?>{
              'model': model,
              'max_tokens': maxOutputTokens,
              'temperature': temperature,
              'system': systemInstruction,
              'messages': <Map<String, String>>[
                <String, String>{'role': 'user', 'content': promptPayload},
              ],
            }),
          )
          .timeout(timeout);

      if (resp.statusCode != 200) {
        return FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure(
            'Claude API HTTP ${resp.statusCode} döndürdü.',
          ),
        );
      }

      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is! Map<String, Object?>) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('Claude yanıtı geçersiz JSON.'),
        );
      }
      final blocks = decoded['content'];
      if (blocks is! List<Object?> || blocks.isEmpty) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('Claude boş yanıt döndürdü.'),
        );
      }
      final buffer = StringBuffer();
      for (final b in blocks) {
        if (b is Map<String, Object?> && b['type'] == 'text') {
          final text = b['text'];
          if (text is String) buffer.write(text);
        }
      }
      final out = buffer.toString().trim();
      if (out.isEmpty) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('Claude metin içeriği boş.'),
        );
      }
      return Success<String, DomainFailure>(out);
    } catch (e) {
      return FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('Claude bağlantı hatası: $e'),
      );
    }
  }
}
