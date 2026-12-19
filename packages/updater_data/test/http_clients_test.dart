import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as crypto_ed;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:updater_data/updater_data.dart';
import 'package:updater_domain/updater_domain.dart';

void main() {
  test(
    'ManifestApiClient verifies Ed25519 signature, supports 304 ETag, and fetches revocations',
    () async {
      final ed25519 = crypto_ed.Ed25519();
      final keyPair = await ed25519.newKeyPair();
      final pubKey = await keyPair.extractPublicKey();
      final pubKeyB64 = base64Encode(pubKey.bytes);

      final rawMap = <String, Object?>{
        'manifest_version': 5,
        'pack_id': 'tr-core-v5',
        'channel': 'stable',
        'lang_code': 'tr',
        'min_app_version': '1.0.0',
        'issued_at_utc': '2026-12-01T00:00:00.000Z',
        'expires_at_utc': '2027-06-01T00:00:00.000Z',
        'full_artifact_sha256': 'a' * 64,
        'chunks': <Map<String, Object?>>[
          <String, Object?>{
            'index': 0,
            'relative_url': 'packs/tr-core-v5/chunk_0.part',
            'size_bytes': 1234,
            'sha256': 'b' * 64,
          },
        ],
        'revoked_card_ids': <String>[],
        'revoked_pack_ids': <String>[],
      };

      final canonical = ManifestApiClient.buildCanonicalManifestPayloadJson(
        rawMap,
      );
      final sig = await ed25519.sign(utf8.encode(canonical), keyPair: keyPair);
      final signedJson = <String, Object?>{
        ...rawMap,
        'signature_alg': 'Ed25519',
        'key_id': 'test-key',
        'signature_base64': base64Encode(sig.bytes),
      };

      final mockHttp = MockClient((request) async {
        if (request.url.path == '/v1/manifest/stable/tr' ||
            request.url.path == '/v1/models/stable/tr') {
          if (request.headers['if-none-match'] == '"etag-v5"') {
            return http.Response('', 304, headers: {'etag': '"etag-v5"'});
          }
          return http.Response(
            jsonEncode(signedJson),
            200,
            headers: {'etag': '"etag-v5"', 'content-type': 'application/json'},
          );
        }
        if (request.url.path == '/v1/revocations') {
          return http.Response(
            jsonEncode({
              'revocation_version': 2,
              'revoked_card_ids': ['CARD-OLD-01'],
              'revoked_pack_ids': <String>[],
            }),
            200,
            headers: {'etag': '"rev-2"'},
          );
        }
        return http.Response('not found', 404);
      });

      final client = ManifestApiClient(
        manifestBaseUri: Uri.parse('https://manifest.nurai.app'),
        updateGuard: ManifestUpdateGuard(
          signatureVerifier: Ed25519SignatureVerifier(),
        ),
        client: mockHttp,
      );

      final firstRes = await client.fetchVerifiedManifest(
        channel: 'stable',
        langCode: 'tr',
        embeddedPublicKeyPem: pubKeyB64,
        currentInstalledVersion: 1,
        nowUtc: DateTime.utc(2026, 12, 13),
      );
      expect(firstRes.isSuccess, isTrue);
      final outcome = (firstRes as Success<ManifestFetchOutcome, DomainFailure>)
          .value;
      expect(outcome.notModified, isFalse);
      expect(outcome.manifest!.packId, equals('tr-core-v5'));
      expect(outcome.etag, equals('"etag-v5"'));

      final cachedRes = await client.fetchVerifiedManifest(
        channel: 'stable',
        langCode: 'tr',
        embeddedPublicKeyPem: pubKeyB64,
        currentInstalledVersion: 1,
        cachedEtag: '"etag-v5"',
        nowUtc: DateTime.utc(2026, 12, 13),
      );
      expect(cachedRes.isSuccess, isTrue);
      expect(
        (cachedRes as Success<ManifestFetchOutcome, DomainFailure>)
            .value
            .notModified,
        isTrue,
      );

      final revRes = await client.fetchRevocations();
      expect(revRes.isSuccess, isTrue);
      final rev = (revRes as Success<RevocationSnapshot?, DomainFailure>).value;
      expect(rev!.revokedCardIds, contains('CARD-OLD-01'));

      final modelRes = await client.fetchVerifiedModelManifest(
        channel: 'stable',
        langCode: 'tr',
        embeddedPublicKeyPem: pubKeyB64,
        currentInstalledVersion: 0,
        nowUtc: DateTime.utc(2026, 12, 13),
      );
      expect(modelRes.isSuccess, isTrue);
      expect(
        (modelRes as Success<ManifestFetchOutcome, DomainFailure>)
            .value
            .manifest!
            .packId,
        equals('tr-core-v5'),
      );
    },
  );

  test(
    'HttpRangeChunkClient + ChunkedPackDownloader reassembles verified mobile model binary',
    () async {
      final chunk0 = Uint8List.fromList(utf8.encode('GGUF-HEADER-'));
      final chunk1 = Uint8List.fromList(utf8.encode('QUANTIZED-WEIGHTS-Q4'));
      final fullBytes = Uint8List.fromList(<int>[...chunk0, ...chunk1]);

      final mockHttp = MockClient((request) async {
        if (request.url.path.endsWith('chunk_0.bin')) {
          return http.Response.bytes(chunk0, 200, headers: {'etag': '"c0"'});
        }
        if (request.url.path.endsWith('chunk_1.bin')) {
          return http.Response.bytes(chunk1, 200, headers: {'etag': '"c1"'});
        }
        return http.Response('not found', 404);
      });

      final tempDir = await Directory.systemTemp.createTemp('nurai_model_dl_');
      try {
        final rangeClient = HttpRangeChunkClient(client: mockHttp);
        final downloader = ChunkedPackDownloader(
          httpClient: rangeClient,
          atomicSwapper: AtomicSqlitePackSwapper(
            activeCorpusPath: '${tempDir.path}/unused.db',
          ),
        );

        final progressEvents = <String>[];
        final targetModel = File('${tempDir.path}/models/qwen35_2b_q4.gguf');
        final res = await downloader.downloadVerifiedBinaryArtifact(
          baseCdnUri: Uri.parse('https://cdn.nurai.app/'),
          chunks: <PackChunkDescriptor>[
            PackChunkDescriptor(
              index: 0,
              relativeUrl: 'models/chunk_0.bin',
              sizeBytes: chunk0.length,
              sha256: Sha256Hex(sha256.convert(chunk0).toString()),
            ),
            PackChunkDescriptor(
              index: 1,
              relativeUrl: 'models/chunk_1.bin',
              sizeBytes: chunk1.length,
              sha256: Sha256Hex(sha256.convert(chunk1).toString()),
            ),
          ],
          expectedFullSha256: Sha256Hex(sha256.convert(fullBytes).toString()),
          stagingDir: Directory('${tempDir.path}/staging'),
          finalDestinationFile: targetModel,
          onProgress: (done, total) => progressEvents.add('$done/$total'),
        );

        expect(res.isSuccess, isTrue);
        expect(targetModel.existsSync(), isTrue);
        expect(await targetModel.readAsBytes(), equals(fullBytes));
        expect(progressEvents, equals(<String>['1/2', '2/2']));
      } finally {
        await tempDir.delete(recursive: true);
      }
    },
  );
}
