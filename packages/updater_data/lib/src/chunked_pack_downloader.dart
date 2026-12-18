import 'dart:io';
import 'dart:typed_data';

import 'package:core_domain/core_domain.dart';
import 'package:crypto/crypto.dart';
import 'package:updater_domain/updater_domain.dart';

final class RangeDownloadResponse {
  const RangeDownloadResponse({
    required this.statusCode,
    required this.bytes,
    this.etag,
  });

  final int statusCode;
  final Uint8List bytes;
  final String? etag;
}

/// DIP HTTP port for resumable Range + ETag chunk downloads (R2 Custom Domain CDN).
abstract interface class RangeHttpClientPort {
  Future<RangeDownloadResponse> fetchChunk({
    required Uri url,
    required int startByte,
    String? ifMatchEtag,
  });
}

typedef ChunkProgressCallback = void Function(
  int completedChunks,
  int totalChunks,
);

/// Downloads 100-250 MB signed pack chunks with HTTP Range + ETag resume, verifies
/// per-chunk SHA-256, reassembles into staged SQLite, and promotes via AtomicPackSwapPort.
final class ChunkedPackDownloader {
  const ChunkedPackDownloader({
    required RangeHttpClientPort httpClient,
    required AtomicPackSwapPort atomicSwapper,
    this.maxRetriesPerChunk = 2,
  })  : _httpClient = httpClient,
        _atomicSwapper = atomicSwapper;

  final RangeHttpClientPort _httpClient;
  final AtomicPackSwapPort _atomicSwapper;
  final int maxRetriesPerChunk;

  Future<Result<void, DomainFailure>> downloadAndPromote({
    required Uri baseCdnUri,
    required SignedPackManifest manifest,
    required Directory stagingDir,
    ChunkProgressCallback? onProgress,
  }) async {
    await stagingDir.create(recursive: true);
    final chunkFiles = <File>[];

    for (var i = 0; i < manifest.chunks.length; i++) {
      final chunk = manifest.chunks[i];
      final chunkFile = File(
        '${stagingDir.path}${Platform.pathSeparator}chunk_${chunk.index}.part',
      );
      final chunkUrl = baseCdnUri.resolve(chunk.relativeUrl);

      final chunkRes = await _downloadVerifiedChunk(
        url: chunkUrl,
        targetFile: chunkFile,
        expectedSha256: chunk.sha256,
      );
      if (chunkRes case FailureResult<void, DomainFailure>(:final failure)) {
        return FailureResult<void, DomainFailure>(failure);
      }
      chunkFiles.add(chunkFile);
      onProgress?.call(i + 1, manifest.chunks.length);
    }

    // Reassemble verified chunks sequentially into staged SQLite file
    final stagedSqlite = File(
      '${stagingDir.path}${Platform.pathSeparator}${manifest.packId}_staged.db',
    );
    final sink = stagedSqlite.openWrite();
    try {
      for (final part in chunkFiles) {
        await sink.addStream(part.openRead());
      }
      await sink.flush();
    } finally {
      await sink.close();
    }

    // Delegate final full SHA-256 + PRAGMA integrity_check + atomic rename to swapper
    final swapResult = await _atomicSwapper.validateAndPromoteStagedPack(
      stagedSqlitePath: stagedSqlite.path,
      expectedSha256: manifest.fullArtifactSha256,
    );

    if (swapResult.isSuccess) {
      for (final part in chunkFiles) {
        if (part.existsSync()) {
          await part.delete();
        }
      }
    }

    return swapResult;
  }

  /// Downloads and reassembles a chunked binary artifact (e.g., 2B/4B `.gguf` or `.litertlm`
  /// mobile AI model manifest produced by `ml/scripts/export_mobile_model.py`) with
  /// per-chunk and full-file SHA-256 verification and atomic rename.
  Future<Result<File, DomainFailure>> downloadVerifiedBinaryArtifact({
    required Uri baseCdnUri,
    required List<PackChunkDescriptor> chunks,
    required Sha256Hex expectedFullSha256,
    required Directory stagingDir,
    required File finalDestinationFile,
    ChunkProgressCallback? onProgress,
  }) async {
    await stagingDir.create(recursive: true);
    await finalDestinationFile.parent.create(recursive: true);
    final chunkFiles = <File>[];

    for (var i = 0; i < chunks.length; i++) {
      final chunk = chunks[i];
      final chunkFile = File(
        '${stagingDir.path}${Platform.pathSeparator}model_chunk_${chunk.index}.part',
      );
      final chunkUrl = baseCdnUri.resolve(chunk.relativeUrl);
      final chunkRes = await _downloadVerifiedChunk(
        url: chunkUrl,
        targetFile: chunkFile,
        expectedSha256: chunk.sha256,
      );
      if (chunkRes case FailureResult<void, DomainFailure>(:final failure)) {
        return FailureResult<File, DomainFailure>(failure);
      }
      chunkFiles.add(chunkFile);
      onProgress?.call(i + 1, chunks.length);
    }

    final tempTarget = File('${finalDestinationFile.path}.staging');
    final sink = tempTarget.openWrite();
    try {
      for (final part in chunkFiles) {
        await sink.addStream(part.openRead());
      }
      await sink.flush();
    } finally {
      await sink.close();
    }

    final digest = await sha256.bind(tempTarget.openRead()).first;
    final actualSha = Sha256Hex(digest.toString());
    if (actualSha != expectedFullSha256) {
      if (tempTarget.existsSync()) await tempTarget.delete();
      return const FailureResult<File, DomainFailure>(
        IntegrityVerificationFailure(
          'Reassembled model artifact failed full SHA-256 verification',
        ),
      );
    }

    if (finalDestinationFile.existsSync()) {
      await finalDestinationFile.delete();
    }
    await tempTarget.rename(finalDestinationFile.path);
    for (final part in chunkFiles) {
      if (part.existsSync()) await part.delete();
    }
    return Success<File, DomainFailure>(finalDestinationFile);
  }

  Future<Result<void, DomainFailure>> _downloadVerifiedChunk({
    required Uri url,
    required File targetFile,
    required Sha256Hex expectedSha256,
  }) async {
    String? activeEtag;

    for (var attempt = 0; attempt <= maxRetriesPerChunk; attempt++) {
      final existingLen = targetFile.existsSync() ? await targetFile.length() : 0;

      // If existing file already matches expected SHA-256, skip network completely
      if (existingLen > 0) {
        final preCheck = Sha256Hex(
          sha256.convert(await targetFile.readAsBytes()).toString(),
        );
        if (preCheck == expectedSha256) {
          return const Success<void, DomainFailure>(null);
        }
      }

      final response = await _httpClient.fetchChunk(
        url: url,
        startByte: existingLen,
        ifMatchEtag: existingLen > 0 ? activeEtag : null,
      );

      if (response.statusCode == 206 && existingLen > 0) {
        // Append resumed bytes cleanly
        await targetFile.writeAsBytes(response.bytes, mode: FileMode.append);
      } else if (response.statusCode == 200) {
        await targetFile.writeAsBytes(response.bytes, mode: FileMode.write);
      } else if (response.statusCode == 412) {
        // ETag changed mid-resume: discard stale partial file and restart
        if (targetFile.existsSync()) await targetFile.delete();
        activeEtag = null;
        continue;
      } else {
        continue;
      }

      activeEtag = response.etag ?? activeEtag;
      final actualSha = Sha256Hex(
        sha256.convert(await targetFile.readAsBytes()).toString(),
      );
      if (actualSha == expectedSha256) {
        return const Success<void, DomainFailure>(null);
      }

      // If partial file is still shorter than full expected chunk (interrupted stream), keep for next Range resume;
      // otherwise hash is genuinely corrupted -> wipe and retry cleanly.
      if (attempt == maxRetriesPerChunk) {
        if (targetFile.existsSync()) await targetFile.delete();
      }
    }

    return FailureResult<void, DomainFailure>(
      IntegrityVerificationFailure(
        'Chunk download failed SHA-256 verification after retries: $url',
      ),
    );
  }
}
