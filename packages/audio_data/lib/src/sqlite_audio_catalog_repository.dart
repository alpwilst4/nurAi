import 'package:audio_domain/audio_domain.dart';
import 'package:core_domain/core_domain.dart';
import 'package:sqlite3/sqlite3.dart';

/// Read-only SQLite adapter reading `audio_tracks` and `audio_segments` directly from corpus_pack.db.
final class SqliteAudioCatalogRepository implements AudioCatalogPort {
  SqliteAudioCatalogRepository._(this._db);

  factory SqliteAudioCatalogRepository.openReadOnly(String dbPath) {
    return SqliteAudioCatalogRepository._(
      sqlite3.open(dbPath, mode: OpenMode.readOnly),
    );
  }

  final Database _db;

  void close() => _db.dispose();

  @override
  Future<Result<AudioTrack, DomainFailure>> getTrackById(String trackId) async {
    try {
      final rows = _db.select(
        '''
        SELECT t.*
        FROM audio_tracks t
        JOIN rights_matrix r ON r.edition_id = t.edition_id
        WHERE t.track_id = ? AND r.allow_display = 1
        LIMIT 1
        ''',
        <Object?>[trackId],
      );
      if (rows.isEmpty) {
        return FailureResult<AudioTrack, DomainFailure>(
          CorpusNotFoundFailure('Audio track not found: $trackId'),
        );
      }
      return Success<AudioTrack, DomainFailure>(_mapTrack(rows.first));
    } catch (e) {
      return FailureResult<AudioTrack, DomainFailure>(
        CorpusNotFoundFailure('SQLite audio track lookup failed: $e'),
      );
    }
  }

  @override
  Future<Result<AudioSegmentRef, DomainFailure>> getSegmentForPassage(
    PassageId passageId,
  ) async {
    try {
      final rows = _db.select(
        '''
        SELECT s.*, p.speaker_role
        FROM audio_segments s
        JOIN passages p ON p.passage_id = s.passage_id
        WHERE s.passage_id = ?
        ORDER BY s.start_ms ASC
        LIMIT 1
        ''',
        <Object?>[passageId.value],
      );
      if (rows.isEmpty) {
        return FailureResult<AudioSegmentRef, DomainFailure>(
          CorpusNotFoundFailure('No audio segment mapped for passage $passageId'),
        );
      }
      return Success<AudioSegmentRef, DomainFailure>(_mapSegment(rows.first));
    } catch (e) {
      return FailureResult<AudioSegmentRef, DomainFailure>(
        CorpusNotFoundFailure('SQLite audio segment lookup failed: $e'),
      );
    }
  }

  @override
  Future<Result<List<AudioSegmentRef>, DomainFailure>> getSegmentsForTrack(
    String trackId,
  ) async {
    try {
      final rows = _db.select(
        '''
        SELECT s.*, p.speaker_role
        FROM audio_segments s
        JOIN passages p ON p.passage_id = s.passage_id
        WHERE s.track_id = ?
        ORDER BY s.start_ms ASC
        ''',
        <Object?>[trackId],
      );
      return Success<List<AudioSegmentRef>, DomainFailure>(
        rows.map(_mapSegment).toList(growable: false),
      );
    } catch (e) {
      return FailureResult<List<AudioSegmentRef>, DomainFailure>(
        CorpusNotFoundFailure('SQLite track segments lookup failed: $e'),
      );
    }
  }

  AudioTrack _mapTrack(Row row) {
    return AudioTrack(
      trackId: row['track_id'] as String,
      editionId: row['edition_id'] as String,
      chapterPath: row['chapter_path'] as String,
      narratorName: row['narrator_name'] as String,
      sourceType: (row['source_type'] as String) == 'human_licensed'
          ? AudioSourceType.humanLicensed
          : AudioSourceType.ttsVerified,
      bitrateKbps: row['bitrate_kbps'] as int,
      durationMs: row['duration_ms'] as int,
      fileSha256: Sha256Hex(row['file_sha256'] as String),
      r2ObjectKey: row['r2_object_key'] as String,
    );
  }

  AudioSegmentRef _mapSegment(Row row) {
    final role = (row['speaker_role'] as String?) ?? 'author';
    final isSacred = role == 'quran_verse' || role == 'prayer';
    return AudioSegmentRef(
      segmentId: row['segment_id'] as String,
      trackId: row['track_id'] as String,
      passageId: PassageId(row['passage_id'] as String),
      startMs: row['start_ms'] as int,
      endMs: row['end_ms'] as int,
      sacredTextVerified: (row['sacred_text_verified'] as int) == 1,
      requiresHumanRecitation: isSacred,
    );
  }
}
