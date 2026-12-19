import 'dart:convert';

import 'package:core_domain/core_domain.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nurai_mobile/services/loopback_llama_server_engine_adapter.dart';

void main() {
  test('LoopbackLlamaServerEngineAdapter rejects non-loopback remote URIs', () {
    expect(
      () => LoopbackLlamaServerEngineAdapter(
        baseUri: Uri.parse('https://remote.example.com/v1'),
      ),
      throwsArgumentError,
    );
  });

  test('LoopbackLlamaServerEngineAdapter forwards GBNF grammar to local llama-server', () async {
    Map<String, Object?>? capturedRequest;
    final mock = MockClient((request) async {
      if (request.url.path == '/health') {
        return http.Response('{"status":"ok"}', 200);
      }
      expect(request.url.toString(), equals('http://127.0.0.1:8089/v1/chat/completions'));
      capturedRequest = jsonDecode(request.body) as Map<String, Object?>;
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {
                'content':
                    '{"detected_theme_codes":["hastalik_sabir"],"claims":[],"abstain":true}',
              },
            },
          ],
        }),
        200,
        headers: {'content-type': 'application/json'},
      );
    });

    final adapter = LoopbackLlamaServerEngineAdapter(
      baseUri: Uri.parse('http://127.0.0.1:8089/v1'),
      client: mock,
    );

    expect(await adapter.checkHealth(), isTrue);
    final res = await adapter.generateConstrainedJson(
      systemInstruction: 'SYS_PROMPT',
      promptPayload: 'USER_PAYLOAD',
      jsonGrammarSchema: 'root ::= "{}"',
      maxOutputTokens: 256,
    );

    expect(res.isSuccess, isTrue);
    expect(capturedRequest?['grammar'], equals('root ::= "{}"'));
    expect(capturedRequest?['temperature'], equals(0.0));
    expect(capturedRequest?['max_tokens'], equals(256));
    expect(
      (res as Success<String, DomainFailure>).value,
      contains('"abstain":true'),
    );
  });
}
