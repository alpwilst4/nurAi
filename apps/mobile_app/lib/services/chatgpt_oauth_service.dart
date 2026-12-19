import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'ai_provider_config.dart';

final class PkceChallengeBundle {
  const PkceChallengeBundle({
    required this.codeVerifier,
    required this.codeChallenge,
    required this.state,
    required this.nonce,
  });

  final String codeVerifier;
  final String codeChallenge;
  final String state;
  final String nonce;
}

final class ChatGptModelCatalogResult {
  const ChatGptModelCatalogResult({
    required this.slugs,
    this.statusCode,
    this.networkFailed = false,
  });

  final List<String> slugs;
  final int? statusCode;
  final bool networkFailed;

  bool get isConfirmedRestrictedOrEmpty =>
      !networkFailed &&
      (statusCode == 403 ||
          statusCode == 404 ||
          (statusCode == 200 && slugs.isEmpty));
}

final class ChatGptOAuthSession {
  const ChatGptOAuthSession({
    required this.accessToken,
    this.refreshToken = '',
    this.issuedClientId = '',
    this.expiresAtUtc,
    this.accountLabel = '',
    this.defaultModelSlug = '',
    this.eligibleModels = const <String>[],
    this.planCapability = ChatGptPlanCapability.unknown,
  });

  final String accessToken;
  final String refreshToken;
  final String issuedClientId;
  final DateTime? expiresAtUtc;
  final String accountLabel;
  final String defaultModelSlug;
  final List<String> eligibleModels;
  final ChatGptPlanCapability planCapability;
}

/// Official OpenAI "Sign in with ChatGPT" OAuth 2.0 + PKCE (S256) client supporting
/// zero-config local dynamic registration (`client_id=dynamic_agent_client`).
/// Never asks for raw passwords or browser session cookies; tokens stay strictly local.
final class ChatGptOAuthService {
  ChatGptOAuthService({
    http.Client? client,
    this.authorizationEndpoint =
        'https://auth.openai.com/api/accounts/authorize',
    this.tokenEndpoint = 'https://auth.openai.com/api/accounts/oauth/token',
    this.modelsEndpoint = 'https://api.openai.com/v1/models',
    this.resource = 'https://api.openai.com/v1',
    this.scope =
        'openid profile email offline_access resource.invoke chatgpt.tokens.use.direct',
    this.agentNameHint = 'NurAI',
    MethodChannel platformChannel =
        const MethodChannel('com.nurai/device_runtime'),
  })  : _client = client ?? http.Client(),
        _platformChannel = platformChannel;

  static const String dynamicBootstrapClientId = 'dynamic_agent_client';

  final http.Client _client;
  final String authorizationEndpoint;
  final String tokenEndpoint;
  final String modelsEndpoint;
  final String resource;
  final String scope;
  final String agentNameHint;
  final MethodChannel _platformChannel;

  HttpServer? _activeCallbackServer;
  Completer<Result<_CallbackPayload, DomainFailure>>? _activeCompleter;

  static const CitationIntegrityVerifier _sha256 = CitationIntegrityVerifier();

  /// Generates RFC 7636 S256 PKCE verifier/challenge + anti-CSRF state & OIDC nonce.
  static PkceChallengeBundle generatePkceBundle({Random? random}) {
    final rng = random ?? Random.secure();
    String randomToken(int byteLen) {
      final bytes = List<int>.generate(byteLen, (_) => rng.nextInt(256));
      return base64Url.encode(bytes).replaceAll('=', '');
    }

    final verifier = randomToken(48);
    final challenge = computeS256Challenge(verifier);
    return PkceChallengeBundle(
      codeVerifier: verifier,
      codeChallenge: challenge,
      state: randomToken(24),
      nonce: randomToken(24),
    );
  }

  static String computeS256Challenge(String codeVerifier) {
    final hex = _sha256.computeUtf8Sha256(codeVerifier).value;
    final bytes = <int>[];
    for (var i = 0; i < hex.length; i += 2) {
      bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
    }
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// Builds the official OpenAI authorization URI.
  /// When [savedClientId] is empty, uses OpenAI's zero-config local dynamic registration
  /// (`client_id=dynamic_agent_client`, `agent_name_hint`, `ext_agent_host_id`).
  Uri buildAuthorizationUri({
    required Uri redirectUri,
    required PkceChallengeBundle pkce,
    required String extAgentHostId,
    String savedClientId = '',
  }) {
    final cleanSaved = savedClientId.trim();
    final useDynamicBootstrap =
        cleanSaved.isEmpty || cleanSaved == dynamicBootstrapClientId;

    final params = <String, String>{
      'response_type': 'code',
      'client_id': useDynamicBootstrap ? dynamicBootstrapClientId : cleanSaved,
      'redirect_uri': redirectUri.toString(),
      'scope': scope,
      if (resource.trim().isNotEmpty) 'resource': resource.trim(),
      'code_challenge': pkce.codeChallenge,
      'code_challenge_method': 'S256',
      'state': pkce.state,
      'nonce': pkce.nonce,
      if (extAgentHostId.trim().isNotEmpty)
        'ext_agent_host_id': extAgentHostId.trim(),
      if (useDynamicBootstrap) 'agent_name_hint': agentNameHint,
    };

    return Uri.parse(authorizationEndpoint).replace(queryParameters: params);
  }

  /// Cancels any currently waiting interactive browser login cleanly.
  Future<void> cancelPendingSignIn() async {
    final completer = _activeCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete(
        const FailureResult<_CallbackPayload, DomainFailure>(
          InferenceUnavailableFailure('ChatGPT girişi iptal edildi.'),
        ),
      );
    }
    await _activeCallbackServer?.close(force: true);
    _activeCallbackServer = null;
    await _closeAuthBrowser();
  }

  /// End-to-end 1-tap sign-in helper shared by Chat (`GuidancePage`) and `SettingsPage`.
  Future<Result<ChatGptOAuthSession, DomainFailure>> connectWithController({
    required AiProviderController controller,
    String customClientId = '',
    Duration timeout = const Duration(minutes: 3),
    Future<void> Function(Uri authUri)? browserLauncher,
  }) async {
    final trimmedCustom = customClientId.trim();
    if (trimmedCustom.isNotEmpty) {
      await controller.setOpenAiOAuthClientId(trimmedCustom);
    }
    final hostId = await controller.ensureExtAgentHostId();
    final savedClientId = trimmedCustom.isNotEmpty
        ? trimmedCustom
        : controller.value.effectiveChatGptClientId;

    final res = await signInInteractive(
      extAgentHostId: hostId,
      savedClientId: savedClientId,
      timeout: timeout,
      browserLauncher: browserLauncher,
    );

    return res.fold(
      onSuccess: (session) async {
        await controller.saveChatGptSession(
          accessToken: session.accessToken,
          refreshToken: session.refreshToken,
          issuedClientId: session.issuedClientId,
          expiresAtUtc: session.expiresAtUtc,
          accountLabel: session.accountLabel,
          model: session.defaultModelSlug.isNotEmpty
              ? session.defaultModelSlug
              : null,
          eligibleModels: session.eligibleModels,
          planTier: session.planCapability,
          switchToChatGpt: true,
        );
        return Success<ChatGptOAuthSession, DomainFailure>(session);
      },
      onFailure: (failure) async {
        if (failure.message.contains('invalid_client')) {
          await controller.clearIssuedChatGptClientId();
        }
        return FailureResult<ChatGptOAuthSession, DomainFailure>(failure);
      },
    );
  }

  /// Automatically opens the user's system browser straight to the official ChatGPT
  /// sign-in & consent page, captures the loopback callback (including dynamically issued
  /// `client_id`), and exchanges the PKCE code for access + refresh tokens.
  Future<Result<ChatGptOAuthSession, DomainFailure>> signInInteractive({
    required String extAgentHostId,
    String savedClientId = '',
    Duration timeout = const Duration(minutes: 3),
    Future<void> Function(Uri authUri)? browserLauncher,
  }) async {
    await cancelPendingSignIn();

    HttpServer? server;
    try {
      // Prefer OpenAI's standard local SIWC port 1455, falling back to an ephemeral loopback port.
      try {
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 1455);
      } catch (_) {
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      }
      _activeCallbackServer = server;

      final redirectUri =
          Uri.parse('http://127.0.0.1:${server.port}/auth/callback');
      final pkce = generatePkceBundle();
      final authUri = buildAuthorizationUri(
        redirectUri: redirectUri,
        pkce: pkce,
        extAgentHostId: extAgentHostId,
        savedClientId: savedClientId,
      );

      final completer = Completer<Result<_CallbackPayload, DomainFailure>>();
      _activeCompleter = completer;

      var attachedNativeDismissHandler = false;
      try {
        _platformChannel.setMethodCallHandler((MethodCall call) async {
          if (call.method == 'authBrowserDismissed' && !completer.isCompleted) {
            completer.complete(
              const FailureResult<_CallbackPayload, DomainFailure>(
                InferenceUnavailableFailure('ChatGPT giriş penceresi kapatıldı.'),
              ),
            );
          }
          return null;
        });
        attachedNativeDismissHandler = true;
      } catch (_) {
        // Pure Dart VM tests without Flutter ServicesBinding.
      }

      final sub = server.listen((HttpRequest req) async {
        if (req.uri.path != '/auth/callback' &&
            req.uri.path != '/oauth/callback') {
          req.response
            ..statusCode = HttpStatus.notFound
            ..write('Not found');
          await req.response.close();
          return;
        }
        final error = req.uri.queryParameters['error'];
        final errorDesc = req.uri.queryParameters['error_description'];
        final state = req.uri.queryParameters['state'];
        final code = req.uri.queryParameters['code'];
        final returnedClientId =
            (req.uri.queryParameters['client_id'] ?? '').trim();

        req.response.headers.contentType = ContentType.html;
        if (error != null) {
          req.response.write(
            _buildCallbackHtml(
              title: 'Bağlantı iptal edildi',
              body: 'Bu pencereyi kapatıp NurAI uygulamasına dönebilirsin.',
            ),
          );
          await req.response.close();
          if (!completer.isCompleted) {
            completer.complete(
              FailureResult<_CallbackPayload, DomainFailure>(
                InferenceUnavailableFailure(
                  errorDesc != null && errorDesc.isNotEmpty
                      ? 'ChatGPT girişi tamamlanmadı: $errorDesc'
                      : 'ChatGPT girişi tamamlanmadı: $error',
                ),
              ),
            );
          }
          return;
        }

        if (state != pkce.state || code == null || code.isEmpty) {
          req.response.write(
            _buildCallbackHtml(
              title: 'Güvenlik doğrulaması eşleşmedi',
              body: 'Lütfen NurAI içinden tekrar dene.',
            ),
          );
          await req.response.close();
          if (!completer.isCompleted) {
            completer.complete(
              const FailureResult<_CallbackPayload, DomainFailure>(
                InferenceUnavailableFailure('OAuth state doğrulaması eşleşmedi.'),
              ),
            );
          }
          return;
        }

        req.response.write(
          _buildCallbackHtml(
            title: 'ChatGPT bağlantısı hazır!',
            body: 'NurAI uygulamasına dönülüyor...',
          ),
        );
        await req.response.close();
        if (!completer.isCompleted) {
          completer.complete(
            Success<_CallbackPayload, DomainFailure>(
              _CallbackPayload(
                code: code,
                issuedClientId: returnedClientId,
              ),
            ),
          );
        }
      });

      try {
        await (browserLauncher ?? _openAuthBrowser)(authUri);
        final callbackRes = await completer.future.timeout(
          timeout,
          onTimeout: () => const FailureResult<_CallbackPayload, DomainFailure>(
            InferenceUnavailableFailure(
              'Tarayıcı girişi zaman aşımına uğradı. Lütfen tekrar dene.',
            ),
          ),
        );
        if (browserLauncher == null) {
          await _closeAuthBrowser();
        }
        if (callbackRes
            case FailureResult<_CallbackPayload, DomainFailure>(
              :final failure
            )) {
          return FailureResult<ChatGptOAuthSession, DomainFailure>(failure);
        }
        final payload =
            (callbackRes as Success<_CallbackPayload, DomainFailure>).value;
        final exchangeClientId = payload.issuedClientId.isNotEmpty
            ? payload.issuedClientId
            : savedClientId.trim();

        if (exchangeClientId.isEmpty ||
            exchangeClientId == dynamicBootstrapClientId) {
          return const FailureResult<ChatGptOAuthSession, DomainFailure>(
            InferenceUnavailableFailure(
              'OpenAI geri dönüşünde geçerli bir client_id alınamadı.',
            ),
          );
        }

        final tokenResult = await exchangeCodeForTokens(
          clientId: exchangeClientId,
          redirectUri: redirectUri,
          code: payload.code,
          codeVerifier: pkce.codeVerifier,
        );
        if (tokenResult case Success<ChatGptOAuthSession, DomainFailure>(:final value)) {
          final catalog = await fetchEligibleModelCatalog(value.accessToken);
          final plan = AiProviderSettings.detectChatGptPlanCapability(
            catalog.slugs,
            confirmedEmptyOrRestricted: catalog.isConfirmedRestrictedOrEmpty,
          );
          final defaultSlug = catalog.slugs.isNotEmpty
              ? AiProviderSettings.selectChatGptSlugForTier(
                  catalog.slugs,
                  ChatModelTier.medium,
                )
              : '';
          return Success<ChatGptOAuthSession, DomainFailure>(
            ChatGptOAuthSession(
              accessToken: value.accessToken,
              refreshToken: value.refreshToken,
              issuedClientId: value.issuedClientId,
              expiresAtUtc: value.expiresAtUtc,
              accountLabel: value.accountLabel,
              defaultModelSlug: defaultSlug,
              eligibleModels: catalog.slugs,
              planCapability: plan,
            ),
          );
        }
        return tokenResult;
      } finally {
        if (attachedNativeDismissHandler) {
          try {
            _platformChannel.setMethodCallHandler(null);
          } catch (_) {}
        }
        await sub.cancel();
        if (browserLauncher == null) {
          await _closeAuthBrowser();
        }
      }
    } catch (e) {
      return FailureResult<ChatGptOAuthSession, DomainFailure>(
        InferenceUnavailableFailure('ChatGPT penceresi açılamadı: $e'),
      );
    } finally {
      _activeCompleter = null;
      _activeCallbackServer = null;
      await server?.close(force: true);
    }
  }

  Future<Result<ChatGptOAuthSession, DomainFailure>> exchangeCodeForTokens({
    required String clientId,
    required Uri redirectUri,
    required String code,
    required String codeVerifier,
  }) async {
    try {
      final resp = await _client
          .post(
            Uri.parse(tokenEndpoint),
            headers: const <String, String>{
              'content-type': 'application/x-www-form-urlencoded',
              'accept': 'application/json',
            },
            body: <String, String>{
              'grant_type': 'authorization_code',
              'client_id': clientId.trim(),
              'code': code,
              'redirect_uri': redirectUri.toString(),
              'code_verifier': codeVerifier,
              if (resource.trim().isNotEmpty) 'resource': resource.trim(),
            },
          )
          .timeout(const Duration(seconds: 20));

      return _parseTokenResponse(resp, issuedClientId: clientId.trim());
    } catch (e) {
      return FailureResult<ChatGptOAuthSession, DomainFailure>(
        InferenceUnavailableFailure('OAuth token değişimi başarısız: $e'),
      );
    }
  }

  Future<Result<ChatGptOAuthSession, DomainFailure>> refreshAccessToken({
    required String clientId,
    required String refreshToken,
  }) async {
    try {
      final resp = await _client
          .post(
            Uri.parse(tokenEndpoint),
            headers: const <String, String>{
              'content-type': 'application/x-www-form-urlencoded',
              'accept': 'application/json',
            },
            body: <String, String>{
              'grant_type': 'refresh_token',
              'client_id': clientId.trim(),
              'refresh_token': refreshToken.trim(),
              if (resource.trim().isNotEmpty) 'resource': resource.trim(),
            },
          )
          .timeout(const Duration(seconds: 20));

      return _parseTokenResponse(
        resp,
        issuedClientId: clientId.trim(),
        fallbackRefreshToken: refreshToken,
      );
    } catch (e) {
      return FailureResult<ChatGptOAuthSession, DomainFailure>(
        InferenceUnavailableFailure('OAuth token yenileme başarısız: $e'),
      );
    }
  }

  /// Queries OpenAI's Sign in with ChatGPT model catalog (`GET /v1/models`) and
  /// returns server-ordered visible model slugs plus HTTP status metadata.
  Future<ChatGptModelCatalogResult> fetchEligibleModelCatalog(
    String accessToken,
  ) async {
    final cleanToken = accessToken.trim();
    if (cleanToken.isEmpty) {
      return const ChatGptModelCatalogResult(slugs: <String>[]);
    }
    try {
      final resp = await _client.get(
        Uri.parse(modelsEndpoint),
        headers: <String, String>{
          'authorization': 'Bearer $cleanToken',
          'accept': 'application/json',
        },
      ).timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200) {
        return ChatGptModelCatalogResult(
          slugs: const <String>[],
          statusCode: resp.statusCode,
        );
      }
      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is! Map<String, Object?>) {
        return ChatGptModelCatalogResult(
          slugs: const <String>[],
          statusCode: resp.statusCode,
        );
      }

      final modelsList = decoded['models'];
      if (modelsList is List<Object?>) {
        final visible = <String>[];
        final fallback = <String>[];
        for (final entry in modelsList) {
          if (entry is! Map<String, Object?>) continue;
          final slug = (entry['slug'] as String?)?.trim() ?? '';
          if (slug.isEmpty) continue;
          fallback.add(slug);
          if (entry['visibility'] == 'list') {
            visible.add(slug);
          }
        }
        return ChatGptModelCatalogResult(
          slugs: visible.isNotEmpty ? visible : fallback,
          statusCode: resp.statusCode,
        );
      }

      final dataList = decoded['data'];
      if (dataList is List<Object?>) {
        final ids = dataList
            .whereType<Map<String, Object?>>()
            .map((e) => (e['id'] as String?)?.trim() ?? '')
            .where((id) => id.isNotEmpty)
            .toList(growable: false);
        return ChatGptModelCatalogResult(
          slugs: ids,
          statusCode: resp.statusCode,
        );
      }
      return ChatGptModelCatalogResult(
        slugs: const <String>[],
        statusCode: resp.statusCode,
      );
    } catch (_) {
      return const ChatGptModelCatalogResult(
        slugs: <String>[],
        networkFailed: true,
      );
    }
  }

  /// Queries OpenAI's Sign in with ChatGPT model catalog (`GET /v1/models`) and
  /// returns server-ordered visible model slugs eligible for the user's plan.
  Future<List<String>> fetchEligibleModels(String accessToken) async {
    return (await fetchEligibleModelCatalog(accessToken)).slugs;
  }

  Result<ChatGptOAuthSession, DomainFailure> _parseTokenResponse(
    http.Response resp, {
    required String issuedClientId,
    String fallbackRefreshToken = '',
  }) {
    if (resp.statusCode != 200) {
      final detail = _extractOAuthErrorDetail(resp.bodyBytes);
      return FailureResult<ChatGptOAuthSession, DomainFailure>(
        InferenceUnavailableFailure(
          detail.isNotEmpty
              ? 'OpenAI OAuth HTTP ${resp.statusCode} döndürdü: $detail'
              : 'OpenAI OAuth HTTP ${resp.statusCode} döndürdü.',
        ),
      );
    }
    try {
      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      if (decoded is! Map<String, Object?>) {
        return const FailureResult<ChatGptOAuthSession, DomainFailure>(
          InferenceUnavailableFailure('OpenAI OAuth yanıtı geçersiz JSON.'),
        );
      }
      final accessToken = (decoded['access_token'] as String?)?.trim() ?? '';
      if (accessToken.isEmpty) {
        return const FailureResult<ChatGptOAuthSession, DomainFailure>(
          InferenceUnavailableFailure('OpenAI OAuth access_token boş.'),
        );
      }
      final refreshToken =
          (decoded['refresh_token'] as String?)?.trim() ?? fallbackRefreshToken;
      final expiresIn = (decoded['expires_in'] as num?)?.toInt();
      final expiresAtUtc = expiresIn == null
          ? null
          : DateTime.now().toUtc().add(Duration(seconds: expiresIn));
      final label = _extractJwtLabel(decoded['id_token'] as String?);
      return Success<ChatGptOAuthSession, DomainFailure>(
        ChatGptOAuthSession(
          accessToken: accessToken,
          refreshToken: refreshToken,
          issuedClientId: issuedClientId,
          expiresAtUtc: expiresAtUtc,
          accountLabel: label,
        ),
      );
    } catch (e) {
      return FailureResult<ChatGptOAuthSession, DomainFailure>(
        InferenceUnavailableFailure('OpenAI OAuth yanıtı ayrıştırılamadı: $e'),
      );
    }
  }

  static String _extractOAuthErrorDetail(List<int> bodyBytes) {
    try {
      final raw = utf8.decode(bodyBytes, allowMalformed: true).trim();
      if (raw.isEmpty) return '';
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, Object?>) {
        final err = decoded['error'];
        final desc = decoded['error_description'];
        if (err is String && err.trim().isNotEmpty) {
          if (desc is String && desc.trim().isNotEmpty) {
            return '${err.trim()} (${desc.trim()})';
          }
          return err.trim();
        }
        if (err is Map<String, Object?>) {
          final code = (err['code'] as String?)?.trim() ?? '';
          final msg = (err['message'] as String?)?.trim() ?? '';
          return <String>[code, msg]
              .where((s) => s.isNotEmpty)
              .join(': ');
        }
      }
    } catch (_) {}
    return '';
  }

  static String _extractJwtLabel(String? idToken) {
    if (idToken == null || idToken.isEmpty) return '';
    try {
      final parts = idToken.split('.');
      if (parts.length < 2) return '';
      final normalized = base64Url.normalize(parts[1]);
      final payload = jsonDecode(utf8.decode(base64Url.decode(normalized)));
      if (payload is Map<String, Object?>) {
        final email = payload['email'] as String?;
        final name = payload['name'] as String?;
        return (email ?? name ?? '').trim();
      }
    } catch (_) {}
    return '';
  }

  static String _buildCallbackHtml({
    required String title,
    required String body,
  }) {
    return '<!doctype html><html><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width,initial-scale=1">'
        '<style>'
        'body{font-family:-apple-system,BlinkMacSystemFont,sans-serif;margin:0;padding:32px 20px;'
        'background:#faf7f2;color:#1a262b;display:flex;justify-content:center}'
        '.card{max-width:440px;width:100%;background:#fff;border-radius:16px;padding:24px;'
        'border:1px solid #ddd5c7}'
        'h2{margin:0 0 8px;color:#0f5c52;font-size:20px}p{margin:0;line-height:1.5}'
        '@media(prefers-color-scheme:dark){body{background:#0f171d;color:#f0ece3}'
        '.card{background:#16242d;border-color:#283a46}h2{color:#6dd5c9}}'
        '</style></head><body><div class="card"><h2>$title</h2><p>$body</p></div></body></html>';
  }

  Future<void> _openAuthBrowser(Uri uri) async {
    // 1. Prefer native in-app mobile auth sheet (iOS SFSafariViewController / Android Custom Tab)
    // so the app stays active in foreground and the local loopback callback never freezes.
    for (final method in const <String>['openAuthBrowser', 'openExternalUrl']) {
      try {
        final opened = await _platformChannel.invokeMethod<bool>(
          method,
          <String, Object?>{'url': uri.toString()},
        );
        if (opened == true) return;
      } on MissingPluginException {
        // Try next channel method or OS process launcher.
      } on PlatformException {
        // Try next channel method or OS process launcher.
      }
    }

    if (Platform.isMacOS) {
      await Process.start('open', <String>[uri.toString()]);
    } else if (Platform.isLinux) {
      await Process.start('xdg-open', <String>[uri.toString()]);
    } else if (Platform.isWindows) {
      await Process.start('cmd', <String>['/c', 'start', '', uri.toString()]);
    } else {
      throw UnsupportedError(
        'Bu platformda uygulama içi OAuth tarayıcı penceresi desteklenmiyor.',
      );
    }
  }

  Future<void> _closeAuthBrowser() async {
    try {
      await _platformChannel.invokeMethod<bool>('closeAuthBrowser');
    } catch (_) {
      // Best-effort dismiss on platforms that present an in-app auth sheet.
    }
  }
}

final class _CallbackPayload {
  const _CallbackPayload({
    required this.code,
    required this.issuedClientId,
  });

  final String code;
  final String issuedClientId;
}
