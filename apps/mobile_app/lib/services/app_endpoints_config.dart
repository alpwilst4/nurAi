/// Optional compile-time Cloudflare Worker & R2 CDN endpoints supplied via `--dart-define`.
/// Empty values keep the app 100% offline with zero external network calls by default.
final class AppEndpointsConfig {
  const AppEndpointsConfig({
    this.manifestBaseUri,
    this.cdnBaseUri,
    this.feedbackBaseUri,
    this.e2eeSyncBaseUri,
    this.embeddedManifestPublicKeyPem = '',
    this.releaseChannel = 'stable',
  });

  factory AppEndpointsConfig.fromEnvironment() {
    const manifestRaw = String.fromEnvironment('NURAI_MANIFEST_BASE_URL');
    const cdnRaw = String.fromEnvironment('NURAI_CDN_BASE_URL');
    const feedbackRaw = String.fromEnvironment('NURAI_FEEDBACK_URL');
    const syncRaw = String.fromEnvironment('NURAI_SYNC_URL');
    const pubKey = String.fromEnvironment('NURAI_MANIFEST_PUBKEY_PEM');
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
      embeddedManifestPublicKeyPem: pubKey.trim(),
      releaseChannel: channel,
    );
  }

  final Uri? manifestBaseUri;
  final Uri? cdnBaseUri;
  final Uri? feedbackBaseUri;
  final Uri? e2eeSyncBaseUri;
  final String embeddedManifestPublicKeyPem;
  final String releaseChannel;
}
