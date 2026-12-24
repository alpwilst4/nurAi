import 'dart:convert';
import 'dart:io';

import 'package:core_domain/core_domain.dart';
import 'package:flutter/services.dart';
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
      if (req.url.toString() == 'https://auth.openai.com/api/accounts/oauth/token') {
        expect(req.body, contains('grant_type=authorization_code'));
        expect(req.body, contains('client_id=oaiapp_issued_999'));
        expect(req.body, contains('resource=https%3A%2F%2Fapi.openai.com%2Fv1'));
        expect(req.body, isNot(contains('dynamic_agent_client')));
        return http.Response(
          jsonEncode(<String, Object?>{
            'access_token': 'oauth_access_xyz',
            'refresh_token': 'oauth_refresh_abc',
            'expires_in': 3600,
          }),
          200,
        );
      }
      if (req.url.toString() == 'https://api.openai.com/v1/models') {
        expect(req.headers['authorization'], equals('Bearer oauth_access_xyz'));
        return http.Response(
          jsonEncode(<String, Object?>{
            'models': <Map<String, Object?>>[
              <String, Object?>{'slug': 'internal-hidden', 'visibility': 'hide'},
              <String, Object?>{'slug': 'gpt-5.4-mini', 'visibility': 'list'},
            ],
          }),
          200,
        );
      }
      return http.Response('unexpected ${req.url}', 404);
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
    expect(authUri.queryParameters['resource'], equals('https://api.openai.com/v1'));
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
    expect(session.defaultModelSlug, equals('gpt-5.4-mini'));
  });

  test('ChatGptOAuthService surfaces OpenAI JSON error detail on HTTP 400 and includes resource on refresh', () async {
    final mock400 = MockClient((req) async {
      expect(req.body, contains('resource=https%3A%2F%2Fapi.openai.com%2Fv1'));
      return http.Response(
        jsonEncode(<String, Object?>{
          'error': 'invalid_grant',
          'error_description': 'code expired',
        }),
        400,
      );
    });
    final oauth = ChatGptOAuthService(client: mock400);
    final res = await oauth.refreshAccessToken(
      clientId: 'oaiapp_123',
      refreshToken: 'ref_expired',
    );
    expect(res.isFailure, isTrue);
    final msg = (res as FailureResult<ChatGptOAuthSession, DomainFailure>).failure.message;
    expect(msg, contains('HTTP 400'));
    expect(msg, contains('invalid_grant'));
    expect(msg, contains('code expired'));
  });

  test('SwitchableInferenceEngine routes cleanly across Local, ChatGPT OAuth, Gemini, OpenAI, and Claude', () async {
    final local = _LocalStubEngine();
    final controller = AiProviderController();
    final seenHosts = <String>[];

    final mockHttp = MockClient((req) async {
      seenHosts.add('${req.url.host}${req.url.path}');
      if (req.url.host == 'api.openai.com' && req.url.path == '/v1/models') {
        expect(req.headers['authorization'], equals('Bearer oauth_tok_1'));
        return http.Response(
          jsonEncode(<String, Object?>{
            'models': <Map<String, Object?>>[
              <String, Object?>{'slug': 'gpt-5-mini', 'visibility': 'list'},
            ],
          }),
          200,
        );
      }
      if (req.url.host == 'api.openai.com' && req.url.path == '/v1/responses') {
        expect(req.headers['authorization'], equals('Bearer oauth_tok_1'));
        final payload = jsonDecode(req.body) as Map<String, Object?>;
        expect(payload['model'], equals('gpt-5-mini'));
        expect(payload['store'], isFalse);
        expect(payload['stream'], isTrue);
        expect(payload['instructions'], equals('sys'));
        return http.Response(
          'event: response.output_text.delta\n'
          'data: {"type":"response.output_text.delta","delta":"{\\"reply\\":\\""}\n\n'
          'event: response.output_text.delta\n'
          'data: {"type":"response.output_text.delta","delta":"chatgpt_responses_ok\\"}"}\n\n'
          'event: response.completed\n'
          'data: {"type":"response.completed","response":{"output":[]}}\n\n',
          200,
          headers: const <String, String>{'content-type': 'text/event-stream'},
        );
      }
      if (req.url.host == 'api.openai.com' && req.url.path == '/v1/chat/completions') {
        expect(req.headers['authorization'], startsWith('Bearer '));
        return http.Response(
          jsonEncode(<String, Object?>{
            'choices': <Map<String, Object?>>[
              <String, Object?>{
                'message': <String, Object?>{'content': '{"reply":"openai_byok_ok"}'},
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

    // 2. ChatGPT OAuth -> /v1/models + /v1/responses SSE
    await controller.saveChatGptSession(accessToken: 'oauth_tok_1');
    final r2 = await router.generateConversationalJson(
      systemInstruction: 'sys',
      promptPayload: 'hi',
      maxOutputTokens: 64,
    );
    expect((r2 as Success<String, DomainFailure>).value, contains('chatgpt_responses_ok'));

    // 3. OpenAI BYOK -> /v1/chat/completions
    await controller.saveByokConfig(vendor: ByokVendor.openAi, apiKey: 'sk-test-byok');
    final r2b = await router.generateConversationalJson(
      systemInstruction: 'sys',
      promptPayload: 'hi',
      maxOutputTokens: 64,
    );
    expect((r2b as Success<String, DomainFailure>).value, contains('openai_byok_ok'));

    // 4. Gemini BYOK
    await controller.saveByokConfig(vendor: ByokVendor.gemini, apiKey: 'AIza-test');
    final r3 = await router.generateConversationalJson(
      systemInstruction: 'sys',
      promptPayload: 'hi',
      maxOutputTokens: 64,
    );
    expect((r3 as Success<String, DomainFailure>).value, contains('gemini_ok'));

    // 5. Claude BYOK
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
        'api.openai.com/v1/models',
        'api.openai.com/v1/responses',
        'api.openai.com/v1/chat/completions',
        'generativelanguage.googleapis.com/v1beta/models/gemini-3-flash-preview:generateContent',
        'api.anthropic.com/v1/messages',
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

  test('SwitchableInferenceEngine falls back to local LLM when cloud mode has no credentials', () async {
    final local = _LocalStubEngine();
    final controller = AiProviderController();
    final router = SwitchableInferenceEngine(
      localEngine: local,
      providerController: controller,
    );

    // User tapped ChatGPT tab without finishing OAuth sign-in
    await controller.setMode(AiProviderMode.chatGptOAuth);
    final r1 = await router.generateConversationalJson(
      systemInstruction: 'sys',
      promptPayload: 'hi',
      maxOutputTokens: 64,
    );
    expect((r1 as Success<String, DomainFailure>).value, contains('local'));
    expect(local.calls, equals(1));

    // User tapped BYOK tab without saving an API key
    await controller.setMode(AiProviderMode.byokApiKey);
    final r2 = await router.generateConversationalJson(
      systemInstruction: 'sys',
      promptPayload: 'hi',
      maxOutputTokens: 64,
    );
    expect((r2 as Success<String, DomainFailure>).value, contains('local'));
    expect(local.calls, equals(2));

    // testActiveConnection still clearly reports the missing key
    final testRes = await router.testActiveConnection();
    expect(testRes.isFailure, isTrue);
  });

  test('ChatModelTier persists locally and maps anonymous Instant/Medium/High to real backend models', () async {
    final dir = await Directory.systemTemp.createTemp('nurai_tier_prefs_');
    try {
      final file = File('${dir.path}/prefs.json');
      final controller = await AiProviderController.loadFromFile(storageFile: file);
      expect(controller.value.modelTier, equals(ChatModelTier.medium));

      await controller.setModelTier(ChatModelTier.high);
      final reloaded = await AiProviderController.loadFromFile(storageFile: file);
      expect(reloaded.value.modelTier, equals(ChatModelTier.high));

      // Local router aliases
      expect(
        AiProviderSettings.localRouterModelIdFor(ChatModelTier.instant),
        equals('nurai-instant'),
      );
      expect(
        AiProviderSettings.localRouterModelIdFor(ChatModelTier.medium),
        equals('nurai-medium'),
      );
      expect(
        AiProviderSettings.localRouterModelIdFor(ChatModelTier.high),
        equals('nurai-high'),
      );

      // UI label for High stays anonymous
      expect(AiProviderSettings.tierLabel(ChatModelTier.high), equals('High'));

      // ChatGPT /v1/models tier selection capped at gpt-6.2-sol (medium) for High
      const solCatalog = <String>['gpt-6.2-astra', 'gpt-6.2-sol', 'gpt-6-luna'];
      final instantSol = AiProviderSettings.selectChatGptTargetForTier(
        solCatalog,
        ChatModelTier.instant,
      );
      expect(instantSol.modelSlug, equals('gpt-6-luna'));
      expect(instantSol.reasoningEffort, isNull);
      final mediumSol = AiProviderSettings.selectChatGptTargetForTier(
        solCatalog,
        ChatModelTier.medium,
      );
      expect(mediumSol.modelSlug, equals('gpt-6.2-sol'));
      expect(mediumSol.reasoningEffort, equals('low'));
      final highSol = AiProviderSettings.selectChatGptTargetForTier(
        solCatalog,
        ChatModelTier.high,
      );
      expect(highSol.modelSlug, equals('gpt-6.2-sol'));
      expect(highSol.reasoningEffort, equals('medium'));

      // Catalog with intermediate gpt-6.2-sol-fast
      const fastCatalog = <String>[
        'gpt-6.2-astra',
        'gpt-6.2-sol',
        'gpt-6.2-sol-fast',
        'gpt-6-luna',
      ];
      expect(
        AiProviderSettings.selectChatGptTargetForTier(
          fastCatalog,
          ChatModelTier.instant,
        ).modelSlug,
        equals('gpt-6-luna'),
      );
      final midFast = AiProviderSettings.selectChatGptTargetForTier(
        fastCatalog,
        ChatModelTier.medium,
      );
      expect(midFast.modelSlug, equals('gpt-6.2-sol-fast'));
      expect(midFast.reasoningEffort, equals('low'));
      final highFast = AiProviderSettings.selectChatGptTargetForTier(
        fastCatalog,
        ChatModelTier.high,
      );
      expect(highFast.modelSlug, equals('gpt-6.2-sol'));
      expect(highFast.reasoningEffort, equals('medium'));

      // Catalog with nano + mini + sol + astra
      const miniNanoCatalog = <String>[
        'gpt-6.2-astra',
        'gpt-6.2-sol',
        'gpt-5.4-mini',
        'gpt-5.4-nano',
      ];
      final instantNano = AiProviderSettings.selectChatGptTargetForTier(
        miniNanoCatalog,
        ChatModelTier.instant,
      );
      expect(instantNano.modelSlug, equals('gpt-5.4-nano'));
      expect(instantNano.reasoningEffort, isNull);
      final mediumMini = AiProviderSettings.selectChatGptTargetForTier(
        miniNanoCatalog,
        ChatModelTier.medium,
      );
      expect(mediumMini.modelSlug, equals('gpt-5.4-mini'));
      expect(mediumMini.reasoningEffort, isNull);
      final highMini = AiProviderSettings.selectChatGptTargetForTier(
        miniNanoCatalog,
        ChatModelTier.high,
      );
      expect(highMini.modelSlug, equals('gpt-6.2-sol'));
      expect(highMini.reasoningEffort, equals('medium'));

      // Single gpt-6.2-sol catalog never sends reasoning.effort="none"
      const onlySol = <String>['gpt-6.2-sol'];
      final instantOnlySol = AiProviderSettings.selectChatGptTargetForTier(
        onlySol,
        ChatModelTier.instant,
      );
      expect(instantOnlySol.modelSlug, equals('gpt-6.2-sol'));
      expect(instantOnlySol.reasoningEffort, equals('low'));
      final mediumOnlySol = AiProviderSettings.selectChatGptTargetForTier(
        onlySol,
        ChatModelTier.medium,
      );
      expect(mediumOnlySol.modelSlug, equals('gpt-6.2-sol'));
      expect(mediumOnlySol.reasoningEffort, equals('low'));
      final highOnlySol = AiProviderSettings.selectChatGptTargetForTier(
        onlySol,
        ChatModelTier.high,
      );
      expect(highOnlySol.modelSlug, equals('gpt-6.2-sol'));
      expect(highOnlySol.reasoningEffort, equals('medium'));

      // Legacy gpt-5 catalog caps out below pro flagships
      const catalog = <String>['gpt-5', 'gpt-5-mini', 'gpt-5-pro'];
      expect(
        AiProviderSettings.selectChatGptSlugForTier(catalog, ChatModelTier.instant),
        equals('gpt-5-mini'),
      );
      expect(
        AiProviderSettings.selectChatGptSlugForTier(catalog, ChatModelTier.medium),
        equals('gpt-5'),
      );
      expect(
        AiProviderSettings.selectChatGptSlugForTier(catalog, ChatModelTier.high),
        equals('gpt-5'),
      );

      // Empty catalog defaults safely to lightweight gpt-6-luna (no reasoning) across all tiers
      for (final tier in ChatModelTier.values) {
        final emptyTarget = AiProviderSettings.selectChatGptTargetForTier(
          const <String>[],
          tier,
        );
        expect(emptyTarget.modelSlug, equals('gpt-6-luna'));
        expect(emptyTarget.reasoningEffort, isNull);
      }
      // Empty catalog with explicit saved fallback gpt-6.2-sol still resolves up to medium reasoning
      final fallbackHigh = AiProviderSettings.selectChatGptTargetForTier(
        const <String>[],
        ChatModelTier.high,
        fallback: 'gpt-6.2-sol',
      );
      expect(fallbackHigh.modelSlug, equals('gpt-6.2-sol'));
      expect(fallbackHigh.reasoningEffort, equals('medium'));

      // BYOK auto-tiering when user has not entered a custom override
      await reloaded.saveByokConfig(vendor: ByokVendor.gemini, apiKey: 'AIza-x');
      await reloaded.setModelTier(ChatModelTier.instant);
      expect(reloaded.value.effectiveByokModel, equals('gemini-3.5-flash-lite'));
      await reloaded.setModelTier(ChatModelTier.medium);
      expect(reloaded.value.effectiveByokModel, equals('gemini-3-flash-preview'));
      await reloaded.setModelTier(ChatModelTier.high);
      expect(reloaded.value.effectiveByokModel, equals('gemini-4-helium'));
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test(
    'ChatGptOAuthService prefers native openAuthBrowser, auto-closes via closeAuthBrowser, and connectWithController persists session',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('com.nurai/device_runtime');
      final invokedMethods = <String>[];
      Uri? openedAuthUri;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
        invokedMethods.add(call.method);
        if (call.method == 'openAuthBrowser') {
          final args = call.arguments as Map<Object?, Object?>;
          openedAuthUri = Uri.parse(args['url']! as String);
          // Simulate OpenAI redirecting back inside the foreground SFSafariViewController sheet.
          final redirect = Uri.parse(openedAuthUri!.queryParameters['redirect_uri']!);
          final state = openedAuthUri!.queryParameters['state']!;
          final callbackUrl = redirect.replace(
            queryParameters: <String, String>{
              'code': 'mobile-auth-code',
              'state': state,
              'client_id': 'app_mobile_issued',
            },
          );
          final socket =
              await Socket.connect(callbackUrl.host, callbackUrl.port);
          socket.write(
            'GET ${callbackUrl.path}?${callbackUrl.query} HTTP/1.1\r\n'
            'Host: 127.0.0.1\r\n'
            'Connection: close\r\n\r\n',
          );
          await socket.flush();
          await socket.drain<void>();
          socket.destroy();
          return true;
        }
        if (call.method == 'closeAuthBrowser') {
          return true;
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final mockHttp = MockClient((req) async {
        if (req.url.path.endsWith('/oauth/token')) {
          return http.Response(
            jsonEncode(<String, Object?>{
              'access_token': 'eyJ-mobile-token',
              'refresh_token': 'rt-mobile-1',
              'expires_in': 3600,
            }),
            200,
          );
        }
        if (req.url.path.endsWith('/v1/models')) {
          return http.Response(
            jsonEncode(<String, Object?>{
              'models': <Map<String, Object?>>[
                <String, Object?>{'slug': 'gpt-5-mini', 'visibility': 'list'},
              ],
            }),
            200,
          );
        }
        return http.Response('not found', 404);
      });

      final controller = AiProviderController();
      final oauth = ChatGptOAuthService(client: mockHttp);
      final res = await oauth.connectWithController(controller: controller);

      expect(res.isSuccess, isTrue);
      expect(openedAuthUri, isNotNull);
      expect(invokedMethods, contains('openAuthBrowser'));
      expect(invokedMethods, contains('closeAuthBrowser'));
      expect(controller.value.mode, equals(AiProviderMode.chatGptOAuth));
      expect(controller.value.isChatGptConnected, isTrue);
      expect(controller.value.issuedChatGptClientId, equals('app_mobile_issued'));
    },
  );

  test(
    'ChatGptOAuthService cancels immediately when native SFSafariViewController emits authBrowserDismissed',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('com.nurai/device_runtime');
      const codec = StandardMethodCodec();

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
        if (call.method == 'openAuthBrowser') {
          // Simulate user tapping Cancel / Done on the iOS mobile sheet right away.
          Future<void>.microtask(() {
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .handlePlatformMessage(
              channel.name,
              codec.encodeMethodCall(const MethodCall('authBrowserDismissed')),
              (_) {},
            );
          });
          return true;
        }
        if (call.method == 'closeAuthBrowser') return true;
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final oauth = ChatGptOAuthService();
      final res = await oauth.signInInteractive(
        extAgentHostId: 'urn:uuid:dismiss-test',
        timeout: const Duration(seconds: 30),
      );
      expect(res.isFailure, isTrue);
      expect(
        (res as FailureResult<ChatGptOAuthSession, DomainFailure>)
            .failure
            .message,
        contains('kapatıldı'),
      );
    },
  );

  test(
    'SwitchableInferenceEngine sends gpt-6.2-sol with reasoning.effort=medium on High, omits reasoning on Instant, and retries cleanly on HTTP 400 reasoning error',
    () async {
      final seenPayloads = <Map<String, Object?>>[];
      var failFirstWithReasoningError = false;

      final mockHttp = MockClient((req) async {
        if (req.url.path == '/v1/models') {
          return http.Response(
            jsonEncode(<String, Object?>{
              'models': <Map<String, Object?>>[
                <String, Object?>{'slug': 'gpt-6.2-astra', 'visibility': 'list'},
                <String, Object?>{'slug': 'gpt-6.2-sol', 'visibility': 'list'},
                <String, Object?>{'slug': 'gpt-6-luna', 'visibility': 'list'},
              ],
            }),
            200,
          );
        }
        if (req.url.path == '/v1/responses') {
          final body = jsonDecode(req.body) as Map<String, Object?>;
          seenPayloads.add(body);
          if (failFirstWithReasoningError && body.containsKey('reasoning')) {
            failFirstWithReasoningError = false;
            return http.Response(
              jsonEncode(<String, Object?>{
                'error': <String, Object?>{
                  'code': 'unsupported_parameter',
                  'message': 'reasoning.effort is not supported for this model',
                },
              }),
              400,
            );
          }
          return http.Response(
            'data: {"type":"response.output_text.delta","delta":"{\\"reply\\":\\"ok\\"}"}\n\n',
            200,
            headers: const <String, String>{'content-type': 'text/event-stream'},
          );
        }
        return http.Response('not found', 404);
      });

      final controller = AiProviderController();
      await controller.saveChatGptSession(accessToken: 'tok_sol_test');
      final router = SwitchableInferenceEngine(
        localEngine: _LocalStubEngine(),
        providerController: controller,
        httpClient: mockHttp,
      );

      // 1. High -> gpt-6.2-sol + reasoning.effort = medium (astra excluded!)
      await controller.setModelTier(ChatModelTier.high);
      final highRes = await router.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'hi',
        maxOutputTokens: 64,
      );
      expect(highRes.isSuccess, isTrue);
      expect(seenPayloads.last['model'], equals('gpt-6.2-sol'));
      expect(
        seenPayloads.last['reasoning'],
        equals(<String, Object?>{'effort': 'medium'}),
      );

      // 2. Instant -> gpt-6-luna, reasoning omitted
      await controller.setModelTier(ChatModelTier.instant);
      final instRes = await router.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'hi',
        maxOutputTokens: 64,
      );
      expect(instRes.isSuccess, isTrue);
      expect(seenPayloads.last['model'], equals('gpt-6-luna'));
      expect(seenPayloads.last.containsKey('reasoning'), isFalse);

      // 3. HTTP 400 mentioning reasoning.effort -> retries once without reasoning and succeeds
      await controller.setModelTier(ChatModelTier.high);
      failFirstWithReasoningError = true;
      seenPayloads.clear();
      final retryRes = await router.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'hi',
        maxOutputTokens: 64,
      );
      expect(retryRes.isSuccess, isTrue);
      expect(seenPayloads.length, equals(2));
      expect(seenPayloads.first['reasoning'], equals(<String, Object?>{'effort': 'medium'}));
      expect(seenPayloads.last.containsKey('reasoning'), isFalse);
    },
  );

  test(
    'NurAiCloudProxyInferenceAdapter serves zero-login requests with tier/token/deviceId, yields to ChatGPT OAuth, and surfaces HTTP 429 Turkish message',
    () async {
      final seenRequests = <http.Request>[];
      var return429 = false;

      final mockHttp = MockClient((req) async {
        seenRequests.add(req);
        if (req.url.host == 'nurai-ai-proxy.example.run.app') {
          if (return429) {
            return http.Response(
              jsonEncode(<String, Object?>{
                'error': 'daily_limit',
                'message':
                    'Günlük ücretsiz sohbet limitine ulaştın. İstersen Ayarlar’dan kendi ChatGPT hesabını bağlayarak devam edebilirsin.',
              }),
              429,
            );
          }
          return http.Response(
            jsonEncode(<String, Object?>{
              'text': '{"reply":"bulut_ok"}',
              'tier': 'high',
            }),
            200,
          );
        }
        if (req.url.host == 'api.openai.com' && req.url.path == '/v1/models') {
          return http.Response(
            jsonEncode(<String, Object?>{
              'models': <Map<String, Object?>>[
                <String, Object?>{'slug': 'gpt-6.2-sol', 'visibility': 'list'},
              ],
            }),
            200,
          );
        }
        if (req.url.host == 'api.openai.com' && req.url.path == '/v1/responses') {
          return http.Response(
            'data: {"type":"response.output_text.delta","delta":"{\\"reply\\":\\"oauth_wins\\"}"}\n\n',
            200,
            headers: const <String, String>{'content-type': 'text/event-stream'},
          );
        }
        return http.Response('not found', 404);
      });

      final controller = AiProviderController();
      await controller.setModelTier(ChatModelTier.high);
      final proxy = NurAiCloudProxyInferenceAdapter(
        baseUri: Uri.parse('https://nurai-ai-proxy.example.run.app'),
        appToken: 'proxy-tok-xyz',
        tierProvider: () => controller.value.modelTier,
        deviceIdProvider: () async => 'urn:uuid:dev-1234',
        client: mockHttp,
      );
      final local = _LocalStubEngine();
      final router = SwitchableInferenceEngine(
        localEngine: local,
        providerController: controller,
        cloudProxyEngine: proxy,
        isLocalReadyProvider: () => false,
        httpClient: mockHttp,
      );

      // 1. Local unavailable -> Cloud Run proxy handles request with tier/token/deviceId
      expect(router.isCloudProxyActive, isTrue);
      final r1 = await router.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'hi',
        maxOutputTokens: 256,
      );
      expect((r1 as Success<String, DomainFailure>).value, contains('bulut_ok'));
      expect(local.calls, equals(0));
      final proxyReq = seenRequests.last;
      expect(proxyReq.url.path, equals('/v1/generate'));
      expect(proxyReq.headers['x-nurai-app-token'], equals('proxy-tok-xyz'));
      expect(proxyReq.headers['x-nurai-device-id'], equals('urn:uuid:dev-1234'));
      expect((jsonDecode(proxyReq.body) as Map<String, Object?>)['tier'], equals('high'));

      // 2. HTTP 429 surfaces Turkish rate-limit message cleanly
      return429 = true;
      final r429 = await router.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'hi',
        maxOutputTokens: 256,
      );
      expect(r429.isFailure, isTrue);
      expect(
        (r429 as FailureResult<String, DomainFailure>).failure.message,
        contains('Günlük ücretsiz sohbet limitine ulaştın'),
      );

      // 3. ChatGPT OAuth connected -> overrides Cloud Run proxy immediately
      return429 = false;
      await controller.saveChatGptSession(accessToken: 'tok_chatgpt_override');
      expect(router.isCloudProxyActive, isFalse);
      final rOAuth = await router.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'hi',
        maxOutputTokens: 256,
      );
      expect((rOAuth as Success<String, DomainFailure>).value, contains('oauth_wins'));
    },
  );

  test(
    'ChatGPT Free plan detection, persistence, disconnect reset, and reasoning omission',
    () async {
      // Lightweight / Free catalogs always detect freeBasic and never emit reasoning.effort
      for (final freeCatalog in const <List<String>>[
        <String>['gpt-6-luna'],
        <String>['gpt-5.4-mini', 'gpt-5.4-nano'],
        <String>['gpt-4o-mini', 'gpt-3.5-turbo'],
        <String>['gpt-5-instant'],
      ]) {
        expect(
          AiProviderSettings.detectChatGptPlanCapability(freeCatalog),
          equals(ChatGptPlanCapability.freeBasic),
        );
        for (final tier in ChatModelTier.values) {
          final target = AiProviderSettings.selectChatGptTargetForTier(
            freeCatalog,
            tier,
          );
          expect(target.reasoningEffort, isNull);
        }
      }

      // Confirmed empty / restricted catalog -> freeBasic; unconfirmed -> unknown
      expect(
        AiProviderSettings.detectChatGptPlanCapability(
          const <String>[],
          confirmedEmptyOrRestricted: true,
        ),
        equals(ChatGptPlanCapability.freeBasic),
      );
      expect(
        AiProviderSettings.detectChatGptPlanCapability(const <String>[]),
        equals(ChatGptPlanCapability.unknown),
      );

      // Standard Plus/Pro catalogs -> standard
      for (final stdCatalog in const <List<String>>[
        <String>['gpt-6.2-astra', 'gpt-6.2-sol', 'gpt-6-luna'],
        <String>['gpt-6.2-sol-fast', 'gpt-6-luna'],
        <String>['gpt-5', 'gpt-5-mini'],
      ]) {
        expect(
          AiProviderSettings.detectChatGptPlanCapability(stdCatalog),
          equals(ChatGptPlanCapability.standard),
        );
      }

      // Persistence & clean reset on disconnect
      final dir = await Directory.systemTemp.createTemp('nurai_free_prefs_');
      try {
        final file = File('${dir.path}/prefs.json');
        final controller = await AiProviderController.loadFromFile(
          storageFile: file,
        );
        await controller.saveChatGptSession(
          accessToken: 'free_tok_1',
          model: 'gpt-6-luna',
          eligibleModels: const <String>['gpt-6-luna'],
          planTier: ChatGptPlanCapability.freeBasic,
        );
        expect(controller.value.statusSubtitleTr, contains('Ücretsiz Plan'));

        final reloaded = await AiProviderController.loadFromFile(
          storageFile: file,
        );
        expect(
          reloaded.value.chatGptEligibleModels,
          equals(const <String>['gpt-6-luna']),
        );
        expect(
          reloaded.value.chatGptPlanTier,
          equals(ChatGptPlanCapability.freeBasic),
        );
        expect(reloaded.value.chatGptModel, equals('gpt-6-luna'));

        await reloaded.disconnectChatGpt();
        expect(reloaded.value.chatGptModel, isEmpty);
        expect(reloaded.value.chatGptEligibleModels, isEmpty);
        expect(
          reloaded.value.chatGptPlanTier,
          equals(ChatGptPlanCapability.unknown),
        );
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );

  test(
    'SwitchableInferenceEngine steps down on HTTP 429 and caches cooldown for failed higher tier',
    () async {
      final seenModels = <String>[];
      final seenReasoning = <bool>[];

      final mockHttp = MockClient((req) async {
        if (req.url.path == '/v1/models') {
          return http.Response(
            jsonEncode(<String, Object?>{
              'models': <Map<String, Object?>>[
                <String, Object?>{'slug': 'gpt-6.2-sol', 'visibility': 'list'},
                <String, Object?>{'slug': 'gpt-6-luna', 'visibility': 'list'},
              ],
            }),
            200,
          );
        }
        if (req.url.path == '/v1/responses') {
          final body = jsonDecode(req.body) as Map<String, Object?>;
          final model = body['model'] as String;
          seenModels.add(model);
          seenReasoning.add(body.containsKey('reasoning'));
          if (model == 'gpt-6.2-sol') {
            return http.Response(
              jsonEncode(<String, Object?>{
                'error': <String, Object?>{
                  'code': 'usage_limit_reached',
                  'message': 'You have hit your usage limit for this model',
                },
              }),
              429,
            );
          }
          return http.Response(
            'data: {"type":"response.output_text.delta","delta":"{\\"reply\\":\\"stepped_down_ok\\"}"}\n\n',
            200,
            headers: const <String, String>{'content-type': 'text/event-stream'},
          );
        }
        return http.Response('not found', 404);
      });

      final controller = AiProviderController();
      await controller.saveChatGptSession(accessToken: 'tok_stepdown');
      await controller.setModelTier(ChatModelTier.high);
      final router = SwitchableInferenceEngine(
        localEngine: _LocalStubEngine(),
        providerController: controller,
        httpClient: mockHttp,
      );

      // 1. First High call tries gpt-6.2-sol -> HTTP 429 -> retries once with gpt-6-luna (no reasoning)
      final r1 = await router.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'hi',
        maxOutputTokens: 64,
      );
      expect((r1 as Success<String, DomainFailure>).value, contains('stepped_down_ok'));
      expect(seenModels, equals(<String>['gpt-6.2-sol', 'gpt-6-luna']));
      expect(seenReasoning, equals(<bool>[true, false]));

      // 2. Subsequent call skips cooled-down gpt-6.2-sol immediately
      seenModels.clear();
      final r2 = await router.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'hi again',
        maxOutputTokens: 64,
      );
      expect(r2.isSuccess, isTrue);
      expect(seenModels, equals(<String>['gpt-6-luna']));
    },
  );

  test(
    'ChatGPT Free uses hybrid High via NurAI Bulut, auto-falls back on 403/429, and keeps testActiveConnection honest',
    () async {
      final seenHosts = <String>[];
      var blockFreeOpenAi = false;

      final mockHttp = MockClient((req) async {
        seenHosts.add('${req.url.host}${req.url.path}');
        if (req.url.host == 'nurai-ai-proxy.example.run.app') {
          final body = jsonDecode(req.body) as Map<String, Object?>;
          return http.Response(
            jsonEncode(<String, Object?>{
              'text': '{"reply":"proxy_${body['tier']}"}',
              'tier': body['tier'],
            }),
            200,
          );
        }
        if (req.url.host == 'api.openai.com' && req.url.path == '/v1/models') {
          return http.Response(
            jsonEncode(<String, Object?>{
              'models': <Map<String, Object?>>[
                <String, Object?>{'slug': 'gpt-6-luna', 'visibility': 'list'},
              ],
            }),
            200,
          );
        }
        if (req.url.host == 'api.openai.com' && req.url.path == '/v1/responses') {
          final body = jsonDecode(req.body) as Map<String, Object?>;
          expect(body['model'], equals('gpt-6-luna'));
          expect(body.containsKey('reasoning'), isFalse);
          if (blockFreeOpenAi) {
            return http.Response(
              jsonEncode(<String, Object?>{
                'error': <String, Object?>{
                  'code': 'insufficient_quota',
                  'message': 'Free plan limit exceeded',
                },
              }),
              429,
            );
          }
          return http.Response(
            'data: {"type":"response.output_text.delta","delta":"{\\"reply\\":\\"free_chatgpt_ok\\"}"}\n\n',
            200,
            headers: const <String, String>{'content-type': 'text/event-stream'},
          );
        }
        return http.Response('not found', 404);
      });

      final controller = AiProviderController();
      await controller.saveChatGptSession(accessToken: 'tok_free_hybrid');
      final proxy = NurAiCloudProxyInferenceAdapter(
        baseUri: Uri.parse('https://nurai-ai-proxy.example.run.app'),
        appToken: 'proxy-tok',
        tierProvider: () => controller.value.modelTier,
        deviceIdProvider: () async => 'urn:uuid:free-dev',
        client: mockHttp,
      );
      final router = SwitchableInferenceEngine(
        localEngine: _LocalStubEngine(),
        providerController: controller,
        cloudProxyEngine: proxy,
        isLocalReadyProvider: () => false,
        httpClient: mockHttp,
      );

      // 1. Medium -> calls Free ChatGPT gpt-6-luna directly
      await controller.setModelTier(ChatModelTier.medium);
      final rMed = await router.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'hi',
        maxOutputTokens: 64,
      );
      expect((rMed as Success<String, DomainFailure>).value, contains('free_chatgpt_ok'));
      expect(controller.value.chatGptPlanTier, equals(ChatGptPlanCapability.freeBasic));

      // 2. High on Free plan -> routes directly to NurAI Bulut (tier: high)
      await controller.setModelTier(ChatModelTier.high);
      seenHosts.clear();
      final rHigh = await router.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'hi',
        maxOutputTokens: 64,
      );
      expect((rHigh as Success<String, DomainFailure>).value, contains('proxy_high'));
      expect(seenHosts, equals(<String>['nurai-ai-proxy.example.run.app/v1/generate']));

      // 3. Free ChatGPT hits HTTP 429 on Medium -> auto-falls back to NurAI Bulut
      await controller.setModelTier(ChatModelTier.medium);
      blockFreeOpenAi = true;
      seenHosts.clear();
      final rFallback = await router.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'hi',
        maxOutputTokens: 64,
      );
      expect((rFallback as Success<String, DomainFailure>).value, contains('proxy_medium'));
      expect(
        seenHosts,
        equals(<String>[
          'api.openai.com/v1/responses',
          'nurai-ai-proxy.example.run.app/v1/generate',
        ]),
      );

      // 4. testActiveConnection tests ChatGPT directly and reports honest reassuring failure
      final testRes = await router.testActiveConnection();
      expect(testRes.isFailure, isTrue);
      final errMsg =
          (testRes as FailureResult<String, DomainFailure>).failure.message;
      expect(errMsg, contains('NurAI Bulut'));
      expect(errMsg, contains('429'));
    },
  );

  test(
    'Switching ChatGPT accounts invalidates cached /v1/models and updates plan tier',
    () async {
      var modelsCalls = 0;
      final mockHttp = MockClient((req) async {
        if (req.url.path == '/v1/models') {
          modelsCalls++;
          final auth = req.headers['authorization'] ?? '';
          if (auth.contains('tok_plus')) {
            return http.Response(
              jsonEncode(<String, Object?>{
                'models': <Map<String, Object?>>[
                  <String, Object?>{'slug': 'gpt-6.2-sol', 'visibility': 'list'},
                  <String, Object?>{'slug': 'gpt-6-luna', 'visibility': 'list'},
                ],
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode(<String, Object?>{
              'models': <Map<String, Object?>>[
                <String, Object?>{'slug': 'gpt-6-luna', 'visibility': 'list'},
              ],
            }),
            200,
          );
        }
        if (req.url.path == '/v1/responses') {
          final body = jsonDecode(req.body) as Map<String, Object?>;
          return http.Response(
            'data: {"type":"response.output_text.delta","delta":"{\\"model\\":\\"${body['model']}\\"}"}\n\n',
            200,
            headers: const <String, String>{'content-type': 'text/event-stream'},
          );
        }
        return http.Response('not found', 404);
      });

      final controller = AiProviderController();
      final router = SwitchableInferenceEngine(
        localEngine: _LocalStubEngine(),
        providerController: controller,
        httpClient: mockHttp,
      );

      // First login: Plus account
      await controller.saveChatGptSession(accessToken: 'tok_plus');
      await controller.setModelTier(ChatModelTier.high);
      final plusRes = await router.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'hi',
        maxOutputTokens: 64,
      );
      expect((plusRes as Success<String, DomainFailure>).value, contains('gpt-6.2-sol'));
      expect(controller.value.chatGptPlanTier, equals(ChatGptPlanCapability.standard));
      expect(modelsCalls, equals(1));

      // Switch to Free account: must re-fetch /v1/models and downgrade plan tier cleanly
      await controller.saveChatGptSession(accessToken: 'tok_free');
      final freeRes = await router.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'hi',
        maxOutputTokens: 64,
      );
      expect((freeRes as Success<String, DomainFailure>).value, contains('gpt-6-luna'));
      expect(controller.value.chatGptPlanTier, equals(ChatGptPlanCapability.freeBasic));
      expect(modelsCalls, equals(2));
    },
  );

  test(
    'NurAiCloudProxyInferenceAdapter streams /v1/stream SSE deltas and falls back cleanly on 404 to /v1/generate',
    () async {
      final seenPaths = <String>[];
      var simulateOldProxy404 = false;

      final mock = MockClient.streaming((request, bodyStream) async {
        await bodyStream.toBytes();
        seenPaths.add(request.url.path);
        if (request.url.path == '/v1/stream') {
          if (request is http.Request) {
            final bodyMap = jsonDecode(request.body) as Map<String, Object?>;
            expect(bodyMap['responseFormat'], equals('text'));
          }
          if (simulateOldProxy404) {
            return http.StreamedResponse(
              Stream<List<int>>.value(utf8.encode('{"error":"not_found"}')),
              404,
            );
          }
          return http.StreamedResponse(
            Stream<List<int>>.fromIterable(<List<int>>[
              utf8.encode('data: {"delta":"{\\"reply\\":\\"Merhaba "}\n\n'),
              utf8.encode('data: {"delta":"kardeşim\\",\\"abstain\\":false}"}\n\n'),
              utf8.encode('data: {"done":true,"tier":"medium"}\n\n'),
            ]),
            200,
            headers: const <String, String>{'content-type': 'text/event-stream'},
          );
        }
        return http.StreamedResponse(
          Stream<List<int>>.value(
            utf8.encode(
              jsonEncode(<String, Object?>{
                'text': '{"reply":"Fallback cevap","abstain":false}',
                'tier': 'medium',
              }),
            ),
          ),
          200,
          headers: const <String, String>{'content-type': 'application/json'},
        );
      });

      final adapter = NurAiCloudProxyInferenceAdapter(
        baseUri: Uri.parse('https://nurai-ai-proxy.example.run.app'),
        appToken: 'tok-stream',
        tierProvider: () => ChatModelTier.medium,
        deviceIdProvider: () async => 'dev-stream-001',
        client: mock,
      );

      final deltas = <String>[];
      final streamRes = await adapter.generateConversationalJsonStream(
        systemInstruction: 'sys',
        promptPayload: 'hello',
        maxOutputTokens: 256,
        onRawDelta: deltas.add,
      );
      expect(deltas, equals(<String>['{"reply":"Merhaba ', 'kardeşim","abstain":false}']));
      expect(
        (streamRes as Success<String, DomainFailure>).value,
        equals('{"reply":"Merhaba kardeşim","abstain":false}'),
      );

      // Older proxy returning 404 on /v1/stream downgrades transparently to /v1/generate
      simulateOldProxy404 = true;
      final fallbackRes = await adapter.generateConversationalJsonStream(
        systemInstruction: 'sys',
        promptPayload: 'hello',
        maxOutputTokens: 256,
        onRawDelta: (_) {},
      );
      expect(
        (fallbackRes as Success<String, DomainFailure>).value,
        equals('{"reply":"Fallback cevap","abstain":false}'),
      );
      expect(seenPaths, equals(<String>['/v1/stream', '/v1/stream', '/v1/generate']));
    },
  );

  test(
    'OpenAiResponsesInferenceAdapter and SwitchableInferenceEngine stream SSE deltas live with pre-stream 429 fallback',
    () async {
      var failChatGptWith429 = false;
      final mock = MockClient.streaming((request, bodyStream) async {
        await bodyStream.toBytes();
        if (request.url.path == '/v1/models') {
          return http.StreamedResponse(
            Stream<List<int>>.value(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'models': <Map<String, Object?>>[
                    <String, Object?>{'slug': 'gpt-6-luna', 'visibility': 'list'},
                  ],
                }),
              ),
            ),
            200,
          );
        }
        if (request.url.host == 'api.openai.com' &&
            request.url.path == '/v1/responses') {
          if (failChatGptWith429) {
            return http.StreamedResponse(
              Stream<List<int>>.value(
                utf8.encode('{"error":{"message":"rate limit reached"}}'),
              ),
              429,
            );
          }
          return http.StreamedResponse(
            Stream<List<int>>.fromIterable(<List<int>>[
              utf8.encode(
                'data: {"type":"response.output_text.delta","delta":"{\\"reply\\":\\"Canlı "}\n\n',
              ),
              utf8.encode(
                'data: {"type":"response.output_text.delta","delta":"ChatGPT akışı\\",\\"abstain\\":false}"}\n\n',
              ),
              utf8.encode('data: {"type":"response.completed","response":{}}\n\n'),
            ]),
            200,
            headers: const <String, String>{'content-type': 'text/event-stream'},
          );
        }
        if (request.url.path == '/v1/stream') {
          if (request is http.Request) {
            final bodyMap = jsonDecode(request.body) as Map<String, Object?>;
            expect(bodyMap['responseFormat'], equals('text'));
          }
          return http.StreamedResponse(
            Stream<List<int>>.fromIterable(<List<int>>[
              utf8.encode('data: {"delta":"{\\"reply\\":\\"Yedek "}\n\n'),
              utf8.encode('data: {"delta":"NurAI Bulut akışı\\",\\"abstain\\":false}"}\n\n'),
              utf8.encode('data: {"done":true,"tier":"medium"}\n\n'),
            ]),
            200,
            headers: const <String, String>{'content-type': 'text/event-stream'},
          );
        }
        return http.StreamedResponse(Stream<List<int>>.value(utf8.encode('not found')), 404);
      });

      final controller = AiProviderController();
      await controller.saveChatGptSession(accessToken: 'tok_stream_1');
      final proxy = NurAiCloudProxyInferenceAdapter(
        baseUri: Uri.parse('https://nurai-ai-proxy.example.run.app'),
        appToken: 'tok',
        tierProvider: () => controller.value.modelTier,
        deviceIdProvider: () async => 'dev-1',
        client: mock,
      );
      final router = SwitchableInferenceEngine(
        localEngine: _LocalStubEngine(),
        providerController: controller,
        cloudProxyEngine: proxy,
        httpClient: mock,
      );

      final chatDeltas = <String>[];
      final res1 = await router.generateConversationalJsonStream(
        systemInstruction: 'sys',
        promptPayload: 'hi',
        maxOutputTokens: 128,
        onRawDelta: chatDeltas.add,
      );
      expect(chatDeltas.length, equals(2));
      expect((res1 as Success<String, DomainFailure>).value, contains('Canlı ChatGPT akışı'));

      // Pre-stream HTTP 429 on ChatGPT automatically falls back to streaming NurAI Bulut
      failChatGptWith429 = true;
      final fallbackDeltas = <String>[];
      final res2 = await router.generateConversationalJsonStream(
        systemInstruction: 'sys',
        promptPayload: 'hi',
        maxOutputTokens: 128,
        onRawDelta: fallbackDeltas.add,
      );
      expect(fallbackDeltas.length, equals(2));
      expect((res2 as Success<String, DomainFailure>).value, contains('Yedek NurAI Bulut akışı'));
    },
  );

  test(
    'GeminiApiInferenceAdapter sends thinkingConfig + headroom, skips unary/streaming thought parts, retries thinking errors, and runs multi-hop tier fallbacks',
    () async {
      final seenRequests = <({String path, Map<String, Object?> body})>[];
      var failHighPrimary404 = false;
      var failHighSecond429 = false;
      var rejectThinkingParamOnce = false;

      final mock = MockClient.streaming((request, bodyStream) async {
        final rawBody = utf8.decode(await bodyStream.toBytes());
        final decoded = jsonDecode(rawBody) as Map<String, Object?>;
        seenRequests.add((path: request.url.path, body: decoded));

        final genCfg = decoded['generationConfig'] as Map<String, Object?>?;
        if (rejectThinkingParamOnce && genCfg?.containsKey('thinkingConfig') == true) {
          rejectThinkingParamOnce = false;
          return http.StreamedResponse(
            Stream<List<int>>.value(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'error': <String, Object?>{
                    'code': 400,
                    'status': 'INVALID_ARGUMENT',
                    'message': 'thinkingConfig.thinkingLevel is not supported',
                  },
                }),
              ),
            ),
            400,
          );
        }

        if (failHighPrimary404 && request.url.path.contains('gemini-4-helium')) {
          return http.StreamedResponse(
            Stream<List<int>>.value(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'error': <String, Object?>{
                    'code': 404,
                    'status': 'NOT_FOUND',
                    'message': 'models/gemini-4-helium is not found',
                  },
                }),
              ),
            ),
            404,
          );
        }
        if (failHighSecond429 && request.url.path.contains('gemini-3-flash-preview')) {
          return http.StreamedResponse(
            Stream<List<int>>.value(
              utf8.encode(
                jsonEncode(<String, Object?>{
                  'error': <String, Object?>{
                    'code': 429,
                    'status': 'RESOURCE_EXHAUSTED',
                    'message': 'Quota exceeded for gemini-3-flash-preview',
                  },
                }),
              ),
            ),
            429,
          );
        }

        if (request.url.path.endsWith(':streamGenerateContent')) {
          return http.StreamedResponse(
            Stream<List<int>>.fromIterable(<List<int>>[
              utf8.encode(
                'data: {"candidates":[{"content":{"parts":[{"thought":true,"text":"gizli dusunce"}]}}]}\n\n',
              ),
              utf8.encode(
                'data: {"candidates":[{"content":{"parts":[{"text":"Canlı Gemini "}]}}]}\n\n',
              ),
              utf8.encode(
                'data: {"candidates":[{"content":{"parts":[{"text":"cevabı"}]}}]}\n\n',
              ),
            ]),
            200,
            headers: const <String, String>{'content-type': 'text/event-stream'},
          );
        }

        return http.StreamedResponse(
          Stream<List<int>>.value(
            utf8.encode(
              jsonEncode(<String, Object?>{
                'candidates': <Map<String, Object?>>[
                  <String, Object?>{
                    'content': <String, Object?>{
                      'parts': <Map<String, Object?>>[
                        <String, Object?>{'thought': true, 'text': 'internal reasoning'},
                        <String, Object?>{'text': '{"ok":true,'},
                        <String, Object?>{'text': '"message":"Bağlantı başarılı"}'},
                      ],
                    },
                  },
                ],
              }),
            ),
          ),
          200,
          headers: const <String, String>{'content-type': 'application/json'},
        );
      });

      final controller = AiProviderController();
      await controller.saveByokConfig(vendor: ByokVendor.gemini, apiKey: 'AIza-live-key');
      await controller.setModelTier(ChatModelTier.medium);
      final router = SwitchableInferenceEngine(
        localEngine: _LocalStubEngine(),
        providerController: controller,
        httpClient: mock,
      );

      // 1. Medium unary test sends thinkingLevel=minimal and skips thought parts
      final unaryRes = await router.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'test',
        maxOutputTokens: 128,
      );
      expect(
        (unaryRes as Success<String, DomainFailure>).value,
        equals('{"ok":true,"message":"Bağlantı başarılı"}'),
      );
      expect(seenRequests.last.path, contains('gemini-3-flash-preview:generateContent'));
      final mediumGenCfg =
          seenRequests.last.body['generationConfig'] as Map<String, Object?>;
      expect(
        mediumGenCfg['thinkingConfig'],
        equals(<String, Object?>{'thinkingLevel': 'minimal'}),
      );

      // 2. High streaming sends thinkingLevel=low + 768 headroom, falls back across 404 -> 429 -> 200
      await controller.setModelTier(ChatModelTier.high);
      failHighPrimary404 = true;
      failHighSecond429 = true;
      seenRequests.clear();
      final deltas = <String>[];
      final streamRes = await router.generateConversationalJsonStream(
        systemInstruction: 'sys',
        promptPayload: 'soru',
        maxOutputTokens: 1000,
        onRawDelta: deltas.add,
      );
      expect((streamRes as Success<String, DomainFailure>).value, equals('Canlı Gemini cevabı'));
      expect(deltas, equals(<String>['Canlı Gemini ', 'cevabı']));
      expect(seenRequests.length, equals(3));
      expect(seenRequests[0].path, contains('gemini-4-helium:streamGenerateContent'));
      expect(
        (seenRequests[0].body['generationConfig'] as Map<String, Object?>)['maxOutputTokens'],
        equals(1768),
      );
      expect(seenRequests[1].path, contains('gemini-3-flash-preview:streamGenerateContent'));
      expect(seenRequests[2].path, contains('gemini-3.5-flash-lite:streamGenerateContent'));

      // 3. HTTP 400 rejecting thinkingConfig retries once without thinkingConfig on the same model
      failHighPrimary404 = false;
      failHighSecond429 = false;
      rejectThinkingParamOnce = true;
      seenRequests.clear();
      final retryRes = await router.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'test',
        maxOutputTokens: 128,
      );
      expect(retryRes.isSuccess, isTrue);
      expect(seenRequests.length, equals(2));
      expect(
        (seenRequests[0].body['generationConfig'] as Map<String, Object?>)
            .containsKey('thinkingConfig'),
        isTrue,
      );
      expect(
        (seenRequests[1].body['generationConfig'] as Map<String, Object?>)
            .containsKey('thinkingConfig'),
        isFalse,
      );
    },
  );

  test(
    'GeminiApiInferenceAdapter parses integer error.code, fails fast on invalid key, and SwitchableInferenceEngine clears lastFailureMessage on config change',
    () async {
      var callCount = 0;
      final mock = MockClient((req) async {
        callCount++;
        return http.Response(
          jsonEncode(<String, Object?>{
            'error': <String, Object?>{
              'code': 400,
              'status': 'INVALID_ARGUMENT',
              'message': 'API key not valid. Please pass a valid API key.',
            },
          }),
          400,
        );
      });

      final controller = AiProviderController();
      await controller.saveByokConfig(vendor: ByokVendor.gemini, apiKey: 'AIza-bad');
      final router = SwitchableInferenceEngine(
        localEngine: _LocalStubEngine(),
        providerController: controller,
        httpClient: mock,
      );

      final res = await router.generateConversationalJson(
        systemInstruction: 'sys',
        promptPayload: 'hi',
        maxOutputTokens: 128,
      );
      expect(res.isFailure, isTrue);
      // Invalid API key must fail fast without cycling through fallback models
      expect(callCount, equals(1));
      final errMsg = (res as FailureResult<String, DomainFailure>).failure.message;
      expect(errMsg, contains('INVALID_ARGUMENT'));
      expect(errMsg, contains('API key not valid'));
      expect(router.lastFailureMessage, equals(errMsg));

      // Updating provider config immediately clears stale failure message
      await controller.saveByokConfig(vendor: ByokVendor.gemini, apiKey: 'AIza-fixed');
      expect(router.lastFailureMessage, isNull);
    },
  );

  test('AiProviderController persists Gemini BYOK config cleanly without leftover .tmp file', () async {
    final dir = await Directory.systemTemp.createTemp('nurai_byok_persist_');
    try {
      final file = File('${dir.path}/ai_provider_prefs.json');
      final controller = await AiProviderController.loadFromFile(storageFile: file);
      await controller.saveByokConfig(
        vendor: ByokVendor.gemini,
        apiKey: 'AIza-persisted-123',
        model: '',
        switchToByok: true,
      );

      expect(file.existsSync(), isTrue);
      expect(File('${file.path}.tmp').existsSync(), isFalse);

      final reloaded = await AiProviderController.loadFromFile(storageFile: file);
      expect(reloaded.value.mode, equals(AiProviderMode.byokApiKey));
      expect(reloaded.value.byokVendor, equals(ByokVendor.gemini));
      expect(reloaded.value.byokApiKey, equals('AIza-persisted-123'));
      expect(reloaded.value.isUsingAutoByokModel, isTrue);
      expect(reloaded.value.effectiveByokModel, equals('gemini-3-flash-preview'));
    } finally {
      await dir.delete(recursive: true);
    }
  });
}
