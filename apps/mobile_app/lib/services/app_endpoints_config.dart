import 'loopback_llama_server_engine_adapter.dart';

/// Optional compile-time Cloudflare Worker & R2 CDN endpoints supplied via `--dart-define`.
/// Empty values keep the app 100% offline with zero external network calls by default.
final class AppEndpointsConfig {
  const AppEndpointsConfig({
    this.manifestBaseUri,
    this.cdnBaseUri,
    this.feedbackBaseUri,
    this.e2eeSyncBaseUri,
    this.localLlamaBaseUri,
    this.cloudProxyBaseUri,
    this.cloudProxyAppToken = '',
    this.embeddedManifestPublicKeyPem = '',
    this.openAiOAuthClientId = '',
    this.releaseChannel = 'stable',
  });

  factory AppEndpointsConfig.fromEnvironment() {
    const manifestRaw = String.fromEnvironment('NURAI_MANIFEST_BASE_URL');
    const cdnRaw = String.fromEnvironment('NURAI_CDN_BASE_URL');
    const feedbackRaw = String.fromEnvironment('NURAI_FEEDBACK_URL');
    const syncRaw = String.fromEnvironment('NURAI_SYNC_URL');
    const localLlamaRaw = String.fromEnvironment('NURAI_LOCAL_LLAMA_URL');
    const cloudProxyRaw = String.fromEnvironment('NURAI_CLOUD_PROXY_URL');
    const cloudProxyToken = String.fromEnvironment('NURAI_CLOUD_PROXY_TOKEN');
    const pubKey = String.fromEnvironment('NURAI_MANIFEST_PUBKEY_PEM');
    const oauthClientId = String.fromEnvironment('NURAI_OPENAI_OAUTH_CLIENT_ID');
    const channel = String.fromEnvironment(
      'NURAI_RELEASE_CHANNEL',
      defaultValue: 'stable',
    );

    Uri? parseOrNull(String raw) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return null;
      return Uri.tryParse(trimmed);
    }

    return AppEndpointsConfig(
      manifestBaseUri: parseOrNull(manifestRaw),
      cdnBaseUri: parseOrNull(cdnRaw),
      feedbackBaseUri: parseOrNull(feedbackRaw),
      e2eeSyncBaseUri: parseOrNull(syncRaw),
      localLlamaBaseUri: parseOrNull(localLlamaRaw),
      cloudProxyBaseUri: parseOrNull(cloudProxyRaw),
      cloudProxyAppToken: cloudProxyToken.trim(),
      embeddedManifestPublicKeyPem: pubKey.trim(),
      openAiOAuthClientId: oauthClientId.trim(),
      releaseChannel: channel,
    );
  }

  final Uri? manifestBaseUri;
  final Uri? cdnBaseUri;
  final Uri? feedbackBaseUri;
  final Uri? e2eeSyncBaseUri;
  final Uri? localLlamaBaseUri;
  final Uri? cloudProxyBaseUri;
  final String cloudProxyAppToken;
  final String embeddedManifestPublicKeyPem;
  final String openAiOAuthClientId;
  final String releaseChannel;

  bool get isCloudProxyConfigured => cloudProxyBaseUri != null;

  bool get isCloudUpdatesConfigured =>
      manifestBaseUri != null &&
      cdnBaseUri != null &&
      embeddedManifestPublicKeyPem.isNotEmpty;

  /// Validates release `--dart-define` configuration without blocking offline-only builds.
  List<String> validateProductionConfig() {
    final errors = <String>[];
    if (releaseChannel != 'stable' && releaseChannel != 'canary') {
      errors.add('NURAI_RELEASE_CHANNEL must be "stable" or "canary".');
    }

    final uris = <(String, Uri?)>[
      ('NURAI_MANIFEST_BASE_URL', manifestBaseUri),
      ('NURAI_CDN_BASE_URL', cdnBaseUri),
      ('NURAI_FEEDBACK_URL', feedbackBaseUri),
      ('NURAI_SYNC_URL', e2eeSyncBaseUri),
      ('NURAI_CLOUD_PROXY_URL', cloudProxyBaseUri),
    ];
    for (final (name, uri) in uris) {
      if (uri == null) continue;
      if (uri.scheme != 'https') {
        errors.add('$name must use https:// in production.');
      }
      if (uri.host == 'localhost' || uri.host == '127.0.0.1') {
        errors.add('$name must not point to localhost in production.');
      }
    }

    if (manifestBaseUri != null) {
      if (cdnBaseUri == null) {
        errors.add(
          'NURAI_CDN_BASE_URL is required when NURAI_MANIFEST_BASE_URL is set.',
        );
      }
      if (!_isValidPublicKeyConfig(embeddedManifestPublicKeyPem)) {
        errors.add(
          'NURAI_MANIFEST_PUBKEY_PEM must contain a valid SPKI PEM or base64 Ed25519 public key.',
        );
      }
    }

    if (localLlamaBaseUri != null &&
        !LoopbackLlamaServerEngineAdapter.isLoopbackUri(localLlamaBaseUri!)) {
      errors.add(
        'NURAI_LOCAL_LLAMA_URL must strictly point to localhost/127.0.0.1/::1.',
      );
    }

    return errors;
  }

  static bool _isValidPublicKeyConfig(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    if (trimmed.contains('-----BEGIN PUBLIC KEY-----')) return true;
    // Xcode/Gradle safe single-line SPKI DER (44 bytes -> 60 b64 chars) or raw Ed25519 (32 bytes -> 44 b64 chars)
    return RegExp(r'^[A-Za-z0-9+/]{43,64}={0,2}$').hasMatch(trimmed);
  }
}
