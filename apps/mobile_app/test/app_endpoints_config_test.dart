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
}
