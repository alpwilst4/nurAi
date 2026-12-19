import 'dart:convert';
import 'dart:io';

import 'package:core_domain/core_domain.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guidance_data/guidance_data.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nurai_mobile/services/ai_provider_config.dart';
import 'package:nurai_mobile/services/chatgpt_oauth_service.dart';
import 'package:nurai_mobile/services/cloud_inference_adapters.dart';
import 'package:nurai_mobile/services/switchable_inference_engine.dart';

final class _LocalStubEngine implements ConversationalInferenceEnginePort {
  int calls = 0;

  @override
  Future<Result<String, DomainFailure>> generateConstrainedJson({
    required String systemInstruction,
    required String promptPayload,
    required String jsonGrammarSchema,
    required int maxOutputTokens,
  }) async {
    calls++;
    return const Success<String, DomainFailure>('{"source":"local"}');
  }

  @override
  Future<Result<String, DomainFailure>> generateConversationalJson({
    required String systemInstruction,
    required String promptPayload,
    required int maxOutputTokens,
    double temperature = 0.45,
  }) async {
    calls++;
    return const Success<String, DomainFailure>('{"source":"local"}');
  }
}

void main() {
  test('AiProviderController persists mode, BYOK config, and ChatGPT OAuth session locally', () async {
    final dir = await Directory.systemTemp.createTemp('nurai_ai_prefs_');
    try {
      final file = File('${dir.path}/ai_provider_prefs.json');
      final controller = await AiProviderController.loadFromFile(
        storageFile: file,
        defaultOpenAiOAuthClientId: 'app_default_test',
      );
      expect(controller.value.mode, equals(AiProviderMode.localOnDevice));
      expect(controller.value.openAiOAuthClientId, equals('app_default_test'));

      await controller.saveChatGptSession(
        accessToken: 'tok_chatgpt_123',
        refreshToken: 'ref_456',
        accountLabel: 'user@example.com',
      );
      expect(controller.value.mode, equals(AiProviderMode.chatGptOAuth));
      expect(controller.value.isCloudActiveAndReady, isTrue);

      final reloaded = await AiProviderController.loadFromFile(storageFile: file);
      expect(reloaded.value.mode, equals(AiProviderMode.chatGptOAuth));
      expect(reloaded.value.chatGptAccessToken, equals('tok_chatgpt_123'));
      expect(reloaded.value.chatGptAccountLabel, equals('user@example.com'));

      await reloaded.disconnectChatGpt();
      expect(reloaded.value.mode, equals(AiProviderMode.localOnDevice));
      expect(reloaded.value.isChatGptConnected, isFalse);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('ChatGptOAuthService uses dynamic_agent_client PKCE, captures issued client_id on loopback, and exchanges code', () async {
    final pkce = ChatGptOAuthService.generatePkceBundle();
    expect(pkce.codeVerifier.length, greaterThanOrEqualTo(43));
    expect(
      pkce.codeChallenge,
      equals(ChatGptOAuthService.computeS256Challenge(pkce.codeVerifier)),
    );

    final mockHttp = MockClient((req) async {
      expect(req.url.toString(), equals('https://auth.openai.com/api/accounts/oauth/token'));
      expect(req.body, contains('grant_type=authorization_code'));
      expect(req.body, contains('client_id=oaiapp_issued_999'));
      expect(req.body, isNot(contains('dynamic_agent_client')));
      return http.Response(
        jsonEncode(<String, Object?>{
          'access_token': 'oauth_access_xyz',
          'refresh_token': 'oauth_refresh_abc',
          'expires_in': 3600,
        }),
        200,
      );
    });

    final oauth = ChatGptOAuthService(client: mockHttp);
    final authUri = oauth.buildAuthorizationUri(
      redirectUri: Uri.parse('http://127.0.0.1:1455/auth/callback'),
      pkce: pkce,
      extAgentHostId: 'urn:uuid:11111111-1111-4111-8111-111111111111',
    );
    expect(authUri.host, equals('auth.openai.com'));
    expect(authUri.queryParameters['client_id'], equals('dynamic_agent_client'));
    expect(authUri.queryParameters['agent_name_hint'], equals('NurAI'));
    expect(authUri.queryParameters['ext_agent_host_id'], startsWith('urn:uuid:'));
    expect(authUri.queryParameters['scope'], contains('resource.invoke'));
    expect(authUri.queryParameters['scope'], contains('chatgpt.tokens.use.direct'));
    expect(authUri.queryParameters.containsKey('resource'), isFalse);
    expect(authUri.queryParameters['code_challenge_method'], equals('S256'));

    // End-to-end loopback interactive flow capturing dynamically issued client_id
    final res = await oauth.signInInteractive(
      extAgentHostId: 'urn:uuid:11111111-1111-4111-8111-111111111111',
      browserLauncher: (launchedUri) async {
        final redirect = Uri.parse(launchedUri.queryParameters['redirect_uri']!);
        final state = launchedUri.queryParameters['state']!;
        final callbackUri = redirect.replace(
          queryParameters: <String, String>{
            'code': 'auth_code_777',
            'state': state,
            'client_id': 'oaiapp_issued_999',
          },
        );
        final client = HttpClient();
        final req = await client.getUrl(callbackUri);
        final resp = await req.close();
        await resp.drain<void>();
        client.close();
      },
    );
    expect(res.isSuccess, isTrue);
    final session = (res as Success<ChatGptOAuthSession, DomainFailure>).value;
    expect(session.accessToken, equals('oauth_access_xyz'));
    expect(session.refreshToken, equals('oauth_refresh_abc'));
    expect(session.issuedClientId, equals('oaiapp_issued_999'));
  });

  test('SwitchableInferenceEngine routes cleanly across Local, ChatGPT OAuth, Gemini, OpenAI, and Claude', () async {
    final local = _LocalStubEngine();
    final controller = AiProviderController();
    final seenHosts = <String>[];

    final mockHttp = MockClient((req) async {
      seenHosts.add(req.url.host);
      if (req.url.host == 'api.openai.com') {
        expect(req.headers['authorization'], startsWith('Bearer '));
        return http.Response(
          jsonEncode(<String, Object?>{
            'choices': <Map<String, Object?>>[
              <String, Object?>{
                'message': <String, Object?>{'content': '{"reply":"openai_ok"}'},
              },
            ],
          }),
          200,
        );
      }
      if (req.url.host == 'generativelanguage.googleapis.com') {
        expect(req.headers['x-goog-api-key'], equals('AIza-test'));
        return http.Response(
          jsonEncode(<String, Object?>{
            'candidates': <Map<String, Object?>>[
              <String, Object?>{
                'content': <String, Object?>{
                  'parts': <Map<String, Object?>>[
                    <String, Object?>{'text': '{"reply":"gemini_ok"}'},
                  ],
                },
              },
            ],
          }),
          200,
        );
      }
      if (req.url.host == 'api.anthropic.com') {
        expect(req.headers['x-api-key'], equals('sk-ant-test'));
        return http.Response(
          jsonEncode(<String, Object?>{
            'content': <Map<String, Object?>>[
              <String, Object?>{'type': 'text', 'text': '{"reply":"claude_ok"}'},
            ],
          }),
          200,
        );
      }
      return http.Response('not found', 404);
    });

    final router = SwitchableInferenceEngine(
      localEngine: local,
      providerController: controller,
      httpClient: mockHttp,
    );

    // 1. Default -> Local
    final r1 = await router.generateConversationalJson(
      systemInstruction: 'sys',
      promptPayload: 'hi',
      maxOutputTokens: 64,
    );
    expect((r1 as Success<String, DomainFailure>).value, contains('local'));
    expect(local.calls, equals(1));

    // 2. ChatGPT OAuth
    await controller.saveChatGptSession(accessToken: 'oauth_tok_1');
    final r2 = await router.generateConversationalJson(
      systemInstruction: 'sys',
      promptPayload: 'hi',
      maxOutputTokens: 64,
    );
    expect((r2 as Success<String, DomainFailure>).value, contains('openai_ok'));

    // 3. Gemini BYOK
    await controller.saveByokConfig(vendor: ByokVendor.gemini, apiKey: 'AIza-test');
    final r3 = await router.generateConversationalJson(
      systemInstruction: 'sys',
      promptPayload: 'hi',
      maxOutputTokens: 64,
    );
    expect((r3 as Success<String, DomainFailure>).value, contains('gemini_ok'));

    // 4. Claude BYOK
    await controller.saveByokConfig(vendor: ByokVendor.claude, apiKey: 'sk-ant-test');
    final r4 = await router.generateConversationalJson(
      systemInstruction: 'sys',
      promptPayload: 'hi',
      maxOutputTokens: 64,
    );
    expect((r4 as Success<String, DomainFailure>).value, contains('claude_ok'));

    expect(
      seenHosts,
      equals(<String>[
        'api.openai.com',
        'generativelanguage.googleapis.com',
        'api.anthropic.com',
      ]),
    );
  });

  test('Cloud adapters return clean failure on HTTP 401 without throwing', () async {
    final mock401 = MockClient((_) async => http.Response('Unauthorized', 401));
    final gemini = GeminiApiInferenceAdapter(apiKey: 'bad', client: mock401);
    final res = await gemini.generateConversationalJson(
      systemInstruction: 's',
      promptPayload: 'p',
      maxOutputTokens: 32,
    );
    expect(res.isFailure, isTrue);
  });
}
