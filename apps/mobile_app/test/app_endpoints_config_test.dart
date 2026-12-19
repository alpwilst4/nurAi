import 'package:flutter_test/flutter_test.dart';
import 'package:nurai_mobile/services/app_endpoints_config.dart';

void main() {
  test('offline default AppEndpointsConfig passes validation', () {
    const cfg = AppEndpointsConfig();
    expect(cfg.isCloudUpdatesConfigured, isFalse);
    expect(cfg.validateProductionConfig(), isEmpty);
  });

  test('valid HTTPS + SPKI PEM production config passes validation', () {
    final cfg = AppEndpointsConfig(
      manifestBaseUri: Uri.parse('https://manifest.nurai-release.workers.dev'),
      cdnBaseUri: Uri.parse('https://cdn.nurai-release.example.com'),
      feedbackBaseUri: Uri.parse('https://feedback.nurai-release.workers.dev'),
      e2eeSyncBaseUri: Uri.parse('https://sync.nurai-release.workers.dev'),
      embeddedManifestPublicKeyPem:
          '-----BEGIN PUBLIC KEY-----\nMCowBQYDK2VwAyEAtest\n-----END PUBLIC KEY-----',
      releaseChannel: 'stable',
    );
    expect(cfg.isCloudUpdatesConfigured, isTrue);
    expect(cfg.validateProductionConfig(), isEmpty);
  });

  test('invalid HTTP, localhost, missing PEM, or invalid channel are rejected', () {
    final bad = AppEndpointsConfig(
      manifestBaseUri: Uri.parse('http://localhost:8787'),
      embeddedManifestPublicKeyPem: '',
      releaseChannel: 'dev',
    );
    final errors = bad.validateProductionConfig();
    expect(errors.length, greaterThanOrEqualTo(4));
  });

  test('localLlamaBaseUri accepts loopback only and rejects remote hosts', () {
    final ok = AppEndpointsConfig(
      manifestBaseUri: Uri.parse('https://manifest.nurai-release.workers.dev'),
      cdnBaseUri: Uri.parse('https://manifest.nurai-release.workers.dev/'),
      embeddedManifestPublicKeyPem:
          'MCowBQYDK2VwAyEAOHqOoCkThNTsT5BEP2p+Wu33rBY+5nTjE7FhrJeEqC8=',
      localLlamaBaseUri: Uri.parse('http://127.0.0.1:8089/v1'),
    );
    expect(ok.validateProductionConfig(), isEmpty);

    final remoteBad = AppEndpointsConfig(
      localLlamaBaseUri: Uri.parse('https://api.openai.com/v1'),
    );
    expect(
      remoteBad.validateProductionConfig(),
      contains(contains('NURAI_LOCAL_LLAMA_URL')),
    );
  });

  test('cloudProxyBaseUri accepts https and rejects localhost/http', () {
    final ok = AppEndpointsConfig(
      cloudProxyBaseUri: Uri.parse('https://nurai-ai-proxy.example.run.app'),
      cloudProxyAppToken: 'tok-123',
    );
    expect(ok.isCloudProxyConfigured, isTrue);
    expect(ok.validateProductionConfig(), isEmpty);

    final bad = AppEndpointsConfig(
      cloudProxyBaseUri: Uri.parse('http://localhost:8080'),
    );
    expect(
      bad.validateProductionConfig(),
      contains(contains('NURAI_CLOUD_PROXY_URL')),
    );
  });
}
