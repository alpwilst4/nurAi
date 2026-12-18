import 'dart:io';

import 'package:audio_data/audio_data.dart';
import 'package:audio_domain/audio_domain.dart';
import 'package:core_domain/core_domain.dart';
import 'package:test/test.dart';

void main() {
  late AudioPlaybackController controller;
  late SimulatedPlatformAudioDriver driver;

  setUp(() {
    driver = SimulatedPlatformAudioDriver();
    controller = AudioPlaybackController(
      catalog: SyntheticAudioCatalogRepository(),
      driver: driver,
    );
  });

  tearDown(() async {
    await controller.dispose();
  });

  test('plays from passage, clamps speed (0.75-2.0x), rewinds 15s, and syncs active passage on seek', () async {
    final playRes = await controller.playFromPassage(PassageId('SYN-TR-SABR-002'));
    expect(playRes.isSuccess, isTrue);
    expect(controller.currentState.isPlaying, isTrue);
    expect(controller.currentState.positionMs, 45001);
    expect(controller.currentState.activeSegment?.passageId.value, 'SYN-TR-SABR-002');

    // Clamp out-of-range speed cleanly to [0.75, 2.0]
    await controller.setPlaybackSpeed(3.5);
    expect(controller.currentState.playbackSpeed, 2.0);
    await controller.setPlaybackSpeed(0.2);
    expect(controller.currentState.playbackSpeed, 0.75);

    // 15s rewind moves from 45001ms -> 30001ms -> automatically syncs back to SYN-TR-YEIS-001!
    await controller.rewind15Seconds();
    expect(controller.currentState.positionMs, 30001);
    expect(controller.currentState.activeSegment?.passageId.value, 'SYN-TR-YEIS-001');

    // Sleep timer state updates cleanly
    await controller.setSleepTimer(SleepTimerOption.minutes30);
    expect(controller.currentState.sleepTimer, SleepTimerOption.minutes30);
  });

  test('R45: blocks automated playback on unverified sacred verse segment', () async {
    final res = await controller.playFromPassage(PassageId('SYN-UNVERIFIED-VERSE'));
    expect(res.isFailure, isTrue);
    expect(controller.currentState.isPlaying, isFalse);
    expect(controller.currentState.statusNotice, contains('insan tilaveti'));
  });

  test('SqliteAudioCatalogRepository reads real audio_tracks and audio_segments from signed SQLite pack', () async {
    final dbPath = _resolveSyntheticPackPath();
    final sqliteCatalog = SqliteAudioCatalogRepository.openReadOnly(dbPath);
    addTearDown(sqliteCatalog.close);

    final segRes = await sqliteCatalog.getSegmentForPassage(
      PassageId('SYN-TR-YEIS-001'),
    );
    expect(segRes.isSuccess, isTrue);
    final seg = (segRes as Success<AudioSegmentRef, DomainFailure>).value;
    expect(seg.trackId, 'TRK-SYN-001');
    expect(seg.sacredTextVerified, isTrue);

    final trackRes = await sqliteCatalog.getTrackById(seg.trackId);
    expect(trackRes.isSuccess, isTrue);
    final track = (trackRes as Success<AudioTrack, DomainFailure>).value;
    expect(track.bitrateKbps, 48);
  });
}

String _resolveSyntheticPackPath() {
  var current = Directory.current;
  for (var i = 0; i < 4; i++) {
    final candidate = File(
      '${current.path}${Platform.pathSeparator}services${Platform.pathSeparator}corpus-packager${Platform.pathSeparator}out${Platform.pathSeparator}synthetic-tr-test-v1.db',
    );
    if (candidate.existsSync()) return candidate.path;
    current = current.parent;
  }
  throw StateError('synthetic-tr-test-v1.db not found.');
}
