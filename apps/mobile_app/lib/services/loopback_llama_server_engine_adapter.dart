import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:http/http.dart' as http;

import 'sse_stream_reader.dart';

/// Strictly loopback-only (`127.0.0.1` / `localhost` / `::1`) adapter for a local
/// `llama-server` process (e.g. Apple Metal desktop/simulator runs).
/// Refuses any remote host at construction time so user narratives never leave the device.
final class LoopbackLlamaServerEngineAdapter
    implements StreamingConversationalInferenceEnginePort {
  LoopbackLlamaServerEngineAdapter({
    required this.baseUri,
    this.modelName = 'nurai-local',
    this.modelNameProvider,
    this.timeout = const Duration(seconds: 120),
    http.Client? client,
  }) : _client = client ?? http.Client() {
    if (!isLoopbackUri(baseUri)) {
      throw ArgumentError.value(
        baseUri.toString(),
        'baseUri',
        'LoopbackLlamaServerEngineAdapter only permits localhost/127.0.0.1/::1.',
      );
    }
  }

  final Uri baseUri;
  final String modelName;
  final String Function()? modelNameProvider;
  final Duration timeout;
  final http.Client _client;
  List<String>? _cachedAvailableModels;
  DateTime? _modelsCachedAt;

  static bool isLoopbackUri(Uri uri) {
    if (uri.scheme != 'http' && uri.scheme != 'https') return false;
    final host = uri.host.toLowerCase();
    return host == '127.0.0.1' || host == 'localhost' || host == '::1';
  }

  Uri get _chatCompletionsUri {
    final normalizedPath = baseUri.path.endsWith('/')
        ? baseUri.path.substring(0, baseUri.path.length - 1)
        : baseUri.path;
    if (normalizedPath.endsWith('/chat/completions')) {
      return baseUri;
    }
    if (normalizedPath.endsWith('/v1')) {
      return baseUri.replace(path: '$normalizedPath/chat/completions');
    }
    return baseUri.replace(path: '$normalizedPath/v1/chat/completions');
  }

  Uri get _healthUri => baseUri.replace(path: '/health', query: null);

  Uri get _modelsUri {
    final normalizedPath = baseUri.path.endsWith('/')
        ? baseUri.path.substring(0, baseUri.path.length - 1)
        : baseUri.path;
    if (normalizedPath.endsWith('/chat/completions')) {
      return baseUri.replace(
        path: normalizedPath.replaceFirst(
          RegExp(r'/chat/completions$'),
          '/models',
        ),
        query: null,
      );
    }
    if (normalizedPath.endsWith('/v1')) {
      return baseUri.replace(path: '$normalizedPath/models', query: null);
    }
    return baseUri.replace(path: '$normalizedPath/v1/models', query: null);
  }

  Future<String> _resolveTargetModelName() async {
    final requested = (modelNameProvider?.call() ?? modelName).trim();
    final target = requested.isNotEmpty ? requested : modelName;
    if (modelNameProvider == null) return target;

    final available = await _listServerModelIds();
    if (available.isEmpty) return target;
    if (available.contains(target)) return target;
    // Graceful fallback when running a single-model server or while a tier model is not installed.
    for (final fallback in <String>['nurai-medium', 'nurai-local']) {
      if (available.contains(fallback)) return fallback;
    }
    return available.first;
  }

  Future<List<String>> _listServerModelIds() async {
    final cached = _cachedAvailableModels;
    final cachedAt = _modelsCachedAt;
    if (cached != null &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt) < const Duration(seconds: 10)) {
      return cached;
    }
    try {
      final resp = await _client
          .get(_modelsUri, headers: const <String, String>{'accept': 'application/json'})
          .timeout(const Duration(seconds: 2));
      if (resp.statusCode != 200) return const <String>[];
      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is! Map<String, Object?>) return const <String>[];
      final data = decoded['data'];
      if (data is! List<Object?>) return const <String>[];
      final ids = data
          .whereType<Map<String, Object?>>()
          .map((m) => (m['id'] as String?)?.trim() ?? '')
          .where((id) => id.isNotEmpty)
          .toList(growable: false);
      _cachedAvailableModels = ids;
      _modelsCachedAt = DateTime.now();
      return ids;
    } catch (_) {
      return const <String>[];
    }
  }

  Future<bool> checkHealth() async {
    try {
      final res = await _client
          .get(_healthUri)
          .timeout(const Duration(seconds: 2));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) async {
    final activeModel = await _resolveTargetModelName();
    return _postCompletion(
      <String, Object?>{
        'model': activeModel,
        'temperature': 0.0,
        'max_tokens': maxOutputTokens,
        'grammar': jsonGrammarSchema,
        'messages': <Map<String, String>>[
          <String, String>{'role': 'system', 'content': systemInstruction},
          <String, String>{'role': 'user', 'content': promptPayload},
        ],
      },
    );
  }

  @override
  Future<Result<String, DomainFailure>> generateConversationalJson({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
  }) async {
    final activeModel = await _resolveTargetModelName();
    return _postCompletion(
      <String, Object?>{
        'model': activeModel,
        'temperature': temperature,
        'top_p': 0.9,
        'repeat_penalty': 1.1,
        'max_tokens': maxOutputTokens,
        'response_format': const <String, String>{'type': 'json_object'},
        'messages': <Map<String, String>>[
          <String, String>{'role': 'system', 'content': systemInstruction},
          <String, String>{'role': 'user', 'content': promptPayload},
        ],
      },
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
    final activeModel = await _resolveTargetModelName();
    return _postStreamingCompletion(
      <String, Object?>{
        'model': activeModel,
        'temperature': temperature,
        'top_p': 0.9,
        'repeat_penalty': 1.1,
        'max_tokens': maxOutputTokens,
        'stream': true,
        'response_format': const <String, String>{'type': 'json_object'},
        'messages': <Map<String, String>>[
          <String, String>{'role': 'system', 'content': systemInstruction},
          <String, String>{'role': 'user', 'content': promptPayload},
        ],
      },
      onRawDelta: onRawDelta,
    );
  }

  Future<Result<String, DomainFailure>> _postStreamingCompletion(
    Map<String, Object?> payload, {
    required void Function(String rawDelta) onRawDelta,
  }) async {
    try {
      final req = http.Request('POST', _chatCompletionsUri)
        ..headers.addAll(const <String, String>{
          'content-type': 'application/json',
          'accept': 'text/event-stream, application/json',
        })
        ..body = jsonEncode(payload);

      final response = await _client.send(req).timeout(timeout);
      if (response.statusCode != 200) {
        await response.stream.drain<void>().catchError((_) {});
        return FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure(
            'Yerel llama.cpp sunucusu HTTP ${response.statusCode} döndürdü.',
          ),
        );
      }

      final deltaBuffer = StringBuffer();
      final rawFallback = StringBuffer();
      var sawDataLine = false;

      await readStreamLines(
        byteStream: response.stream,
        timeout: timeout,
        onLine: (rawLine) {
          final line = rawLine.trim();
          if (line.isEmpty) return;
          if (line.startsWith('data:')) {
            sawDataLine = true;
            final data = line.substring(5).trim();
            if (data.isEmpty || data == '[DONE]') return;
            try {
              final decoded = jsonDecode(data);
              if (decoded is! Map<String, Object?>) return;
              final choices = decoded['choices'];
              if (choices is! List<Object?> || choices.isEmpty) return;
              final first = choices.first;
              if (first is! Map<String, Object?>) return;
              final delta = first['delta'];
              final content =
                  delta is Map<String, Object?> ? delta['content'] : null;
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
            InferenceUnavailableFailure('Yerel llama.cpp akışı boş çıktı üretti.'),
          );
        }
        return Success<String, DomainFailure>(out);
      }

      final fallbackText = rawFallback.toString().trim();
      final decoded = jsonDecode(fallbackText);
      if (decoded is Map<String, Object?>) {
        final choices = decoded['choices'];
        if (choices is List<Object?> && choices.isNotEmpty) {
          final first = choices.first;
          if (first is Map<String, Object?>) {
            final msg = first['message'];
            final content = msg is Map<String, Object?> ? msg['content'] : null;
            if (content is String && content.trim().isNotEmpty) {
              final clean = content.trim();
              onRawDelta(clean);
              return Success<String, DomainFailure>(clean);
            }
          }
        }
      }
      return const FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('Yerel llama.cpp metin içeriği boş.'),
      );
    } catch (e) {
      return FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('Yerel llama.cpp sunucu hatası: $e'),
      );
    }
  }

  Future<Result<String, DomainFailure>> _postCompletion(
    Map<String, Object?> payload,
  ) async {
    try {
      final body = jsonEncode(payload);

      final response = await _client
          .post(
            _chatCompletionsUri,
            headers: const <String, String>{
              'content-type': 'application/json',
              'accept': 'application/json',
            },
            body: body,
          )
          .timeout(timeout);

      if (response.statusCode != 200) {
        return FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure(
            'Yerel llama.cpp sunucusu HTTP ${response.statusCode} döndürdü.',
          ),
        );
      }

      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, Object?>) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('Yerel llama.cpp yanıtı geçersiz JSON.'),
        );
      }
      final choices = decoded['choices'];
      if (choices is! List<Object?> || choices.isEmpty) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('Yerel llama.cpp boş çıktı üretti.'),
        );
      }
      final first = choices.first;
      if (first is! Map<String, Object?>) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('Yerel llama.cpp seçim biçimi hatalı.'),
        );
      }
      final message = first['message'];
      final content =
          message is Map<String, Object?> ? message['content'] : null;
      if (content is! String || content.trim().isEmpty) {
        return const FailureResult<String, DomainFailure>(
          InferenceUnavailableFailure('Yerel llama.cpp metin içeriği boş.'),
        );
      }

      return Success<String, DomainFailure>(content.trim());
    } catch (e) {
      return FailureResult<String, DomainFailure>(
        InferenceUnavailableFailure('Yerel llama.cpp sunucu hatası: $e'),
      );
    }
  }
}
