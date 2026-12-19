import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:http/http.dart' as http;

/// Strictly loopback-only (`127.0.0.1` / `localhost` / `::1`) adapter for a local
/// `llama-server` process (e.g. Apple Metal desktop/simulator runs).
/// Refuses any remote host at construction time so user narratives never leave the device.
final class LoopbackLlamaServerEngineAdapter
    implements LocalInferenceEnginePort {
  LoopbackLlamaServerEngineAdapter({
    required this.baseUri,
    this.modelName = 'qwen25-3b-risale-v2b-q4km',
    this.timeout = const Duration(seconds: 30),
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
  final Duration timeout;
  final http.Client _client;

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
    try {
      final body = jsonEncode(<String, Object?>{
        'model': modelName,
        'temperature': 0.0,
        'max_tokens': maxOutputTokens,
        'grammar': jsonGrammarSchema,
        'messages': <Map<String, String>>[
          <String, String>{'role': 'system', 'content': systemInstruction},
          <String, String>{'role': 'user', 'content': promptPayload},
        ],
      });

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
