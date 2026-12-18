import 'dart:async';

import 'package:audio_domain/audio_domain.dart';
import 'package:core_domain/core_domain.dart';

/// Platform audio engine bridge (Android Media3 / iOS AVAudioSession) decoupled via DIP.
abstract interface class PlatformAudioDriverPort {
  Stream<int> get positionStreamMs;

  Future<void> loadAndPlay({
    required String r2OrLocalUri,
    required int startPositionMs,
    required double speed,
  });

  Future<void> pause();
  Future<void> resume();
  Future<void> seek(int positionMs);
  Future<void> setSpeed(double speed);
  Future<void> stop();
}

/// No-op/headless driver used in unit/widget tests and offline preview before native Media3/AVFoundation binding.
final class SimulatedPlatformAudioDriver implements PlatformAudioDriverPort {
  final StreamController<int> _positionController =
      StreamController<int>.broadcast();

  String? lastUri;
  int lastPositionMs = 0;
  double lastSpeed = 1.0;
  bool playing = false;

  @override
  Stream<int> get positionStreamMs => _positionController.stream;

  @override
  Future<void> loadAndPlay({
    required String r2OrLocalUri,
    required int startPositionMs,
    required double speed,
  }) async {
    lastUri = r2OrLocalUri;
    lastPositionMs = startPositionMs;
    lastSpeed = speed;
    playing = true;
    _positionController.add(startPositionMs);
  }

  @override
  Future<void> pause() async => playing = false;

  @override
  Future<void> resume() async => playing = true;

  @override
  Future<void> seek(int positionMs) async {
    lastPositionMs = positionMs;
    _positionController.add(positionMs);
  }

  @override
  Future<void> setSpeed(double speed) async => lastSpeed = speed;

  @override
  Future<void> stop() async {
    playing = false;
    lastPositionMs = 0;
  }
}

/// SRP Playback Controller implementing PDF Section 12.3 rules:
/// - Enforces sacred-text human recitation guard (blocks unverified auto-TTS on Quran/sacred segments, R45).
/// - Clamps playback speed strictly to 0.75x .. 2.0x.
/// - Supports 15-second rewind, real countdown sleep timer, and live passage-level read/listen sync.
final class AudioPlaybackController implements AudioPlaybackPort {
  AudioPlaybackController({
    required AudioCatalogPort catalog,
    PlatformAudioDriverPort? driver,
  })  : _catalog = catalog,
        _driver = driver ?? SimulatedPlatformAudioDriver() {
    _positionSub = _driver.positionStreamMs.listen(_onDriverPositionUpdate);
  }

  final AudioCatalogPort _catalog;
  final PlatformAudioDriverPort _driver;
  final StreamController<AudioPlaybackState> _controller =
      StreamController<AudioPlaybackState>.broadcast();
  StreamSubscription<int>? _positionSub;
  Timer? _sleepTimer;

  AudioPlaybackState _state = const AudioPlaybackState();
  List<AudioSegmentRef> _trackSegments = const <AudioSegmentRef>[];

  @override
  AudioPlaybackState get currentState => _state;

  @override
  Stream<AudioPlaybackState> get stateStream => _controller.stream;

  void _emit(AudioPlaybackState next) {
    _state = next;
    if (!_controller.isClosed) {
      _controller.add(next);
    }
  }

  void _onDriverPositionUpdate(int positionMs) {
    final track = _state.activeTrack;
    if (track == null || !_state.isPlaying) return;

    final clamped = positionMs.clamp(0, track.durationMs);
    AudioSegmentRef? matched = _state.activeSegment;
    for (final seg in _trackSegments) {
      if (clamped >= seg.startMs && clamped <= seg.endMs) {
        matched = seg;
        break;
      }
    }

    if (_state.sleepTimer == SleepTimerOption.endOfChapter &&
        clamped >= track.durationMs &&
        track.durationMs > 0) {
      pause();
      return;
    }

    if (matched?.segmentId != _state.activeSegment?.segmentId ||
        (clamped - _state.positionMs).abs() >= 500) {
      _emit(_state.copyWith(positionMs: clamped, activeSegment: matched));
    }
  }

  Future<void> dispose() async {
    _sleepTimer?.cancel();
    await _positionSub?.cancel();
    await _controller.close();
  }

  @override
  Future<Result<void, DomainFailure>> playFromPassage(
    PassageId passageId,
  ) async {
    final segRes = await _catalog.getSegmentForPassage(passageId);
    if (segRes case FailureResult<AudioSegmentRef, DomainFailure>(:final failure)) {
      return FailureResult<void, DomainFailure>(failure);
    }
    final segment = (segRes as Success<AudioSegmentRef, DomainFailure>).value;

    // R45 & Section 12.3 #2: Never play unverified synthetic audio for sacred Quranic verses.
    if (segment.requiresHumanRecitation && !segment.sacredTextVerified) {
      _emit(
        _state.copyWith(
          isPlaying: false,
          statusNotice:
              'Bu kutsal ibare için onaylı insan tilaveti bulunmadığından otomatik seslendirme atlandı.',
        ),
      );
      return const FailureResult<void, DomainFailure>(
        RightsNotGrantedFailure(
          'Unverified sacred segment cannot be played via automated TTS (R45).',
        ),
      );
    }

    final trackRes = await _catalog.getTrackById(segment.trackId);
    if (trackRes case FailureResult<AudioTrack, DomainFailure>(:final failure)) {
      return FailureResult<void, DomainFailure>(failure);
    }
    final track = (trackRes as Success<AudioTrack, DomainFailure>).value;

    final allSegsRes = await _catalog.getSegmentsForTrack(track.trackId);
    _trackSegments = allSegsRes.fold(
      onSuccess: (list) => list,
      onFailure: (_) => <AudioSegmentRef>[segment],
    );

    try {
      await _driver.loadAndPlay(
        r2OrLocalUri: track.r2ObjectKey,
        startPositionMs: segment.startMs,
        speed: _state.playbackSpeed,
      );
    } catch (e) {
      _emit(
        _state.copyWith(
          isPlaying: false,
          statusNotice: 'Ses dosyası oynatılamadı (çevrimdışı önbellek veya CDN gerekli): $e',
        ),
      );
      return FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('Audio driver failed to load track: $e'),
      );
    }

    _emit(
      _state.copyWith(
        isPlaying: true,
        activeTrack: track,
        activeSegment: segment,
        positionMs: segment.startMs,
        clearNotice: true,
      ),
    );
    return const Success<void, DomainFailure>(null);
  }

  @override
  Future<Result<void, DomainFailure>> togglePlayPause() async {
    if (!_state.hasActiveSession) {
      return const FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('No active audio session'),
      );
    }
    if (_state.isPlaying) {
      return pause();
    }
    await _driver.resume();
    _emit(_state.copyWith(isPlaying: true));
    return const Success<void, DomainFailure>(null);
  }

  @override
  Future<Result<void, DomainFailure>> rewind15Seconds() async {
    if (!_state.hasActiveSession) {
      return const FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('No active audio session'),
      );
    }
    final targetMs = (_state.positionMs - 15000).clamp(0, _state.activeTrack!.durationMs);
    return seekToPositionMs(targetMs);
  }

  @override
  Future<Result<void, DomainFailure>> seekToPositionMs(int positionMs) async {
    if (!_state.hasActiveSession) {
      return const FailureResult<void, DomainFailure>(
        CorpusNotFoundFailure('No active audio session'),
      );
    }
    final clamped = positionMs.clamp(0, _state.activeTrack!.durationMs);
    await _driver.seek(clamped);

    // Sync active passage segment from timestamp
    AudioSegmentRef? matched = _state.activeSegment;
    for (final seg in _trackSegments) {
      if (clamped >= seg.startMs && clamped <= seg.endMs) {
        matched = seg;
        break;
      }
    }

    _emit(
      _state.copyWith(
        positionMs: clamped,
        activeSegment: matched,
      ),
    );
    return const Success<void, DomainFailure>(null);
  }

  @override
  Future<Result<void, DomainFailure>> setPlaybackSpeed(double speed) async {
    final clamped = speed.clamp(0.75, 2.0);
    await _driver.setSpeed(clamped);
    _emit(_state.copyWith(playbackSpeed: clamped));
    return const Success<void, DomainFailure>(null);
  }

  @override
  Future<Result<void, DomainFailure>> setSleepTimer(
    SleepTimerOption option,
  ) async {
    _sleepTimer?.cancel();
    _sleepTimer = null;

    final Duration? delay = switch (option) {
      SleepTimerOption.off => null,
      SleepTimerOption.minutes15 => const Duration(minutes: 15),
      SleepTimerOption.minutes30 => const Duration(minutes: 30),
      SleepTimerOption.minutes60 => const Duration(minutes: 60),
      SleepTimerOption.endOfChapter => null,
    };

    if (delay != null) {
      _sleepTimer = Timer(delay, () {
        if (_state.isPlaying) {
          pause();
        }
        _emit(_state.copyWith(sleepTimer: SleepTimerOption.off));
      });
    }

    _emit(_state.copyWith(sleepTimer: option));
    return const Success<void, DomainFailure>(null);
  }

  @override
  Future<Result<void, DomainFailure>> pause() async {
    await _driver.pause();
    _emit(_state.copyWith(isPlaying: false));
    return const Success<void, DomainFailure>(null);
  }

  @override
  Future<Result<void, DomainFailure>> stop() async {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    await _driver.stop();
    _trackSegments = const <AudioSegmentRef>[];
    _emit(const AudioPlaybackState());
    return const Success<void, DomainFailure>(null);
  }
}
