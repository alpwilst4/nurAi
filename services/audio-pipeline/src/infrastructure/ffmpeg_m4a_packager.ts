import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

export interface ChapterClipInput {
  readonly passage_id: string;
  readonly clip_path: string;
  readonly sacred_text_verified: boolean;
}

export interface PackagedAudioTrack {
  readonly track_id: string;
  readonly edition_id: string;
  readonly chapter_path: string;
  readonly narrator_name: string;
  readonly source_type: 'human_licensed' | 'tts_verified';
  readonly bitrate_kbps: 48;
  readonly duration_ms: number;
  readonly file_sha256: string;
  readonly r2_object_key: string;
  readonly local_m4a_path: string;
}

export interface PackagedAudioSegment {
  readonly segment_id: string;
  readonly track_id: string;
  readonly passage_id: string;
  readonly start_ms: number;
  readonly end_ms: number;
  readonly sacred_text_verified: boolean;
}

export interface FfmpegRunnerPort {
  probeDurationMs(filePath: string): number;
  concatTo48KbpsM4a(concatListFilePath: string, outputM4aPath: string): void;
}

export class SystemFfmpegRunner implements FfmpegRunnerPort {
  probeDurationMs(filePath: string): number {
    const out = execFileSync(
      'ffprobe',
      [
        '-v',
        'error',
        '-show_entries',
        'format=duration',
        '-of',
        'default=noprint_wrappers=1:nokey=1',
        filePath,
      ],
      { encoding: 'utf8' },
    ).trim();
    const sec = Number.parseFloat(out);
    if (!Number.isFinite(sec) || sec <= 0) {
      throw new Error(`Invalid audio duration from ffprobe for ${filePath}: ${out}`);
    }
    return Math.round(sec * 1000);
  }

  concatTo48KbpsM4a(concatListFilePath: string, outputM4aPath: string): void {
    execFileSync(
      'ffmpeg',
      [
        '-y',
        '-f',
        'concat',
        '-safe',
        '0',
        '-i',
        concatListFilePath,
        '-c:a',
        'aac',
        '-b:a',
        '48k',
        '-ac',
        '1',
        '-ar',
        '24000',
        '-movflags',
        '+faststart',
        outputM4aPath,
      ],
      { stdio: 'pipe' },
    );
  }
}

/// Concatenates sentence audio clips into a single 48 kbps AAC-LC M4A chapter file
/// and computes exact millisecond passage timestamps for synchronized reading/listening.
export function packageChapterM4a(params: {
  readonly trackId: string;
  readonly editionId: string;
  readonly chapterPath: string;
  readonly narratorName: string;
  readonly sourceType: 'human_licensed' | 'tts_verified';
  readonly r2Prefix: string;
  readonly clips: readonly ChapterClipInput[];
  readonly outDir: string;
  readonly ffmpeg?: FfmpegRunnerPort;
}): {
  readonly track: PackagedAudioTrack;
  readonly segments: readonly PackagedAudioSegment[];
} {
  if (params.clips.length === 0) {
    throw new Error('Cannot package an empty clip list into an M4A chapter.');
  }

  const runner = params.ffmpeg ?? new SystemFfmpegRunner();
  mkdirSync(params.outDir, { recursive: true });

  const segments: PackagedAudioSegment[] = [];
  let cursorMs = 0;
  const concatLines: string[] = [];

  for (let i = 0; i < params.clips.length; i++) {
    const clip = params.clips[i]!;
    const durationMs = runner.probeDurationMs(clip.clip_path);
    const startMs = cursorMs;
    const endMs = startMs + durationMs;
    cursorMs = endMs;

    const escapedPath = clip.clip_path.replaceAll("'", "'\\''");
    concatLines.push(`file '${escapedPath}'`);
    segments.push({
      segment_id: `${params.trackId}-SEG-${String(i + 1).padStart(4, '0')}`,
      track_id: params.trackId,
      passage_id: clip.passage_id,
      start_ms: startMs,
      end_ms: endMs,
      sacred_text_verified: clip.sacred_text_verified,
    });
  }

  const concatListPath = join(params.outDir, `${params.trackId}.concat.txt`);
  writeFileSync(concatListPath, `${concatLines.join('\n')}\n`, 'utf8');

  const outM4aPath = join(params.outDir, `${params.trackId}.m4a`);
  runner.concatTo48KbpsM4a(concatListPath, outM4aPath);

  const fileSha = createHash('sha256')
    .update(readFileSync(outM4aPath))
    .digest('hex');
  const cleanPrefix = params.r2Prefix.replace(/^\/+|\/+$/g, '');

  return {
    track: {
      track_id: params.trackId,
      edition_id: params.editionId,
      chapter_path: params.chapterPath,
      narrator_name: params.narratorName,
      source_type: params.sourceType,
      bitrate_kbps: 48,
      duration_ms: cursorMs,
      file_sha256: fileSha,
      r2_object_key: `${cleanPrefix}/${params.trackId}.m4a`,
      local_m4a_path: outM4aPath,
    },
    segments,
  };
}
