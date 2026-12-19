import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:core_domain/core_domain.dart';
import 'package:corpus_domain/corpus_domain.dart';
import 'package:http/http.dart' as http;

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

final class ChatGptOAuthSession {
  const ChatGptOAuthSession({
    required this.accessToken,
    this.refreshToken = '',
    this.expiresAtUtc,
    this.accountLabel = '',
  });

  final String accessToken;
  final String refreshToken;
  final DateTime? expiresAtUtc;
  final String accountLabel;
}

/// Official OpenAI "Sign in with ChatGPT" OAuth 2.0 + PKCE (S256) client.
/// Never asks for raw passwords or browser session cookies; tokens stay strictly local.
final class ChatGptOAuthService {
  ChatGptOAuthService({
    http.Client? client,
    this.authorizationEndpoint =
        'https://auth.openai.com/api/accounts/authorize',
    this.tokenEndpoint = 'https://auth.openai.com/api/accounts/oauth/token',
    this.resourceTarget = 'https://api.openai.com/v1',
    this.scope = 'openid profile chatgpt.tokens.use.direct',
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final String authorizationEndpoint;
  final String tokenEndpoint;
  final String resourceTarget;
  final String scope;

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

  Uri buildAuthorizationUri({
    required String clientId,
    required Uri redirectUri,
    required PkceChallengeBundle pkce,
  }) {
    return Uri.parse(authorizationEndpoint).replace(
      queryParameters: <String, String>{
        'response_type': 'code',
        'client_id': clientId.trim(),
        'redirect_uri': redirectUri.toString(),
        'scope': scope,
        'resource': resourceTarget,
        'code_challenge': pkce.codeChallenge,
        'code_challenge_method': 'S256',
        'state': pkce.state,
        'nonce': pkce.nonce,
      },
    );
  }

  /// Launches the user's system browser for official Sign in with ChatGPT OAuth PKCE
  /// using an ephemeral loopback callback listener on `127.0.0.1`.
  Future<Result<ChatGptOAuthSession, DomainFailure>> signInInteractive({
    required String clientId,
    Duration timeout = const Duration(minutes: 3),
    Future<void> Function(Uri authUri)? browserLauncher,
  }) async {
    final cleanClientId = clientId.trim();
    if (cleanClientId.isEmpty) {
      return const FailureResult<ChatGptOAuthSession, DomainFailure>(
        InferenceUnavailableFailure(
          'OpenAI OAuth Client ID tanımlı değil. Ayarlar içinden Client ID girebilir '
          'veya hemen Kendi Anahtarım / Cihaz İçi Mod ile devam edebilirsin.',
        ),
      );
    }

    HttpServer? server;
    try {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final redirectUri =
          Uri.parse('http://127.0.0.1:${server.port}/oauth/callback');
      final pkce = generatePkceBundle();
      final authUri = buildAuthorizationUri(
        clientId: cleanClientId,
        redirectUri: redirectUri,
        pkce: pkce,
      );

      final codeCompleter = Completer<Result<String, DomainFailure>>();
      final sub = server.listen((HttpRequest req) async {
        if (req.uri.path != '/oauth/callback') {
          req.response
            ..statusCode = HttpStatus.notFound
            ..write('Not found');
          await req.response.close();
          return;
        }
        final error = req.uri.queryParameters['error'];
        final state = req.uri.queryParameters['state'];
        final code = req.uri.queryParameters['code'];

        req.response.headers.contentType = ContentType.html;
        if (error != null) {
          req.response.write(
            '<html><body style="font-family:sans-serif;padding:32px">'
            '<h2>Bağlantı iptal edildi</h2><p>Bu pencereyi kapatıp NurAI uygulamasına dönebilirsin.</p></body></html>',
          );
          await req.response.close();
          if (!codeCompleter.isCompleted) {
            codeCompleter.complete(
              FailureResult<String, DomainFailure>(
                InferenceUnavailableFailure('ChatGPT girişi tamamlanmadı: $error'),
              ),
            );
          }
          return;
        }

        if (state != pkce.state || code == null || code.isEmpty) {
          req.response.write(
            '<html><body style="font-family:sans-serif;padding:32px">'
            '<h2>Güvenlik doğrulaması başarısız</h2><p>Lütfen NurAI üzerinden tekrar dene.</p></body></html>',
          );
          await req.response.close();
          if (!codeCompleter.isCompleted) {
            codeCompleter.complete(
              const FailureResult<String, DomainFailure>(
                InferenceUnavailableFailure('OAuth state doğrulaması eşleşmedi.'),
              ),
            );
          }
          return;
        }

        req.response.write(
          '<html><body style="font-family:sans-serif;padding:32px">'
          '<h2>ChatGPT bağlantısı hazır!</h2>'
          '<p>Bu sekmeyi kapatıp NurAI uygulamasına dönebilirsin.</p></body></html>',
        );
        await req.response.close();
        if (!codeCompleter.isCompleted) {
          codeCompleter.complete(Success<String, DomainFailure>(code));
        }
      });

      try {
        await (browserLauncher ?? _openSystemBrowser)(authUri);
        final codeRes = await codeCompleter.future.timeout(
          timeout,
          onTimeout: () => const FailureResult<String, DomainFailure>(
            InferenceUnavailableFailure(
              'Tarayıcı girişi zaman aşımına uğradı. Lütfen tekrar dene.',
            ),
          ),
        );
        if (codeRes case FailureResult<String, DomainFailure>(:final failure)) {
          return FailureResult<ChatGptOAuthSession, DomainFailure>(failure);
        }
        final code = (codeRes as Success<String, DomainFailure>).value;
        return await exchangeCodeForTokens(
          clientId: cleanClientId,
          redirectUri: redirectUri,
          code: code,
          codeVerifier: pkce.codeVerifier,
        );
      } finally {
        await sub.cancel();
      }
    } catch (e) {
      return FailureResult<ChatGptOAuthSession, DomainFailure>(
        InferenceUnavailableFailure('ChatGPT OAuth başlatılamadı: $e'),
      );
    } finally {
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
            },
          )
          .timeout(const Duration(seconds: 20));

      return _parseTokenResponse(resp);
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
            },
          )
          .timeout(const Duration(seconds: 20));

      return _parseTokenResponse(resp, fallbackRefreshToken: refreshToken);
    } catch (e) {
      return FailureResult<ChatGptOAuthSession, DomainFailure>(
        InferenceUnavailableFailure('OAuth token yenileme başarısız: $e'),
      );
    }
  }

  Result<ChatGptOAuthSession, DomainFailure> _parseTokenResponse(
    http.Response resp, {
    String fallbackRefreshToken = '',
  }) {
    if (resp.statusCode != 200) {
      return FailureResult<ChatGptOAuthSession, DomainFailure>(
        InferenceUnavailableFailure(
          'OpenAI OAuth HTTP ${resp.statusCode} döndürdü.',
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

  static Future<void> _openSystemBrowser(Uri uri) async {
    if (Platform.isMacOS) {
      await Process.start('open', <String>[uri.toString()]);
    } else if (Platform.isLinux) {
      await Process.start('xdg-open', <String>[uri.toString()]);
    } else if (Platform.isWindows) {
      await Process.start('cmd', <String>['/c', 'start', '', uri.toString()]);
    } else {
      throw UnsupportedError(
        'Bu platformda harici OAuth tarayıcı açma desteklenmiyor.',
      );
    }
  }
}
