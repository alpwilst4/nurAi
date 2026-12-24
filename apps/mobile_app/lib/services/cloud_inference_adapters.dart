import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:http/http.dart' as http;

import 'ai_provider_config.dart';
import 'sse_stream_reader.dart';

/// Official OpenAI Responses API adapter for "Sign in with ChatGPT" OAuth tokens
/// (`chatgpt.tokens.use.direct`). Per OpenAI's specification, sends `store: false`
/// and `stream: true` to `POST https://api.openai.com/v1/responses` and parses
/// Server-Sent Events (`response.output_text.delta` / `response.completed`) live.
final class OpenAiResponsesInferenceAdapter
    implements StreamingConversationalInferenceEnginePort {
  OpenAiResponsesInferenceAdapter({
    required Future<String?> Function() tokenProvider,
    required Future<ChatGptModelTarget> Function(String accessToken)
        targetResolver,
    Future<ChatGptModelTarget?> Function(
      String accessToken,
      String failedModelSlug,
      int statusCode,
      String errorDetail,
    )? fallbackTargetResolver,
    Uri? endpoint,
    this.timeout = const Duration(seconds: 90),
    http.Client? client,
  })  : _tokenProvider = tokenProvider,
        _targetResolver = targetResolver,
        _fallbackTargetResolver = fallbackTargetResolver,
        _endpoint = endpoint ?? Uri.parse('https://api.openai.com/v1/responses'),
        _client = client ?? http.Client();

  final Future<String?> Function() _tokenProvider;
  final Future<ChatGptModelTarget> Function(String accessToken) _targetResolver;
  final Future<ChatGptModelTarget?> Function(
    String accessToken,
    String failedModelSlug,
    int statusCode,
    String errorDetail,
  )? _fallbackTargetResolver;
  final Uri _endpoint;
  final Duration timeout;
  final http.Client _client;

  static bool _shouldStepDownChatGptModel(int statusCode, String detail) {
    if (statusCode == 403 || statusCode == 404 || statusCode == 429) {
      return true;
    }
    if (statusCode == 400) {
      final l = detail.toLowerCase();
      return l.contains('model') ||
          l.contains('not_found') ||
          l.contains('unsupported') ||
          l.contains('quota') ||
          l.contains('plan') ||
          l.contains('tier') ||
          l.contains('limit') ||
          l.contains('eligible') ||
          l.contains('access') ||
          l.contains('permission');
    }
    return false;
  }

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
  }) {
    return _executeResponsesRequest(
      systemInstruction: systemInstruction,
      promptPayload: promptPayload,
      maxOutputTokens: maxOutputTokens,
      temperature: temperature,
      onRawDelta: null,
    );
  }

  @override
  Future<Result<String, DomainFailure>> generateConversationalJsonStream({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
    required void Function(String rawDelta) onRawDelta,
  }) {
    return _executeResponsesRequest(
      systemInstruction: systemInstruction,
      promptPayload: promptPayload,
      maxOutputTokens: maxOutputTokens,
      temperature: temperature,
      onRawDelta: onRawDelta,
    );
  }

  Future<Result<String, DomainFailure>> _executeResponsesRequest({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    required double temperature,
    required void Function(String rawDelta)? onRawDelta,
  }) async {
    final token = (await _tokenProvider())?.trim() ?? '';
    if (token.isEmpty) {
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('ChatGPT erişim belirteci eksik.'),
      );
    }

    try {
      const maxStepDownAttempts = 2;
      var activeTarget = await _targetResolver(token);
      var attempts = 0;

      while (true) {
        final resolvedModel = activeTarget.modelSlug.trim();
        final modelSlug =
            resolvedModel.isNotEmpty ? resolvedModel : 'gpt-6-luna';
        final effort = activeTarget.reasoningEffort?.trim();

        Future<http.StreamedResponse> sendStreamPost({
          required bool includeReasoning,
        }) {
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
            if (includeReasoning && effort != null && effort.isNotEmpty)
              'reasoning': <String, String>{'effort': effort},
            'store': false,
            'stream': true,
          };
          final req = http.Request('POST', _endpoint)
            ..headers.addAll(<String, String>{
              'authorization': 'Bearer $token',
              'content-type': 'application/json',
              'accept': 'text/event-stream, application/json',
            })
            ..body = jsonEncode(payload);
          return _client.send(req).timeout(timeout);
        }

        var resp = await sendStreamPost(includeReasoning: true);
        List<int>? errorBytes;
        if (resp.statusCode == 400 && effort != null && effort.isNotEmpty) {
          errorBytes = await collectStreamBytes(resp, timeout: timeout);
          final detailLower = _extractApiErrorDetail(errorBytes).toLowerCase();
          if (detailLower.contains('reasoning') ||
              detailLower.contains('effort')) {
            resp = await sendStreamPost(includeReasoning: false);
            errorBytes = null;
          }
        }

        if (resp.statusCode == 200) {
          return await _consumeResponsesStream(resp, onRawDelta: onRawDelta);
        }

        final bytes =
            errorBytes ?? await collectStreamBytes(resp, timeout: timeout);
        final detail = _extractApiErrorDetail(bytes);
        if (_shouldStepDownChatGptModel(resp.statusCode, detail) &&
            _fallbackTargetResolver != null &&
            attempts < maxStepDownAttempts) {
          final nextTarget = await _fallbackTargetResolver(
            token,
            modelSlug,
            resp.statusCode,
            detail,
          );
          if (nextTarget != null &&
              nextTarget.modelSlug.trim().isNotEmpty &&
              nextTarget.modelSlug.trim().toLowerCase() !=
                  modelSlug.toLowerCase()) {
            activeTarget = nextTarget;
            attempts++;
            continue;
          }
        }

        return FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure(
            detail.isNotEmpty
                ? 'ChatGPT API HTTP ${resp.statusCode} döndürdü: $detail'
                : 'ChatGPT API HTTP ${resp.statusCode} döndürdü.',
          ),
        );
      }
    } catch (e) {
      return FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('ChatGPT bağlantı hatası: $e'),
      );
    }
  }

  Future<Result<String, DomainFailure>> _consumeResponsesStream(
    http.StreamedResponse resp, {
    required void Function(String rawDelta)? onRawDelta,
  }) async {
    final deltaBuffer = StringBuffer();
    final rawFallbackBuffer = StringBuffer();
    var sawDataLine = false;
    String? completedText;
    String? streamError;

    await readStreamLines(
      byteStream: resp.stream,
      timeout: timeout,
      onLine: (rawLine) {
        final line = rawLine.trim();
        if (line.isEmpty) return;
        if (line.startsWith('data:')) {
          sawDataLine = true;
          final payload = line.substring(5).trim();
          if (payload.isEmpty || payload == '[DONE]') return;
          try {
            final event = jsonDecode(payload);
            if (event is! Map<String, Object?>) return;
            final type = event['type'] as String?;
            if (type == 'response.output_text.delta') {
              final delta = event['delta'];
              if (delta is String && delta.isNotEmpty) {
                deltaBuffer.write(delta);
                onRawDelta?.call(delta);
              }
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
          return;
        }
        if (!sawDataLine) {
          rawFallbackBuffer.writeln(rawLine);
        }
      },
    );

    if (sawDataLine) {
      if (streamError != null) {
        return FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('ChatGPT yanıt hatası: $streamError'),
        );
      }
      final streamed = deltaBuffer.toString().trim();
      if (streamed.isNotEmpty) {
        return Success<String, DomainFailure>(streamed);
      }
      if (completedText != null && completedText!.isNotEmpty) {
        onRawDelta?.call(completedText!);
        return Success<String, DomainFailure>(completedText!);
      }
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('ChatGPT akışından metin alınamadı.'),
      );
    }

    final fallbackBody = rawFallbackBuffer.toString().trim();
    if (fallbackBody.isEmpty) {
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('ChatGPT boş yanıt döndürdü.'),
      );
    }
    try {
      final decoded = jsonDecode(fallbackBody);
      if (decoded is Map<String, Object?>) {
        final extracted = _extractTextFromResponseObject(decoded);
        if (extracted.isNotEmpty) {
          onRawDelta?.call(extracted);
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
    implements StreamingConversationalInferenceEnginePort {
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

  @override
  Future<Result<String, DomainFailure>> generateConversationalJsonStream({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
    required void Function(String rawDelta) onRawDelta,
  }) async {
    final token = (await _tokenProvider())?.trim() ?? '';
    if (token.isEmpty) {
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('OpenAI / ChatGPT erişim belirteci eksik.'),
      );
    }

    try {
      final req = http.Request('POST', _endpoint)
        ..headers.addAll(<String, String>{
          'authorization': 'Bearer $token',
          'content-type': 'application/json',
          'accept': 'text/event-stream, application/json',
        })
        ..body = jsonEncode(<String, Object?>{
          'model': model,
          'temperature': temperature,
          'max_tokens': maxOutputTokens,
          'stream': true,
          'messages': <Map<String, String>>[
            <String, String>{'role': 'system', 'content': systemInstruction},
            <String, String>{'role': 'user', 'content': promptPayload},
          ],
        });
      final resp = await _client.send(req).timeout(timeout);
      if (resp.statusCode != 200) {
        final bytes = await collectStreamBytes(resp, timeout: timeout);
        final detail = _extractApiErrorDetail(bytes);
        return FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure(
            detail.isNotEmpty
                ? 'OpenAI API HTTP ${resp.statusCode} döndürdü: $detail'
                : 'OpenAI API HTTP ${resp.statusCode} döndürdü.',
          ),
        );
      }

      final deltaBuffer = StringBuffer();
      final rawFallback = StringBuffer();
      var sawDataLine = false;

      await readStreamLines(
        byteStream: resp.stream,
        timeout: timeout,
        onLine: (rawLine) {
          final line = rawLine.trim();
          if (line.isEmpty) return;
          if (line.startsWith('data:')) {
            sawDataLine = true;
            final payload = line.substring(5).trim();
            if (payload.isEmpty || payload == '[DONE]') return;
            try {
              final event = jsonDecode(payload);
              if (event is! Map<String, Object?>) return;
              final choices = event['choices'];
              if (choices is! List<Object?> || choices.isEmpty) return;
              final first = choices.first;
              if (first is! Map<String, Object?>) return;
              final deltaObj = first['delta'];
              final content =
                  deltaObj is Map<String, Object?> ? deltaObj['content'] : null;
              if (content is String && content.isNotEmpty) {
                deltaBuffer.write(content);
                onRawDelta(content);
              }
            } catch (_) {}
            return;
          }
          if (!sawDataLine) {
            rawFallback.writeln(rawLine);
          }
        },
      );

      if (sawDataLine) {
        final out = deltaBuffer.toString().trim();
        if (out.isEmpty) {
          return const FailureResult<String, DomainFailure>(
            InferenceUnavailableFailure('OpenAI akışından metin alınamadı.'),
          );
        }
        return Success<String, DomainFailure>(out);
      }

      final fallback = rawFallback.toString().trim();
      final decoded = jsonDecode(fallback);
      if (decoded is Map<String, Object?>) {
        final choices = decoded['choices'];
        if (choices is List<Object?> && choices.isNotEmpty) {
          final msg = (choices.first as Map<String, Object?>?)?['message'];
          final content = msg is Map<String, Object?> ? msg['content'] : null;
          if (content is String && content.trim().isNotEmpty) {
            final clean = content.trim();
            onRawDelta(clean);
            return Success<String, DomainFailure>(clean);
          }
        }
      }
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('OpenAI metin içeriği boş.'),
      );
    } catch (e) {
      return FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('OpenAI bağlantı hatası: $e'),
      );
    }
  }
}

/// Google Gemini Developer API adapter (supports free tier Google AI Studio BYOK keys).
final class GeminiApiInferenceAdapter
    implements StreamingConversationalInferenceEnginePort {
  GeminiApiInferenceAdapter({
    required this.apiKey,
    this.model = 'gemini-3.5-flash-lite',
    List<GeminiModelTarget>? targets,
    this.thinkingLevel,
    this.thinkingBudget,
    this.thinkingHeadroom = 0,
    this.timeout = const Duration(seconds: 45),
    http.Client? client,
  })  : _targets = (targets != null && targets.isNotEmpty)
            ? List<GeminiModelTarget>.unmodifiable(targets)
            : <GeminiModelTarget>[
                _inferTarget(
                  model: model,
                  thinkingLevel: thinkingLevel,
                  thinkingBudget: thinkingBudget,
                  thinkingHeadroom: thinkingHeadroom,
                ),
              ],
        _client = client ?? http.Client();

  final String apiKey;
  final String model;
  final String? thinkingLevel;
  final int? thinkingBudget;
  final int thinkingHeadroom;
  final Duration timeout;
  final List<GeminiModelTarget> _targets;
  final http.Client _client;

  static const Set<int> _retryableFallbackStatuses = <int>{
    403,
    404,
    429,
    500,
    502,
    503,
    504,
  };

  static GeminiModelTarget _inferTarget({
    required String model,
    String? thinkingLevel,
    int? thinkingBudget,
    int thinkingHeadroom = 0,
  }) {
    final cleanModel = model.trim().isEmpty ? 'gemini-3.5-flash-lite' : model.trim();
    if (thinkingLevel != null || thinkingBudget != null) {
      return GeminiModelTarget(
        model: cleanModel,
        thinkingLevel: thinkingLevel,
        thinkingBudget: thinkingBudget,
        thinkingHeadroom: thinkingHeadroom,
      );
    }
    final lower = cleanModel.toLowerCase();
    // Gemini 3 Flash / Gemini 4 Helium default to deep thinking unless bounded,
    // which can consume short maxOutputTokens budgets with hidden thought tokens.
    if (lower.startsWith('gemini-3-flash') ||
        lower.startsWith('gemini-4-helium') ||
        lower.startsWith('gemini-helium')) {
      return GeminiModelTarget(
        model: cleanModel,
        thinkingLevel: 'minimal',
        thinkingHeadroom: thinkingHeadroom,
      );
    }
    return GeminiModelTarget(
      model: cleanModel,
      thinkingHeadroom: thinkingHeadroom,
    );
  }

  static bool _isInvalidApiKeyError(int statusCode, String detail) {
    if (statusCode == 401) return true;
    final lower = detail.toLowerCase();
    return lower.contains('api_key_invalid') ||
        lower.contains('api key not valid') ||
        lower.contains('invalid api key') ||
        lower.contains('api key expired');
  }

  static bool _isThinkingConfigError(int statusCode, String detail) {
    if (statusCode != 400) return false;
    final lower = detail.toLowerCase();
    return lower.contains('thinking') ||
        lower.contains('thinkinglevel') ||
        lower.contains('thinkingbudget') ||
        lower.contains('thinkingconfig');
  }

  static bool _canFallbackToNextTarget(int statusCode, String detail) {
    if (_isInvalidApiKeyError(statusCode, detail)) return false;
    return _retryableFallbackStatuses.contains(statusCode);
  }

  static Map<String, Object?> _buildRequestBody({
    required GeminiModelTarget target,
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    required double temperature,
    required bool includeJsonMimeType,
    required bool includeThinkingConfig,
  }) {
    final baseTokens = maxOutputTokens < 1
        ? 64
        : (maxOutputTokens > 4096 ? 4096 : maxOutputTokens);
    final headroom = includeThinkingConfig ? target.thinkingHeadroom : 0;
    final effectiveMaxTokens = (baseTokens + headroom).clamp(baseTokens, 4096);
    final generationConfig = <String, Object?>{
      'temperature': temperature,
      'maxOutputTokens': effectiveMaxTokens,
      if (includeJsonMimeType) 'responseMimeType': 'application/json',
    };
    if (includeThinkingConfig) {
      if (target.thinkingLevel != null && target.thinkingLevel!.isNotEmpty) {
        generationConfig['thinkingConfig'] = <String, Object?>{
          'thinkingLevel': target.thinkingLevel,
        };
      } else if (target.thinkingBudget != null) {
        generationConfig['thinkingConfig'] = <String, Object?>{
          'thinkingBudget': target.thinkingBudget,
        };
      }
    }

    return <String, Object?>{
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
      'generationConfig': generationConfig,
    };
  }

  static String _extractVisibleText(Object? decoded) {
    if (decoded is! Map<String, Object?>) return '';
    final candidates = decoded['candidates'];
    if (candidates is! List<Object?> || candidates.isEmpty) return '';
    final content = (candidates.first as Map<String, Object?>?)?['content'];
    final parts = content is Map<String, Object?> ? content['parts'] : null;
    if (parts is! List<Object?> || parts.isEmpty) return '';
    final buffer = StringBuffer();
    for (final part in parts) {
      if (part is! Map<String, Object?>) continue;
      if (part['thought'] == true) continue;
      final text = part['text'];
      if (text is String && text.isNotEmpty) {
        buffer.write(text);
      }
    }
    return buffer.toString();
  }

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

    DomainFailure? lastFailure;
    for (var i = 0; i < _targets.length; i++) {
      final target = _targets[i];
      final hasMore = i < _targets.length - 1;
      final uri = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/${Uri.encodeComponent(target.model)}:generateContent',
      );
      final hasThinking = (target.thinkingLevel != null &&
              target.thinkingLevel!.isNotEmpty) ||
          target.thinkingBudget != null;

      Future<http.Response> sendPost({required bool includeThinking}) {
        return _client
            .post(
              uri,
              headers: <String, String>{
                'x-goog-api-key': cleanKey,
                'content-type': 'application/json',
                'accept': 'application/json',
              },
              body: jsonEncode(
                _buildRequestBody(
                  target: target,
                  systemInstruction: systemInstruction,
                  promptPayload: promptPayload,
                  maxOutputTokens: maxOutputTokens,
                  temperature: temperature,
                  includeJsonMimeType: true,
                  includeThinkingConfig: includeThinking,
                ),
              ),
            )
            .timeout(timeout);
      }

      try {
        var resp = await sendPost(includeThinking: hasThinking);
        if (resp.statusCode == 400 && hasThinking) {
          final detail = _extractApiErrorDetail(resp.bodyBytes);
          if (_isThinkingConfigError(resp.statusCode, detail)) {
            resp = await sendPost(includeThinking: false);
          }
        }

        if (resp.statusCode != 200) {
          final detail = _extractApiErrorDetail(resp.bodyBytes);
          lastFailure = InferenceUnavailableFailure(
            detail.isNotEmpty
                ? 'Gemini API HTTP ${resp.statusCode} döndürdü: $detail'
                : 'Gemini API HTTP ${resp.statusCode} döndürdü.',
          );
          if (hasMore && _canFallbackToNextTarget(resp.statusCode, detail)) {
            continue;
          }
          return FailureResult<String, DomainFailure>(lastFailure);
        }

        final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
        if (decoded is! Map<String, Object?>) {
          lastFailure = const InferenceUnavailableFailure(
            'Gemini yanıtı geçersiz JSON.',
          );
          if (hasMore) continue;
          return FailureResult<String, DomainFailure>(lastFailure);
        }

        final visible = _extractVisibleText(decoded).trim();
        if (visible.isNotEmpty) {
          return Success<String, DomainFailure>(visible);
        }

        lastFailure = const InferenceUnavailableFailure(
          'Gemini metin içeriği boş.',
        );
        if (hasMore) continue;
        return FailureResult<String, DomainFailure>(lastFailure);
      } catch (e) {
        lastFailure = InferenceUnavailableFailure('Gemini bağlantı hatası: $e');
        if (hasMore) continue;
        return FailureResult<String, DomainFailure>(lastFailure);
      }
    }

    return FailureResult<String, DomainFailure>(
      lastFailure ??
          const InferenceUnavailableFailure('Gemini yanıt üretemedi.'),
    );
  }

  @override
  Future<Result<String, DomainFailure>> generateConversationalJsonStream({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
    required void Function(String rawDelta) onRawDelta,
  }) async {
    final cleanKey = apiKey.trim();
    if (cleanKey.isEmpty) {
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('Gemini API anahtarı eksik.'),
      );
    }

    DomainFailure? lastFailure;
    for (var i = 0; i < _targets.length; i++) {
      final target = _targets[i];
      final hasMore = i < _targets.length - 1;
      final uri = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/${Uri.encodeComponent(target.model)}:streamGenerateContent?alt=sse',
      );
      final hasThinking = (target.thinkingLevel != null &&
              target.thinkingLevel!.isNotEmpty) ||
          target.thinkingBudget != null;
      var emittedAnyDelta = false;

      Future<http.StreamedResponse> sendStreamPost({
        required bool includeThinking,
      }) {
        final req = http.Request('POST', uri)
          ..headers.addAll(<String, String>{
            'x-goog-api-key': cleanKey,
            'content-type': 'application/json',
            'accept': 'text/event-stream, application/json',
          })
          ..body = jsonEncode(
            _buildRequestBody(
              target: target,
              systemInstruction: systemInstruction,
              promptPayload: promptPayload,
              maxOutputTokens: maxOutputTokens,
              temperature: temperature,
              includeJsonMimeType: false,
              includeThinkingConfig: includeThinking,
            ),
          );
        return _client.send(req).timeout(timeout);
      }

      try {
        var resp = await sendStreamPost(includeThinking: hasThinking);
        List<int>? errorBytes;
        if (resp.statusCode == 400 && hasThinking) {
          errorBytes = await collectStreamBytes(resp, timeout: timeout);
          final detail = _extractApiErrorDetail(errorBytes);
          if (_isThinkingConfigError(resp.statusCode, detail)) {
            resp = await sendStreamPost(includeThinking: false);
            errorBytes = null;
          }
        }

        if (resp.statusCode != 200) {
          final bytes =
              errorBytes ?? await collectStreamBytes(resp, timeout: timeout);
          final detail = _extractApiErrorDetail(bytes);
          lastFailure = InferenceUnavailableFailure(
            detail.isNotEmpty
                ? 'Gemini API HTTP ${resp.statusCode} döndürdü: $detail'
                : 'Gemini API HTTP ${resp.statusCode} döndürdü.',
          );
          if (hasMore && _canFallbackToNextTarget(resp.statusCode, detail)) {
            continue;
          }
          return FailureResult<String, DomainFailure>(lastFailure);
        }

        final deltaBuffer = StringBuffer();
        final rawFallback = StringBuffer();
        var sawDataLine = false;

        void consumeGeminiEvent(Object? decoded) {
          final visible = _extractVisibleText(decoded);
          if (visible.isNotEmpty) {
            emittedAnyDelta = true;
            deltaBuffer.write(visible);
            onRawDelta(visible);
          }
        }

        await readStreamLines(
          byteStream: resp.stream,
          timeout: timeout,
          onLine: (rawLine) {
            final line = rawLine.trim();
            if (line.isEmpty) return;
            if (line.startsWith('data:')) {
              sawDataLine = true;
              final payload = line.substring(5).trim();
              if (payload.isEmpty || payload == '[DONE]') return;
              try {
                consumeGeminiEvent(jsonDecode(payload));
              } catch (_) {}
              return;
            }
            if (!sawDataLine) {
              rawFallback.writeln(rawLine);
            }
          },
        );

        if (!sawDataLine && rawFallback.isNotEmpty) {
          try {
            final parsedFallback = jsonDecode(rawFallback.toString().trim());
            if (parsedFallback is List<Object?>) {
              for (final item in parsedFallback) {
                consumeGeminiEvent(item);
              }
            } else {
              consumeGeminiEvent(parsedFallback);
            }
          } catch (_) {}
        }

        final out = deltaBuffer.toString().trim();
        if (out.isNotEmpty) {
          return Success<String, DomainFailure>(out);
        }

        lastFailure = const InferenceUnavailableFailure(
          'Gemini akışından metin alınamadı.',
        );
        if (hasMore && !emittedAnyDelta) {
          continue;
        }
        return FailureResult<String, DomainFailure>(lastFailure);
      } catch (e) {
        lastFailure = InferenceUnavailableFailure('Gemini bağlantı hatası: $e');
        if (hasMore && !emittedAnyDelta) {
          continue;
        }
        return FailureResult<String, DomainFailure>(lastFailure);
      }
    }

    return FailureResult<String, DomainFailure>(
      lastFailure ??
          const InferenceUnavailableFailure('Gemini akışından metin alınamadı.'),
    );
  }
}

/// Official Anthropic Messages API adapter (strictly `x-api-key` BYOK; never consumer OAuth).
final class ClaudeApiInferenceAdapter
    implements StreamingConversationalInferenceEnginePort {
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

  @override
  Future<Result<String, DomainFailure>> generateConversationalJsonStream({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
    required void Function(String rawDelta) onRawDelta,
  }) async {
    final cleanKey = apiKey.trim();
    if (cleanKey.isEmpty) {
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('Claude API anahtarı eksik.'),
      );
    }

    try {
      final req = http.Request(
        'POST',
        Uri.parse('https://api.anthropic.com/v1/messages'),
      )
        ..headers.addAll(<String, String>{
          'x-api-key': cleanKey,
          'anthropic-version': '2023-06-01',
          'content-type': 'application/json',
          'accept': 'text/event-stream, application/json',
        })
        ..body = jsonEncode(<String, Object?>{
          'model': model,
          'max_tokens': maxOutputTokens,
          'temperature': temperature,
          'stream': true,
          'system': systemInstruction,
          'messages': <Map<String, String>>[
            <String, String>{'role': 'user', 'content': promptPayload},
          ],
        });
      final resp = await _client.send(req).timeout(timeout);
      if (resp.statusCode != 200) {
        final bytes = await collectStreamBytes(resp, timeout: timeout);
        final detail = _extractApiErrorDetail(bytes);
        return FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure(
            detail.isNotEmpty
                ? 'Claude API HTTP ${resp.statusCode} döndürdü: $detail'
                : 'Claude API HTTP ${resp.statusCode} döndürdü.',
          ),
        );
      }

      final deltaBuffer = StringBuffer();
      final rawFallback = StringBuffer();
      var sawDataLine = false;

      await readStreamLines(
        byteStream: resp.stream,
        timeout: timeout,
        onLine: (rawLine) {
          final line = rawLine.trim();
          if (line.isEmpty) return;
          if (line.startsWith('data:')) {
            sawDataLine = true;
            final payload = line.substring(5).trim();
            if (payload.isEmpty || payload == '[DONE]') return;
            try {
              final event = jsonDecode(payload);
              if (event is! Map<String, Object?>) return;
              if (event['type'] == 'content_block_delta') {
                final deltaObj = event['delta'];
                if (deltaObj is Map<String, Object?> &&
                    deltaObj['type'] == 'text_delta') {
                  final text = deltaObj['text'];
                  if (text is String && text.isNotEmpty) {
                    deltaBuffer.write(text);
                    onRawDelta(text);
                  }
                }
              }
            } catch (_) {}
            return;
          }
          if (!sawDataLine) {
            rawFallback.writeln(rawLine);
          }
        },
      );

      if (!sawDataLine && rawFallback.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawFallback.toString().trim());
          if (decoded is Map<String, Object?>) {
            final blocks = decoded['content'];
            if (blocks is List<Object?>) {
              for (final b in blocks) {
                if (b is Map<String, Object?> && b['type'] == 'text') {
                  final text = b['text'];
                  if (text is String && text.isNotEmpty) {
                    deltaBuffer.write(text);
                    onRawDelta(text);
                  }
                }
              }
            }
          }
        } catch (_) {}
      }

      final out = deltaBuffer.toString().trim();
      if (out.isEmpty) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('Claude akışından metin alınamadı.'),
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

/// Thin managed NurAI Cloud Run proxy adapter supporting both `/v1/stream` (SSE)
/// and `/v1/generate` fallback. Gives zero-login mobile builds high-quality live
/// answers out of the box without shipping API keys.
final class NurAiCloudProxyInferenceAdapter
    implements StreamingConversationalInferenceEnginePort {
  NurAiCloudProxyInferenceAdapter({
    required Uri baseUri,
    required String appToken,
    required ChatModelTier Function() tierProvider,
    required Future<String> Function() deviceIdProvider,
    this.timeout = const Duration(seconds: 60),
    http.Client? client,
  })  : _endpoint = baseUri.resolve('/v1/generate'),
        _streamEndpoint = baseUri.resolve('/v1/stream'),
        _healthEndpoint = baseUri.resolve('/health'),
        _appToken = appToken.trim(),
        _tierProvider = tierProvider,
        _deviceIdProvider = deviceIdProvider,
        _client = client ?? http.Client();

  final Uri _endpoint;
  final Uri _streamEndpoint;
  final Uri _healthEndpoint;
  final String _appToken;
  final ChatModelTier Function() _tierProvider;
  final Future<String> Function() _deviceIdProvider;
  final Duration timeout;
  final http.Client _client;
  Future<void>? _warmUpInFlight;

  /// Sends a lightweight best-effort `GET /health` ping to wake up Cloud Run
  /// before the user submits their first message. Never throws.
  Future<void> warmUp() {
    return _warmUpInFlight ??= _doWarmUp().whenComplete(() {
      _warmUpInFlight = null;
    });
  }

  Future<void> _doWarmUp() async {
    try {
      await _client
          .get(
            _healthEndpoint,
            headers: const <String, String>{'accept': 'application/json'},
          )
          .timeout(const Duration(seconds: 4));
    } catch (_) {
      // Best-effort warmup only.
    }
  }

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
    try {
      final deviceId = (await _deviceIdProvider()).trim();
      final tier = _tierProvider();
      final resp = await _client
          .post(
            _endpoint,
            headers: <String, String>{
              'content-type': 'application/json',
              'accept': 'application/json',
              if (_appToken.isNotEmpty) 'x-nurai-app-token': _appToken,
              if (deviceId.isNotEmpty) 'x-nurai-device-id': deviceId,
            },
            body: jsonEncode(<String, Object?>{
              'tier': tier.name,
              'systemInstruction': systemInstruction,
              'promptPayload': promptPayload,
              'maxOutputTokens': maxOutputTokens,
              'temperature': temperature,
            }),
          )
          .timeout(timeout);

      if (resp.statusCode != 200) {
        final detail = _extractApiErrorDetail(resp.bodyBytes);
        return FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure(
            detail.isNotEmpty
                ? detail
                : 'NurAI Bulut HTTP ${resp.statusCode} döndürdü.',
          ),
        );
      }

      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is! Map<String, Object?>) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('NurAI Bulut yanıtı geçersiz JSON.'),
        );
      }
      final text = decoded['text'];
      if (text is! String || text.trim().isEmpty) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('NurAI Bulut boş yanıt döndürdü.'),
        );
      }
      return Success<String, DomainFailure>(text.trim());
    } catch (e) {
      return FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('NurAI Bulut bağlantı hatası: $e'),
      );
    }
  }

  @override
  Future<Result<String, DomainFailure>> generateConversationalJsonStream({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
    required void Function(String rawDelta) onRawDelta,
  }) async {
    try {
      final deviceId = (await _deviceIdProvider()).trim();
      final tier = _tierProvider();
      final req = http.Request('POST', _streamEndpoint)
        ..headers.addAll(<String, String>{
          'content-type': 'application/json',
          'accept': 'text/event-stream, application/json',
          if (_appToken.isNotEmpty) 'x-nurai-app-token': _appToken,
          if (deviceId.isNotEmpty) 'x-nurai-device-id': deviceId,
        })
        ..body = jsonEncode(<String, Object?>{
          'tier': tier.name,
          'responseFormat': 'text',
          'systemInstruction': systemInstruction,
          'promptPayload': promptPayload,
          'maxOutputTokens': maxOutputTokens,
          'temperature': temperature,
        });

      final resp = await _client.send(req).timeout(timeout);

      // Graceful downgrade when talking to an older proxy deployment without /v1/stream.
      if (resp.statusCode == 404) {
        await resp.stream.drain<void>().catchError((_) {});
        return await generateConversationalJson(
          systemInstruction: systemInstruction,
          promptPayload: promptPayload,
          maxOutputTokens: maxOutputTokens,
          temperature: temperature,
        );
      }

      if (resp.statusCode != 200) {
        final bytes = await collectStreamBytes(resp, timeout: timeout);
        final detail = _extractApiErrorDetail(bytes);
        return FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure(
            detail.isNotEmpty
                ? detail
                : 'NurAI Bulut HTTP ${resp.statusCode} döndürdü.',
          ),
        );
      }

      final deltaBuffer = StringBuffer();
      final rawFallback = StringBuffer();
      var sawDataLine = false;
      String? streamError;

      await readStreamLines(
        byteStream: resp.stream,
        timeout: timeout,
        onLine: (rawLine) {
          final line = rawLine.trim();
          if (line.isEmpty) return;
          if (line.startsWith('data:')) {
            sawDataLine = true;
            final payload = line.substring(5).trim();
            if (payload.isEmpty || payload == '[DONE]') return;
            try {
              final event = jsonDecode(payload);
              if (event is! Map<String, Object?>) return;
              final delta = event['delta'];
              if (delta is String && delta.isNotEmpty) {
                deltaBuffer.write(delta);
                onRawDelta(delta);
                return;
              }
              final err = event['error'];
              if (err is String && err.trim().isNotEmpty) {
                final msg = (event['message'] as String?)?.trim() ?? '';
                streamError = msg.isNotEmpty ? msg : err.trim();
              }
            } catch (_) {}
            return;
          }
          if (!sawDataLine) {
            rawFallback.writeln(rawLine);
          }
        },
      );

      if (sawDataLine) {
        if (streamError != null) {
          return FailureResult<String, DomainFailure>(
            InferenceUnavailableFailure(streamError!),
          );
        }
        final out = deltaBuffer.toString().trim();
        if (out.isNotEmpty) {
          return Success<String, DomainFailure>(out);
        }
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('NurAI Bulut boş yanıt döndürdü.'),
        );
      }

      final fallback = rawFallback.toString().trim();
      final decoded = jsonDecode(fallback);
      if (decoded is Map<String, Object?>) {
        final text = decoded['text'];
        if (text is String && text.trim().isNotEmpty) {
          final clean = text.trim();
          onRawDelta(clean);
          return Success<String, DomainFailure>(clean);
        }
      }
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('NurAI Bulut boş yanıt döndürdü.'),
      );
    } catch (e) {
      return FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('NurAI Bulut bağlantı hatası: $e'),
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
      final topMessage = decoded['message'];
      if (topMessage is String && topMessage.trim().isNotEmpty) {
        return topMessage.trim();
      }
      final err = decoded['error'];
      if (err is Map<String, Object?>) {
        final rawCode = err['code'];
        final code = rawCode == null ? '' : rawCode.toString().trim();
        final status = (err['status'] as String?)?.trim() ?? '';
        final msg = (err['message'] as String?)?.trim() ?? '';
        final prefix = status.isNotEmpty ? status : code;
        return <String>[prefix, msg].where((s) => s.isNotEmpty).join(': ');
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
