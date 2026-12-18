library;

import 'package:core_domain/core_domain.dart';

enum AudioSourceType { humanLicensed, ttsVerified }

enum SleepTimerOption {
  off,
  minutes15,
  minutes30,
  minutes60,
  endOfChapter,
}

final class AudioTrack {
  const AudioTrack({
    required this.trackId,
    required this.editionId,
    required this.chapterPath,
    required this.narratorName,
    required this.sourceType,
    required this.bitrateKbps,
    required this.durationMs,
    required this.fileSha256,
    required this.r2ObjectKey,
  });

  final String trackId;
  final String editionId;
  final String chapterPath;
  final String narratorName;
  final AudioSourceType sourceType;
  final int bitrateKbps;
  final int durationMs;
  final Sha256Hex fileSha256;
  final String r2ObjectKey;
}

final class AudioSegmentRef {
  const AudioSegmentRef({
    required this.segmentId,
    required this.trackId,
    required this.passageId,
    required this.startMs,
    required this.endMs,
    required this.sacredTextVerified,
    this.requiresHumanRecitation = false,
  });

  final String segmentId;
  final String trackId;
  final PassageId passageId;
  final int startMs;
  final int endMs;
  final bool sacredTextVerified;

  /// True for Quran verses / sacred Arabic prayers that must never use unverified auto-TTS (R45).
  final bool requiresHumanRecitation;
}

final class AudioPlaybackState {
  const AudioPlaybackState({
    this.isPlaying = false,
    this.activeTrack,
    this.activeSegment,
    this.positionMs = 0,
    this.playbackSpeed = 1.0,
    this.sleepTimer = SleepTimerOption.off,
    this.statusNotice,
  });

  final bool isPlaying;
  final AudioTrack? activeTrack;
  final AudioSegmentRef? activeSegment;
  final int positionMs;
  final double playbackSpeed;
  final SleepTimerOption sleepTimer;
  final String? statusNotice;

  bool get hasActiveSession => activeTrack != null;

  AudioPlaybackState copyWith({
    bool? isPlaying,
    AudioTrack? activeTrack,
    AudioSegmentRef? activeSegment,
    int? positionMs,
    double? playbackSpeed,
    SleepTimerOption? sleepTimer,
    String? statusNotice,
    bool clearNotice = false,
  }) {
    return AudioPlaybackState(
      isPlaying: isPlaying ?? this.isPlaying,
      activeTrack: activeTrack ?? this.activeTrack,
      activeSegment: activeSegment ?? this.activeSegment,
      positionMs: positionMs ?? this.positionMs,
      playbackSpeed: playbackSpeed ?? this.playbackSpeed,
      sleepTimer: sleepTimer ?? this.sleepTimer,
      statusNotice: clearNotice ? null : (statusNotice ?? this.statusNotice),
    );
  }
}

/// ISP Port: Read-only lookup of licensed audio tracks and sentence-synced passage segments.
abstract interface class AudioCatalogPort {
  Future<Result<AudioTrack, DomainFailure>> getTrackById(String trackId);

  Future<Result<AudioSegmentRef, DomainFailure>> getSegmentForPassage(
    PassageId passageId,
  );

  Future<Result<List<AudioSegmentRef>, DomainFailure>> getSegmentsForTrack(
    String trackId,
  );
}

/// ISP Port: Controls playback with 0.75-2.0x speed, 15s rewind, sleep timer, and passage sync.
abstract interface class AudioPlaybackPort {
  AudioPlaybackState get currentState;
  Stream<AudioPlaybackState> get stateStream;

  Future<Result<void, DomainFailure>> playFromPassage(PassageId passageId);
  Future<Result<void, DomainFailure>> togglePlayPause();
  Future<Result<void, DomainFailure>> rewind15Seconds();
  Future<Result<void, DomainFailure>> setPlaybackSpeed(double speed);
  Future<Result<void, DomainFailure>> setSleepTimer(SleepTimerOption option);
  Future<Result<void, DomainFailure>> seekToPositionMs(int positionMs);
  Future<Result<void, DomainFailure>> pause();
  Future<Result<void, DomainFailure>> stop();
}
