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

  test('LoopbackLlamaServerEngineAdapter routes dynamically across router presets and falls back cleanly on single-model server', () async {
    var requestedModel = 'nurai-instant';
    final sentModels = <String>[];
    var routerModels = <String>['nurai-instant', 'nurai-medium', 'nurai-high'];

    final mock = MockClient((request) async {
      if (request.url.path == '/v1/models') {
        return http.Response(
          jsonEncode(<String, Object?>{
            'data': routerModels
                .map((id) => <String, String>{'id': id})
                .toList(growable: false),
          }),
          200,
        );
      }
      final body = jsonDecode(request.body) as Map<String, Object?>;
      sentModels.add(body['model'] as String);
      return http.Response(
        jsonEncode(<String, Object?>{
          'choices': <Map<String, Object?>>[
            <String, Object?>{
              'message': <String, Object?>{'content': '{"reply":"ok"}'},
            },
          ],
        }),
        200,
      );
    });

    final routerAdapter = LoopbackLlamaServerEngineAdapter(
      baseUri: Uri.parse('http://127.0.0.1:8089/v1'),
      modelNameProvider: () => requestedModel,
      client: mock,
    );

    for (final alias in <String>['nurai-instant', 'nurai-medium', 'nurai-high']) {
      requestedModel = alias;
      final res = await routerAdapter.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'usr',
        maxOutputTokens: 128,
      );
      expect(res.isSuccess, isTrue);
    }
    expect(
      sentModels,
      equals(<String>['nurai-instant', 'nurai-medium', 'nurai-high']),
    );

    // Single-model server fallback: asking for nurai-high falls back cleanly to nurai-local
    routerModels = <String>['nurai-local'];
    final singleServerAdapter = LoopbackLlamaServerEngineAdapter(
      baseUri: Uri.parse('http://127.0.0.1:8089/v1'),
      modelNameProvider: () => 'nurai-high',
      client: mock,
    );
    final singleRes = await singleServerAdapter.generateConversationalJson(
      systemInstruction: 'sys',
      promptPayload: 'usr',
      maxOutputTokens: 128,
    );
    expect(singleRes.isSuccess, isTrue);
    expect(sentModels.last, equals('nurai-local'));
  });

  test('LoopbackLlamaServerEngineAdapter streams SSE choices delta chunks live', () async {
    Map<String, Object?>? capturedPayload;
    final mock = MockClient.streaming((request, bodyStream) async {
      final bodyBytes = await bodyStream.toBytes();
      if (request.url.path == '/v1/models') {
        return http.StreamedResponse(
          Stream<List<int>>.value(utf8.encode('{"data":[{"id":"nurai-instant"}]}')),
          200,
        );
      }
      capturedPayload =
          jsonDecode(utf8.decode(bodyBytes)) as Map<String, Object?>;
      final sseChunks = <List<int>>[
        utf8.encode(
          'data: {"choices":[{"delta":{"content":"{\\"reply\\":\\"Selam "}}]}\n\n',
        ),
        utf8.encode(
          'data: {"choices":[{"delta":{"content":"dostum\\",\\"abstain\\":false}"}}]}\n\n',
        ),
        utf8.encode('data: [DONE]\n\n'),
      ];
      return http.StreamedResponse(
        Stream<List<int>>.fromIterable(sseChunks),
        200,
        headers: const <String, String>{'content-type': 'text/event-stream'},
      );
    });

    final adapter = LoopbackLlamaServerEngineAdapter(
      baseUri: Uri.parse('http://127.0.0.1:8089/v1'),
      modelNameProvider: () => 'nurai-instant',
      client: mock,
    );

    final deltas = <String>[];
    final res = await adapter.generateConversationalJsonStream(
      systemInstruction: 'sys',
      promptPayload: 'usr',
      maxOutputTokens: 128,
      onRawDelta: deltas.add,
    );

    expect(capturedPayload?['stream'], isTrue);
    expect(
      deltas,
      equals(<String>[
        '{"reply":"Selam ',
        'dostum","abstain":false}',
      ]),
    );
    expect(res.isSuccess, isTrue);
    expect(
      (res as Success<String, DomainFailure>).value,
      equals('{"reply":"Selam dostum","abstain":false}'),
    );
  });
}
