import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';
import 'package:updater_data/updater_data.dart';
import 'package:updater_domain/updater_domain.dart';

void main() {
  test('verifies valid Ed25519 signature, rejects tampered payload and downgrade', () async {
    final ed = Ed25519();
    final kp = await ed.newKeyPair();
    final pub = await kp.extractPublicKey();
    final pubPem =
        '-----BEGIN PUBLIC KEY-----\n${base64Encode(pub.bytes)}\n-----END PUBLIC KEY-----';

    const payloadJson = '{"manifest_version":2026121401,"pack_id":"tr-v2"}';
    final sig = await ed.sign(utf8.encode(payloadJson), keyPair: kp);

    final manifest = SignedPackManifest(
      manifestVersion: 2026121401,
      packId: 'tr-v2',
      langCode: 'tr',
      minAppVersion: '1.0.0',
      expiresAtUtc: DateTime.utc(2027, 2, 1),
      fullArtifactSha256: Sha256Hex('a' * 64),
      chunks: const <PackChunkDescriptor>[],
      revokedCardIds: const <String>[],
      signatureBase64: base64Encode(sig.bytes),
    );

    final guard = ManifestUpdateGuard(
      signatureVerifier: Ed25519SignatureVerifier(),
    );

    // 1. Valid fresh update succeeds
    final ok = await guard.verifyUpdateCandidate(
      candidate: manifest,
      canonicalPayloadJson: payloadJson,
      embeddedPublicKeyPem: pubPem,
      currentInstalledVersion: 2026121301,
      nowUtc: DateTime.utc(2026, 12, 15),
    );
    expect(ok.isSuccess, isTrue);

    // 2. Downgrade rejected
    final downgrade = await guard.verifyUpdateCandidate(
      candidate: manifest,
      canonicalPayloadJson: payloadJson,
      embeddedPublicKeyPem: pubPem,
      currentInstalledVersion: 2026121501,
      nowUtc: DateTime.utc(2026, 12, 15),
    );
    expect(downgrade.isFailure, isTrue);

    // 3. Tampered payload fails Ed25519 signature
    final tampered = await guard.verifyUpdateCandidate(
      candidate: manifest,
      canonicalPayloadJson: '{"manifest_version":2026121401,"pack_id":"evil"}',
      embeddedPublicKeyPem: pubPem,
      currentInstalledVersion: 2026121301,
      nowUtc: DateTime.utc(2026, 12, 15),
    );
    expect(tampered.isFailure, isTrue);
  });

  test('atomic blue-green swap promotes valid SQLite pack and preserves existing pack on corrupted file', () async {
    final tmp = await Directory.systemTemp.createTemp('nurai-swap-');
    try {
      final activePath = '${tmp.path}/corpus_active.db';
      final stagedValidPath = '${tmp.path}/corpus_staged_ok.db';
      final stagedCorruptPath = '${tmp.path}/corpus_staged_bad.db';

      // Create valid initial active DB
      final db0 = sqlite3.open(activePath);
      db0.execute('CREATE TABLE marker(v TEXT); INSERT INTO marker VALUES ("v1");');
      db0.dispose();

      // Create valid staged DB v2
      final db1 = sqlite3.open(stagedValidPath);
      db1.execute('CREATE TABLE marker(v TEXT); INSERT INTO marker VALUES ("v2");');
      db1.dispose();

      // Create corrupt staged file
      await File(stagedCorruptPath).writeAsString('NOT_A_VALID_SQLITE_FILE');
      final corruptSha = Sha256Hex(
        sha256.convert(await File(stagedCorruptPath).readAsBytes()).toString(),
      );

      final swapper = AtomicSqlitePackSwapper(activeCorpusPath: activePath);

      // Corrupt staged file must fail integrity check & leave v1 untouched
      final badSwap = await swapper.validateAndPromoteStagedPack(
        stagedSqlitePath: stagedCorruptPath,
        expectedSha256: corruptSha,
      );
      expect(badSwap.isFailure, isTrue);

      final checkV1 = sqlite3.open(activePath, mode: OpenMode.readOnly);
      expect(checkV1.select('SELECT v FROM marker').first['v'], 'v1');
      checkV1.dispose();

      // Valid staged file promotes cleanly to v2 and keeps v1 backup
      final goodSha = Sha256Hex(
        sha256.convert(await File(stagedValidPath).readAsBytes()).toString(),
      );
      final goodSwap = await swapper.validateAndPromoteStagedPack(
        stagedSqlitePath: stagedValidPath,
        expectedSha256: goodSha,
      );
      expect(goodSwap.isSuccess, isTrue);

      final checkV2 = sqlite3.open(activePath, mode: OpenMode.readOnly);
      expect(checkV2.select('SELECT v FROM marker').first['v'], 'v2');
      checkV2.dispose();
      expect(File('$activePath.bak').existsSync(), isTrue);
    } finally {
      await tmp.delete(recursive: true);
    }
  });

  test('ChunkedPackDownloader resumes interrupted chunk via HTTP Range/ETag and promotes valid SQLite DB', () async {
    final tmp = await Directory.systemTemp.createTemp('nurai-chunked-');
    try {
      // Build a real valid SQLite file and split it into 2 chunks
      final sourceDbPath = '${tmp.path}/source.db';
      final db = sqlite3.open(sourceDbPath);
      db.execute('CREATE TABLE docs(id TEXT); INSERT INTO docs VALUES ("ok-chunked");');
      db.dispose();

      final fullBytes = await File(sourceDbPath).readAsBytes();
      final splitAt = fullBytes.length ~/ 2;
      final chunk0 = Uint8List.fromList(fullBytes.sublist(0, splitAt));
      final chunk1 = Uint8List.fromList(fullBytes.sublist(splitAt));

      final fakeHttp = _InterruptingRangeHttpClient(<String, Uint8List>{
        'packs/tr-v3/chunk-0.bin': chunk0,
        'packs/tr-v3/chunk-1.bin': chunk1,
      });

      final activePath = '${tmp.path}/active/corpus.db';
      final downloader = ChunkedPackDownloader(
        httpClient: fakeHttp,
        atomicSwapper: AtomicSqlitePackSwapper(activeCorpusPath: activePath),
      );

      final manifest = SignedPackManifest(
        manifestVersion: 2026122001,
        packId: 'tr-v3',
        langCode: 'tr',
        minAppVersion: '1.0.0',
        expiresAtUtc: DateTime.utc(2027, 6, 1),
        fullArtifactSha256: Sha256Hex(sha256.convert(fullBytes).toString()),
        chunks: <PackChunkDescriptor>[
          PackChunkDescriptor(
            index: 0,
            relativeUrl: 'packs/tr-v3/chunk-0.bin',
            sizeBytes: chunk0.length,
            sha256: Sha256Hex(sha256.convert(chunk0).toString()),
          ),
          PackChunkDescriptor(
            index: 1,
            relativeUrl: 'packs/tr-v3/chunk-1.bin',
            sizeBytes: chunk1.length,
            sha256: Sha256Hex(sha256.convert(chunk1).toString()),
          ),
        ],
        revokedCardIds: const <String>[],
        signatureBase64: 'c2ln',
      );

      final res = await downloader.downloadAndPromote(
        baseCdnUri: Uri.parse('https://cdn.nurai.example/'),
        manifest: manifest,
        stagingDir: Directory('${tmp.path}/staging'),
      );
      expect(res.isSuccess, isTrue);
      // Chunk 0 was interrupted once and resumed via Range > 0
      expect(fakeHttp.resumedRangeRequests, greaterThanOrEqualTo(1));

      final promotedDb = sqlite3.open(activePath, mode: OpenMode.readOnly);
      expect(promotedDb.select('SELECT id FROM docs').first['id'], 'ok-chunked');
      promotedDb.dispose();
    } finally {
      await tmp.delete(recursive: true);
    }
  });
}

final class _InterruptingRangeHttpClient implements RangeHttpClientPort {
  _InterruptingRangeHttpClient(this._files);

  final Map<String, Uint8List> _files;
  bool _interruptedChunk0Once = false;
  int resumedRangeRequests = 0;

  @override
  Future<RangeDownloadResponse> fetchChunk({
    required Uri url,
    required int startByte,
    String? ifMatchEtag,
  }) async {
    final key = url.path.startsWith('/') ? url.path.substring(1) : url.path;
    final full = _files[key]!;
    if (key.endsWith('chunk-0.bin') && !_interruptedChunk0Once && startByte == 0) {
      _interruptedChunk0Once = true;
      // Simulate mid-stream drop after first 256 bytes
      return RangeDownloadResponse(
        statusCode: 200,
        bytes: Uint8List.fromList(full.sublist(0, 256)),
        etag: '"etag-chunk-0"',
      );
    }
    if (startByte > 0) {
      resumedRangeRequests++;
      return RangeDownloadResponse(
        statusCode: 206,
        bytes: Uint8List.fromList(full.sublist(startByte)),
        etag: '"etag-chunk-0"',
      );
    }
    return RangeDownloadResponse(
      statusCode: 200,
      bytes: full,
      etag: '"etag-full"',
    );
  }
}
