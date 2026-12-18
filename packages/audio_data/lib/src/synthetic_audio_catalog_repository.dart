import 'package:audio_domain/audio_domain.dart';
import 'package:core_domain/core_domain.dart';

/// Synthetic in-memory audio catalog for unit/widget tests matching SyntheticCorpusRepository.
final class SyntheticAudioCatalogRepository implements AudioCatalogPort {
  SyntheticAudioCatalogRepository();

  final Map<String, AudioTrack> _tracks = <String, AudioTrack>{
    'TRK-SYN-001': AudioTrack(
      trackId: 'TRK-SYN-001',
      editionId: 'SYN-ED-TR-2026',
      chapterPath: 'Yeis ve Ümit · Sabır Bölümü',
      narratorName: 'İzinli İnsan Kaydı (Sentetik Test)',
      sourceType: AudioSourceType.humanLicensed,
      bitrateKbps: 48,
      durationMs: 120000,
      fileSha256: Sha256Hex('a' * 64),
      r2ObjectKey: 'audio/tr/SYN-ED-TR-2026/trk-syn-001.m4a',
    ),
    'TRK-SYN-002': AudioTrack(
      trackId: 'TRK-SYN-002',
      editionId: 'SYN-ED-TR-2026',
      chapterPath: 'Tevekkül ve Rızık Bölümü',
      narratorName: 'İzinli İnsan Kaydı (Sentetik Test)',
      sourceType: AudioSourceType.humanLicensed,
      bitrateKbps: 48,
      durationMs: 90000,
      fileSha256: Sha256Hex('b' * 64),
      r2ObjectKey: 'audio/tr/SYN-ED-TR-2026/trk-syn-002.m4a',
    ),
  };

  late final List<AudioSegmentRef> _segments = <AudioSegmentRef>[
    AudioSegmentRef(
      segmentId: 'SEG-SYN-001',
      trackId: 'TRK-SYN-001',
      passageId: PassageId('SYN-TR-YEIS-001'),
      startMs: 0,
      endMs: 45000,
      sacredTextVerified: true,
    ),
    AudioSegmentRef(
      segmentId: 'SEG-SYN-002',
      trackId: 'TRK-SYN-001',
      passageId: PassageId('SYN-TR-SABR-002'),
      startMs: 45001,
      endMs: 120000,
      sacredTextVerified: true,
    ),
    AudioSegmentRef(
      segmentId: 'SEG-SYN-003',
      trackId: 'TRK-SYN-002',
      passageId: PassageId('SYN-TR-RIZK-003'),
      startMs: 0,
      endMs: 90000,
      sacredTextVerified: true,
    ),
    // R45 test fixture: unverified sacred Arabic verse
    AudioSegmentRef(
      segmentId: 'SEG-UNVERIFIED-SACRED',
      trackId: 'TRK-SYN-001',
      passageId: PassageId('SYN-UNVERIFIED-VERSE'),
      startMs: 10000,
      endMs: 20000,
      sacredTextVerified: false,
      requiresHumanRecitation: true,
    ),
  ];

  @override
  Future<Result<AudioTrack, DomainFailure>> getTrackById(String trackId) async {
    final track = _tracks[trackId];
    if (track == null) {
      return FailureResult<AudioTrack, DomainFailure>(
        CorpusNotFoundFailure('Audio track not found: $trackId'),
      );
    }
    return Success<AudioTrack, DomainFailure>(track);
  }

  @override
  Future<Result<AudioSegmentRef, DomainFailure>> getSegmentForPassage(
    PassageId passageId,
  ) async {
    for (final seg in _segments) {
      if (seg.passageId == passageId) {
        return Success<AudioSegmentRef, DomainFailure>(seg);
      }
    }
    return FailureResult<AudioSegmentRef, DomainFailure>(
      CorpusNotFoundFailure('No audio segment for $passageId'),
    );
  }

  @override
  Future<Result<List<AudioSegmentRef>, DomainFailure>> getSegmentsForTrack(
    String trackId,
  ) async {
    final list = _segments
        .where((s) => s.trackId == trackId)
        .toList(growable: false);
    return Success<List<AudioSegmentRef>, DomainFailure>(list);
  }
}
