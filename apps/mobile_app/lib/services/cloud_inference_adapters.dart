import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:http/http.dart' as http;

import 'ai_provider_config.dart';

/// Official OpenAI Responses API adapter for "Sign in with ChatGPT" OAuth tokens
/// (`chatgpt.tokens.use.direct`). Per OpenAI's specification, sends `store: false`
/// and `stream: true` to `POST https://api.openai.com/v1/responses` and parses
/// Server-Sent Events (`response.output_text.delta` / `response.completed`).
final class OpenAiResponsesInferenceAdapter
    implements ConversationalInferenceEnginePort {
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

        Future<http.Response> sendPost({required bool includeReasoning}) {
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
          return _client
              .post(
                _endpoint,
                headers: <String, String>{
                  'authorization': 'Bearer $token',
                  'content-type': 'application/json',
                  'accept': 'text/event-stream, application/json',
                },
                body: jsonEncode(payload),
              )
              .timeout(timeout);
        }

        var resp = await sendPost(includeReasoning: true);
        if (resp.statusCode == 400 && effort != null && effort.isNotEmpty) {
          final detailLower = _extractApiErrorDetail(resp.bodyBytes).toLowerCase();
          if (detailLower.contains('reasoning') ||
              detailLower.contains('effort')) {
            resp = await sendPost(includeReasoning: false);
          }
        }

        if (resp.statusCode == 200) {
          final bodyText = utf8.decode(resp.bodyBytes, allowMalformed: true);
          return _parseResponsesPayload(bodyText);
        }

        final detail = _extractApiErrorDetail(resp.bodyBytes);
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

/// Thin managed NurAI Cloud Run proxy adapter (Vertex AI Gemini 2.5 Flash-Lite / Flash / Pro).
/// Gives zero-login mobile builds high-quality answers out of the box without shipping API keys.
final class NurAiCloudProxyInferenceAdapter
    implements ConversationalInferenceEnginePort {
  NurAiCloudProxyInferenceAdapter({
    required Uri baseUri,
    required String appToken,
    required ChatModelTier Function() tierProvider,
    required Future<String> Function() deviceIdProvider,
    this.timeout = const Duration(seconds: 60),
    http.Client? client,
  })  : _endpoint = baseUri.resolve('/v1/generate'),
        _appToken = appToken.trim(),
        _tierProvider = tierProvider,
        _deviceIdProvider = deviceIdProvider,
        _client = client ?? http.Client();

  final Uri _endpoint;
  final String _appToken;
  final ChatModelTier Function() _tierProvider;
  final Future<String> Function() _deviceIdProvider;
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
