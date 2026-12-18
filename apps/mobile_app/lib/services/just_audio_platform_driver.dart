import 'dart:async';
import 'dart:io';

import 'package:audio_data/audio_data.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';

/// Production `PlatformAudioDriverPort` backed by `just_audio` (Android Media3 / iOS AVPlayer).
/// Supports offline-first local audio cache (`<audioCacheDir>`) with optional background
/// download from Cloudflare R2 CDN (`cdnBaseUri`) so repeated listening uses 0 bytes.
final class JustAudioPlatformDriver implements PlatformAudioDriverPort {
  JustAudioPlatformDriver({
    required this.audioCacheDir,
    this.cdnBaseUri,
    AudioPlayer? player,
    http.Client? httpClient,
  })  : _player = player ?? AudioPlayer(),
        _httpClient = httpClient ?? http.Client() {
    _posSub = _player.positionStream.listen((duration) {
      if (!_positionController.isClosed) {
        _positionController.add(duration.inMilliseconds);
      }
    });
  }

  final Directory audioCacheDir;
  final Uri? cdnBaseUri;
  final AudioPlayer _player;
  final http.Client _httpClient;
  final StreamController<int> _positionController =
      StreamController<int>.broadcast();
  StreamSubscription<Duration>? _posSub;

  @override
  Stream<int> get positionStreamMs => _positionController.stream;

  File _localCacheFileForKey(String r2OrLocalUri) {
    final safeName = r2OrLocalUri
        .replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_')
        .replaceAll(RegExp(r'_+'), '_');
    return File(
      '${audioCacheDir.path}${Platform.pathSeparator}$safeName',
    );
  }

  /// Downloads an R2 audio object into the local offline cache so users can listen offline.
  Future<File?> downloadTrackToOfflineCache(String r2ObjectKey) async {
    final base = cdnBaseUri;
    if (base == null) return null;
    await audioCacheDir.create(recursive: true);
    final dest = _localCacheFileForKey(r2ObjectKey);
    if (dest.existsSync() && await dest.length() > 0) {
      return dest;
    }

    final url = base.resolve(r2ObjectKey);
    final response = await _httpClient.get(url);
    if (response.statusCode != 200) return null;

    final temp = File('${dest.path}.part');
    await temp.writeAsBytes(response.bodyBytes, flush: true);
    await temp.rename(dest.path);
    return dest;
  }

  @override
  Future<void> loadAndPlay({
    required String r2OrLocalUri,
    required int startPositionMs,
    required double speed,
  }) async {
    // 1. Direct absolute local file path
    final directFile = File(r2OrLocalUri);
    if (directFile.existsSync()) {
      await _player.setFilePath(directFile.path);
    } else {
      // 2. Offline cached R2 file
      final cachedFile = _localCacheFileForKey(r2OrLocalUri);
      if (cachedFile.existsSync() && await cachedFile.length() > 0) {
        await _player.setFilePath(cachedFile.path);
      } else if (r2OrLocalUri.startsWith('http://') ||
          r2OrLocalUri.startsWith('https://')) {
        await _player.setUrl(r2OrLocalUri);
      } else if (cdnBaseUri != null) {
        final streamUri = cdnBaseUri!.resolve(r2OrLocalUri);
        await _player.setUrl(streamUri.toString());
        // Best-effort background cache for offline replay
        unawaited(downloadTrackToOfflineCache(r2OrLocalUri));
      } else {
        throw StateError(
          'Ses dosyası çevrimdışı önbellekte bulunamadı ve R2 CDN adresi yapılandırılmadı: $r2OrLocalUri',
        );
      }
    }

    await _player.setSpeed(speed.clamp(0.75, 2.0));
    if (startPositionMs > 0) {
      await _player.seek(Duration(milliseconds: startPositionMs));
    }
    await _player.play();
  }

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> resume() => _player.play();

  @override
  Future<void> seek(int positionMs) =>
      _player.seek(Duration(milliseconds: positionMs));

  @override
  Future<void> setSpeed(double speed) =>
      _player.setSpeed(speed.clamp(0.75, 2.0));

  @override
  Future<void> stop() => _player.stop();

  Future<void> dispose() async {
    await _posSub?.cancel();
    await _positionController.close();
    await _player.dispose();
    _httpClient.close();
  }
}
