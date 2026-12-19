import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:guidance_domain/guidance_domain.dart';
import 'package:http/http.dart' as http;

/// Official OpenAI Responses API adapter for "Sign in with ChatGPT" OAuth tokens
/// (`chatgpt.tokens.use.direct`). Per OpenAI's specification, sends `store: false`
/// and `stream: true` to `POST https://api.openai.com/v1/responses` and parses
/// Server-Sent Events (`response.output_text.delta` / `response.completed`).
final class OpenAiResponsesInferenceAdapter
    implements ConversationalInferenceEnginePort {
  OpenAiResponsesInferenceAdapter({
    required Future<String?> Function() tokenProvider,
    required Future<String> Function(String accessToken) modelResolver,
    Uri? endpoint,
    this.timeout = const Duration(seconds: 45),
    http.Client? client,
  })  : _tokenProvider = tokenProvider,
        _modelResolver = modelResolver,
        _endpoint = endpoint ?? Uri.parse('https://api.openai.com/v1/responses'),
        _client = client ?? http.Client();

  final Future<String?> Function() _tokenProvider;
  final Future<String> Function(String accessToken) _modelResolver;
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
    double temperature = 0.5,
    ReasoningEffort reasoningEffort = ReasoningEffort.medium,
  }) async {
    final token = (await _tokenProvider())?.trim() ?? '';
    if (token.isEmpty) {
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('ChatGPT erişim belirteci eksik.'),
      );
    }

    try {
      final resolvedModel = (await _modelResolver(token)).trim();
      final modelSlug = resolvedModel.isNotEmpty ? resolvedModel : 'gpt-5-mini';
      final effectiveTimeout = _timeoutForEffort(reasoningEffort, timeout);
      final effortCandidates = _openAiEffortFallbackChain(reasoningEffort);

      http.Response? lastResp;
      for (final effortValue in effortCandidates) {
        final payload = <String, Object?>{
          'model': modelSlug,
          'instructions': systemInstruction,
          'input': <Map<String, Object?>>[
            <String, Object?>{
              'type': 'message',
              'role': 'user',
              'content': <Map<String, String>>[
                <String, String>{
                  'type': 'input_text',
                  'text': promptPayload,
                },
              ],
            },
          ],
          'store': false,
          'stream': true,
          if (effortValue != null)
            'reasoning': <String, String>{'effort': effortValue},
        };

        final resp = await _client
            .post(
              _endpoint,
              headers: <String, String>{
                'authorization': 'Bearer $token',
                'content-type': 'application/json',
                'accept': 'text/event-stream, application/json',
              },
              body: jsonEncode(payload),
            )
            .timeout(effectiveTimeout);
        lastResp = resp;

        if (resp.statusCode == 200) {
          final bodyText = utf8.decode(resp.bodyBytes, allowMalformed: true);
          return _parseResponsesPayload(bodyText);
        }

        // Only retry with a lower/omitted reasoning effort if HTTP 400 complains about reasoning/effort.
        final detail = _extractApiErrorDetail(resp.bodyBytes).toLowerCase();
        final isReasoningUnsupported = resp.statusCode == 400 &&
            (detail.contains('reasoning') ||
                detail.contains('effort') ||
                detail.contains('xhigh') ||
                detail.contains('none'));
        if (!isReasoningUnsupported) {
          break;
        }
      }

      final failedResp = lastResp!;
      final detail = _extractApiErrorDetail(failedResp.bodyBytes);
      return FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure(
          detail.isNotEmpty
              ? 'ChatGPT API HTTP ${failedResp.statusCode} döndürdü: $detail'
              : 'ChatGPT API HTTP ${failedResp.statusCode} döndürdü.',
        ),
      );
    } catch (e) {
      return FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('ChatGPT bağlantı hatası: $e'),
      );
    }
  }

  static Result<String, DomainFailure> _parseResponsesPayload(String bodyText) {
    final trimmed = bodyText.trim();
    if (trimmed.isEmpty) {
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('ChatGPT boş yanıt döndürdü.'),
      );
    }

    // Handle Server-Sent Events (SSE) stream from `stream: true`.
    if (trimmed.contains('data:')) {
      final deltaBuffer = StringBuffer();
      String? completedText;
      String? streamError;

      for (final rawLine in const LineSplitter().convert(trimmed)) {
        final line = rawLine.trim();
        if (!line.startsWith('data:')) continue;
        final payload = line.substring(5).trim();
        if (payload.isEmpty || payload == '[DONE]') continue;
        try {
          final event = jsonDecode(payload);
          if (event is! Map<String, Object?>) continue;
          final type = event['type'] as String?;
          if (type == 'response.output_text.delta') {
            final delta = event['delta'];
            if (delta is String) deltaBuffer.write(delta);
          } else if (type == 'response.output_text.done' &&
              deltaBuffer.isEmpty) {
            final text = event['text'];
            if (text is String && text.trim().isNotEmpty) {
              completedText = text.trim();
            }
          } else if (type == 'response.completed') {
            final responseObj = event['response'];
            if (responseObj is Map<String, Object?>) {
              final extracted = _extractTextFromResponseObject(responseObj);
              if (extracted.isNotEmpty) {
                completedText = extracted;
              }
            }
          } else if (type == 'response.failed' || type == 'error') {
            final errObj = event['error'] ??
                (event['response'] is Map<String, Object?>
                    ? (event['response'] as Map<String, Object?>)['error']
                    : null);
            if (errObj is Map<String, Object?>) {
              final msg = (errObj['message'] as String?)?.trim() ?? '';
              if (msg.isNotEmpty) streamError = msg;
            }
          }
        } catch (_) {
          // Ignore non-JSON keepalive lines inside SSE stream.
        }
      }

      final streamed = deltaBuffer.toString().trim();
      if (streamed.isNotEmpty) {
        return Success<String, DomainFailure>(streamed);
      }
      if (completedText != null && completedText.isNotEmpty) {
        return Success<String, DomainFailure>(completedText);
      }
      if (streamError != null) {
        return FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('ChatGPT yanıt hatası: $streamError'),
        );
      }
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('ChatGPT akışından metin alınamadı.'),
      );
    }

    // Fallback for non-streaming JSON response bodies.
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, Object?>) {
        final extracted = _extractTextFromResponseObject(decoded);
        if (extracted.isNotEmpty) {
          return Success<String, DomainFailure>(extracted);
        }
      }
    } catch (_) {}
    return const FailureResult<String, DomainFailure>(
      InferenceUnavailableFailure('ChatGPT yanıtı ayrıştırılamadı.'),
    );
  }

  static String _extractTextFromResponseObject(Map<String, Object?> obj) {
    final direct = obj['output_text'];
    if (direct is String && direct.trim().isNotEmpty) {
      return direct.trim();
    }
    final output = obj['output'];
    if (output is List<Object?>) {
      final buf = StringBuffer();
      for (final item in output) {
        if (item is! Map<String, Object?>) continue;
        final content = item['content'];
        if (content is! List<Object?>) continue;
        for (final part in content) {
          if (part is! Map<String, Object?>) continue;
          final text = part['text'];
          if (text is String) buf.write(text);
        }
      }
      if (buf.isNotEmpty) return buf.toString().trim();
    }
    return '';
  }
}

/// OpenAI Chat Completions adapter used for user-provided OpenAI API keys (BYOK).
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
    double temperature = 0.5,
    ReasoningEffort reasoningEffort = ReasoningEffort.medium,
  }) async {
    final token = (await _tokenProvider())?.trim() ?? '';
    if (token.isEmpty) {
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('OpenAI / ChatGPT erişim belirteci eksik.'),
      );
    }

    try {
      final supportsReasoning = _isOpenAiReasoningModel(model);
      final effortCandidates = supportsReasoning
          ? _openAiEffortFallbackChain(reasoningEffort)
          : const <String?>[null];
      final effectiveTimeout = _timeoutForEffort(reasoningEffort, timeout);

      http.Response? lastResp;
      for (final effortValue in effortCandidates) {
        final bodyMap = <String, Object?>{
          'model': model,
          if (!supportsReasoning) 'temperature': temperature,
          if (supportsReasoning)
            'max_completion_tokens': maxOutputTokens
          else
            'max_tokens': maxOutputTokens,
          'response_format': const <String, String>{'type': 'json_object'},
          if (effortValue != null) 'reasoning_effort': effortValue,
          'messages': <Map<String, String>>[
            <String, String>{'role': 'system', 'content': systemInstruction},
            <String, String>{'role': 'user', 'content': promptPayload},
          ],
        };

        final resp = await _client
            .post(
              _endpoint,
              headers: <String, String>{
                'authorization': 'Bearer $token',
                'content-type': 'application/json',
                'accept': 'application/json',
              },
              body: jsonEncode(bodyMap),
            )
            .timeout(effectiveTimeout);
        lastResp = resp;
        if (resp.statusCode == 200) break;
        final detail = _extractApiErrorDetail(resp.bodyBytes).toLowerCase();
        if (resp.statusCode != 400 ||
            (!detail.contains('reasoning') &&
                !detail.contains('effort') &&
                !detail.contains('xhigh') &&
                !detail.contains('none'))) {
          break;
        }
      }

      final resp = lastResp!;
      if (resp.statusCode != 200) {
        final detail = _extractApiErrorDetail(resp.bodyBytes);
        return FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure(
            detail.isNotEmpty
                ? 'OpenAI API HTTP ${resp.statusCode} döndürdü: $detail'
                : 'OpenAI API HTTP ${resp.statusCode} döndürdü.',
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
    double temperature = 0.5,
    ReasoningEffort reasoningEffort = ReasoningEffort.medium,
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
      final supportsThinking = _isGeminiThinkingModel(model);
      final thinkingBudget = _geminiThinkingBudget(reasoningEffort);
      final effectiveTimeout = _timeoutForEffort(reasoningEffort, timeout);

      Future<http.Response> sendRequest({required bool includeThinking}) {
        final genConfig = <String, Object?>{
          'temperature': temperature,
          'maxOutputTokens': includeThinking && thinkingBudget > 0
              ? maxOutputTokens + thinkingBudget
              : maxOutputTokens,
          'responseMimeType': 'application/json',
          if (includeThinking)
            'thinkingConfig': <String, int>{'thinkingBudget': thinkingBudget},
        };
        return _client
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
                'generationConfig': genConfig,
              }),
            )
            .timeout(effectiveTimeout);
      }

      var resp = await sendRequest(includeThinking: supportsThinking);
      if (resp.statusCode == 400 && supportsThinking) {
        final detail = _extractApiErrorDetail(resp.bodyBytes).toLowerCase();
        if (detail.contains('thinking')) {
          resp = await sendRequest(includeThinking: false);
        }
      }

      if (resp.statusCode != 200) {
        final detail = _extractApiErrorDetail(resp.bodyBytes);
        return FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure(
            detail.isNotEmpty
                ? 'Gemini API HTTP ${resp.statusCode} döndürdü: $detail'
                : 'Gemini API HTTP ${resp.statusCode} döndürdü.',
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
      final buf = StringBuffer();
      for (final part in parts) {
        if (part is! Map<String, Object?>) continue;
        if (part['thought'] == true) continue;
        final partText = part['text'];
        if (partText is String) buf.write(partText);
      }
      final text = buf.toString().trim();
      if (text.isEmpty) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('Gemini metin içeriği boş.'),
        );
      }
      return Success<String, DomainFailure>(text);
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
    double temperature = 0.5,
    ReasoningEffort reasoningEffort = ReasoningEffort.medium,
  }) async {
    final cleanKey = apiKey.trim();
    if (cleanKey.isEmpty) {
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('Claude API anahtarı eksik.'),
      );
    }

    try {
      final thinkingBudget = _claudeThinkingBudget(reasoningEffort);
      final effectiveTimeout = _timeoutForEffort(reasoningEffort, timeout);

      Future<http.Response> sendRequest({required bool includeThinking}) {
        final useThinking = includeThinking && thinkingBudget > 0;
        return _client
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
                'max_tokens': useThinking
                    ? maxOutputTokens + thinkingBudget
                    : maxOutputTokens,
                if (!useThinking) 'temperature': temperature,
                if (useThinking)
                  'thinking': <String, Object?>{
                    'type': 'enabled',
                    'budget_tokens': thinkingBudget,
                  },
                'system': systemInstruction,
                'messages': <Map<String, String>>[
                  <String, String>{'role': 'user', 'content': promptPayload},
                ],
              }),
            )
            .timeout(effectiveTimeout);
      }

      var resp = await sendRequest(includeThinking: thinkingBudget > 0);
      if (resp.statusCode == 400 && thinkingBudget > 0) {
        final detail = _extractApiErrorDetail(resp.bodyBytes).toLowerCase();
        if (detail.contains('thinking')) {
          resp = await sendRequest(includeThinking: false);
        }
      }

      if (resp.statusCode != 200) {
        final detail = _extractApiErrorDetail(resp.bodyBytes);
        return FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure(
            detail.isNotEmpty
                ? 'Claude API HTTP ${resp.statusCode} döndürdü: $detail'
                : 'Claude API HTTP ${resp.statusCode} döndürdü.',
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

String _extractApiErrorDetail(List<int> bodyBytes) {
  try {
    final raw = utf8.decode(bodyBytes, allowMalformed: true).trim();
    if (raw.isEmpty) return '';
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, Object?>) {
      final err = decoded['error'];
      if (err is Map<String, Object?>) {
        final code = (err['code'] as String?)?.trim() ?? '';
        final msg = (err['message'] as String?)?.trim() ?? '';
        return <String>[code, msg].where((s) => s.isNotEmpty).join(': ');
      }
      if (err is String && err.trim().isNotEmpty) {
        return err.trim();
      }
      final detail = decoded['detail'];
      if (detail is String && detail.trim().isNotEmpty) {
        return detail.trim();
      }
    }
  } catch (_) {}
  return '';
}

List<String?> _openAiEffortFallbackChain(ReasoningEffort effort) {
  return switch (effort) {
    ReasoningEffort.instant => const <String?>['none', 'low', null],
    ReasoningEffort.medium => const <String?>['medium', null],
    ReasoningEffort.high => const <String?>['high', null],
    ReasoningEffort.extraHigh => const <String?>['xhigh', 'high', null],
  };
}

bool _isOpenAiReasoningModel(String model) {
  final lower = model.trim().toLowerCase();
  return lower.startsWith('gpt-5') ||
      lower.startsWith('o1') ||
      lower.startsWith('o3') ||
      lower.startsWith('o4');
}

bool _isGeminiThinkingModel(String model) {
  final lower = model.trim().toLowerCase();
  return lower.startsWith('gemini-2.5') || lower.startsWith('gemini-3');
}

int _geminiThinkingBudget(ReasoningEffort effort) {
  return switch (effort) {
    ReasoningEffort.instant => 0,
    ReasoningEffort.medium => 2048,
    ReasoningEffort.high => 6144,
    ReasoningEffort.extraHigh => 12288,
  };
}

int _claudeThinkingBudget(ReasoningEffort effort) {
  return switch (effort) {
    ReasoningEffort.instant => 0,
    ReasoningEffort.medium => 0,
    ReasoningEffort.high => 4096,
    ReasoningEffort.extraHigh => 8192,
  };
}

Duration _timeoutForEffort(ReasoningEffort effort, Duration base) {
  final target = switch (effort) {
    ReasoningEffort.instant => const Duration(seconds: 35),
    ReasoningEffort.medium => const Duration(seconds: 60),
    ReasoningEffort.high => const Duration(seconds: 95),
    ReasoningEffort.extraHigh => const Duration(seconds: 140),
  };
  return target > base ? target : base;
}
