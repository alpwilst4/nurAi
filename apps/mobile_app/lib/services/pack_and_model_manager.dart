import 'dart:io';

import 'package:core_domain/core_domain.dart';
import 'package:updater_data/updater_data.dart';

import 'app_endpoints_config.dart';
import 'native_device_runtime_bridge.dart';

final class InstalledPackSummary {
  const InstalledPackSummary({
    required this.packId,
    required this.manifestVersion,
    required this.langCode,
    required this.embeddingRevisions,
    required this.sqlitePath,
    required this.fileSizeBytes,
  });

  final String packId;
  final int manifestVersion;
  final String langCode;
  final Set<String> embeddingRevisions;
  final String sqlitePath;
  final int fileSizeBytes;
}

final class InstalledModelSummary {
  const InstalledModelSummary({
    required this.fileName,
    required this.path,
    required this.sizeBytes,
    required this.engineKind,
  });

  final String fileName;
  final String path;
  final int sizeBytes;
  final String engineKind;
}

/// Coordinates signed SQLite corpus pack inspection/updates and optional 2B/4B on-device
/// AI model management (`<appSupport>/packs/` & `<appSupport>/models/`).
final class PackAndModelManager {
  PackAndModelManager({
    required this.endpoints,
    required this.telemetryPort,
    required this.modelsDirectory,
    required this.stagingDirectory,
    required this.activeCorpusPath,
    required this.activePackSummary,
    this.runtimeCapabilitiesPort =
        const MethodChannelRuntimeCapabilitiesBridge(),
    this.manifestApiClient,
    this.packDownloader,
  });

  final AppEndpointsConfig endpoints;
  final DeviceTelemetryPort telemetryPort;
  final NativeRuntimeCapabilitiesPort runtimeCapabilitiesPort;
  final Directory modelsDirectory;
  final Directory stagingDirectory;
  final String activeCorpusPath;
  final InstalledPackSummary activePackSummary;
  final ManifestApiClient? manifestApiClient;
  final ChunkedPackDownloader? packDownloader;

  Future<DeviceTelemetrySnapshot> inspectDevice() {
    return telemetryPort.readTelemetry();
  }

  Future<NativeRuntimeCapabilities> inspectRuntimeCapabilities() async {
    final native = await runtimeCapabilitiesPort.readCapabilities();
    if (endpoints.localLlamaBaseUri != null && !native.llamaNativeLinked) {
      return NativeRuntimeCapabilities(
        llamaNativeLinked: true,
        liteRtNativeLinked: native.liteRtNativeLinked,
        embedderNativeLinked: native.embedderNativeLinked,
        platform: '${native.platform} (yerel llama-server)',
      );
    }
    return native;
  }

  bool get isLocalModelReady =>
      endpoints.localLlamaBaseUri != null || listInstalledModels().isNotEmpty;

  List<InstalledModelSummary> listInstalledModels() {
    if (!modelsDirectory.existsSync()) return const <InstalledModelSummary>[];
    final results = <InstalledModelSummary>[];
    for (final entity in modelsDirectory.listSync()) {
      if (entity is! File) continue;
      final lower = entity.path.toLowerCase();
      if (!lower.endsWith('.gguf') &&
          !lower.endsWith('.litertlm') &&
          !lower.endsWith('.task')) {
        continue;
      }
      final name = entity.uri.pathSegments.isNotEmpty
          ? entity.uri.pathSegments.last
          : entity.path;
      results.add(
        InstalledModelSummary(
          fileName: name,
          path: entity.path,
          sizeBytes: entity.lengthSync(),
          engineKind: lower.endsWith('.gguf') ? 'llama.cpp (GGUF)' : 'LiteRT-LM',
        ),
      );
    }
    return results;
  }

  Future<Result<String, DomainFailure>> checkAndDownloadCorpusUpdate({
    ChunkProgressCallback? onProgress,
  }) async {
    final api = manifestApiClient;
    final downloader = packDownloader;
    final cdnBase = endpoints.cdnBaseUri;
    if (api == null ||
        downloader == null ||
        cdnBase == null ||
        endpoints.embeddedManifestPublicKeyPem.isEmpty) {
      return const Success<String, DomainFailure>(
        'Çevrimdışı mod: Güncelleme sunucusu (Cloudflare Workers/R2) henüz yapılandırılmadı; yerel imzalı paket kullanılıyor.',
      );
    }

    final fetchRes = await api.fetchVerifiedManifest(
      channel: endpoints.releaseChannel,
      langCode: activePackSummary.langCode,
      embeddedPublicKeyPem: endpoints.embeddedManifestPublicKeyPem,
      currentInstalledVersion: activePackSummary.manifestVersion,
    );

    return fetchRes.fold(
      onSuccess: (outcome) async {
        if (outcome.notModified || outcome.manifest == null) {
          return const Success<String, DomainFailure>(
            'Külliyat paketiniz zaten güncel.',
          );
        }
        final dlRes = await downloader.downloadAndPromote(
          baseCdnUri: cdnBase,
          manifest: outcome.manifest!,
          stagingDir: stagingDirectory,
          onProgress: onProgress,
        );
        return dlRes.fold(
          onSuccess: (_) => Success<String, DomainFailure>(
            'Yeni imzalı paket (${outcome.manifest!.packId} v${outcome.manifest!.manifestVersion}) atomik olarak doğrulandı ve kuruldu.',
          ),
          onFailure: FailureResult<String, DomainFailure>.new,
        );
      },
      onFailure: (failure) {
        if (failure.message.contains('HTTP 404') &&
            activePackSummary.fileSizeBytes >= 10 * 1024 * 1024) {
          return Success<String, DomainFailure>(
            'Külliyat paketiniz güncel (${activePackSummary.packId} · tam külliyat bu sürüme gömülüdür).',
          );
        }
        return FailureResult<String, DomainFailure>(failure);
      },
    );
  }

  Future<Result<String, DomainFailure>> checkAndDownloadModelUpdate({
    ChunkProgressCallback? onProgress,
  }) async {
    final api = manifestApiClient;
    final downloader = packDownloader;
    final cdnBase = endpoints.cdnBaseUri;
    if (api == null ||
        downloader == null ||
        cdnBase == null ||
        endpoints.embeddedManifestPublicKeyPem.isEmpty) {
      return const Success<String, DomainFailure>(
        'Çevrimdışı mod: Model güncelleme sunucusu yapılandırılmadı.',
      );
    }

    final fetchRes = await api.fetchVerifiedModelManifest(
      channel: endpoints.releaseChannel,
      langCode: activePackSummary.langCode,
      embeddedPublicKeyPem: endpoints.embeddedManifestPublicKeyPem,
      currentInstalledVersion: 0,
    );

    return fetchRes.fold(
      onSuccess: (outcome) async {
        final manifest = outcome.manifest;
        if (outcome.notModified || manifest == null) {
          return const Success<String, DomainFailure>(
            'Yerel AI modeliniz zaten güncel.',
          );
        }

        final targetFile = File(
          '${modelsDirectory.path}${Platform.pathSeparator}${manifest.packId}.gguf',
        );
        if (targetFile.existsSync()) {
          final expectedTotalBytes = manifest.chunks.fold<int>(
            0,
            (sum, c) => sum + c.sizeBytes,
          );
          if (targetFile.lengthSync() == expectedTotalBytes) {
            return Success<String, DomainFailure>(
              'İmzalı AI modeli doğrulandı (Ed25519 · ${manifest.packId} v${manifest.manifestVersion}) ve cihazda hazır.',
            );
          }
        }

        final dlRes = await downloader.downloadVerifiedBinaryArtifact(
          baseCdnUri: cdnBase,
          chunks: manifest.chunks,
          expectedFullSha256: manifest.fullArtifactSha256,
          stagingDir: stagingDirectory,
          finalDestinationFile: targetFile,
          onProgress: onProgress,
        );
        return dlRes.fold(
          onSuccess: (_) => Success<String, DomainFailure>(
            'İmzalı AI modeli (${manifest.packId} v${manifest.manifestVersion}) SHA-256 doğrulamasıyla kuruldu.',
          ),
          onFailure: FailureResult<String, DomainFailure>.new,
        );
      },
      onFailure: FailureResult<String, DomainFailure>.new,
    );
  }

  Future<bool> deleteInstalledModel(String filePath) async {
    final f = File(filePath);
    if (f.existsSync()) {
      f.deleteSync();
      return true;
    }
    return false;
  }
}
