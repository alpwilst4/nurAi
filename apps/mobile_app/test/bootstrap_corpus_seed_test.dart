import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nurai_mobile/bootstrap.dart';

void main() {
  test(
    'extractGzipBytesToFile atomically decompresses gzipped pack bytes',
    () async {
      final dir = await Directory.systemTemp.createTemp('nurai_seed_gz_');
      addTearDown(() => dir.delete(recursive: true));

      final payload = List<int>.generate(4096, (i) => i % 251);
      final compressed = gzip.encode(payload);
      final target = File('${dir.path}/corpus_pack.db');

      await MobileBootstrap.extractGzipBytesToFile(compressed, target);

      expect(target.existsSync(), isTrue);
      expect(File('${target.path}.seed').existsSync(), isFalse);
      expect(await target.readAsBytes(), equals(payload));
    },
  );

  test(
    'seedCorpusFromAssetsIfNeeded upgrades <1MB starter DB using full gzipped asset, skips >=1MB DB, and falls back to starter when absent',
    () async {
      final dir = await Directory.systemTemp.createTemp('nurai_seed_flow_');
      addTearDown(() => dir.delete(recursive: true));

      final corpusFile = File('${dir.path}/corpus_pack.db');
      final fullPayload = List<int>.filled(200000, 42);
      final fullGz = Uint8List.fromList(gzip.encode(fullPayload));
      final starterBytes = Uint8List.fromList(List<int>.filled(1024, 7));

      // 1. Missing DB with no full pack falls back to starter_corpus_pack.db
      await MobileBootstrap.seedCorpusFromAssetsIfNeeded(
        corpusFile: corpusFile,
        nativeExtractGzip: (_, __) async => false,
        loadAsset: (key) async =>
            key == MobileBootstrap.starterPackAssetPath
                ? ByteData.sublistView(starterBytes)
                : null,
      );
      expect(corpusFile.existsSync(), isTrue);
      expect(corpusFile.lengthSync(), equals(starterBytes.length));

      // 2. Tiny starter (< 1 MB) upgrades automatically when full gzipped pack is present
      await MobileBootstrap.seedCorpusFromAssetsIfNeeded(
        corpusFile: corpusFile,
        nativeExtractGzip: (_, __) async => false,
        loadAsset: (key) async =>
            key == MobileBootstrap.bundledFullPackAssetPath
                ? ByteData.sublistView(fullGz)
                : null,
      );
      expect(corpusFile.lengthSync(), equals(fullPayload.length));
      expect(await corpusFile.readAsBytes(), equals(fullPayload));

      // 3. Installed full DB (>= 1 MB) is never overwritten or re-extracted
      await corpusFile.writeAsBytes(List<int>.filled(1024 * 1024 + 16, 9));
      var nativeCalled = false;
      var assetCalled = false;
      await MobileBootstrap.seedCorpusFromAssetsIfNeeded(
        corpusFile: corpusFile,
        nativeExtractGzip: (_, __) async {
          nativeCalled = true;
          return true;
        },
        loadAsset: (_) async {
          assetCalled = true;
          return null;
        },
      );
      expect(nativeCalled, isFalse);
      expect(assetCalled, isFalse);

      // 4. Prefers native 64KB streaming extractor when available
      await corpusFile.delete();
      var usedNative = false;
      var dartFallbackCalled = false;
      await MobileBootstrap.seedCorpusFromAssetsIfNeeded(
        corpusFile: corpusFile,
        nativeExtractGzip: (_, destPath) async {
          usedNative = true;
          await File(destPath).writeAsBytes(fullPayload);
          return true;
        },
        loadAsset: (_) async {
          dartFallbackCalled = true;
          return null;
        },
      );
      expect(usedNative, isTrue);
      expect(dartFallbackCalled, isFalse);
      expect(corpusFile.lengthSync(), equals(fullPayload.length));
    },
  );
}
