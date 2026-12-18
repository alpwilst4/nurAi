import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { DEFAULT_OTTOMAN_TR_LEXICON } from '../src/domain/pronunciation_lexicon.ts';
import {
  ElevenLabsTtsClient,
  type FetchLike,
} from '../src/infrastructure/elevenlabs_tts_client.ts';
import {
  packageChapterM4a,
  type FfmpegRunnerPort,
} from '../src/infrastructure/ffmpeg_m4a_packager.ts';

test('ElevenLabsTtsClient blocks unverified sacred text (R45), retries 429, and reuses SHA-256 disk cache', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'nurai-tts-test-'));
  try {
    let httpCalls = 0;
    const fakeFetch: FetchLike = async (_url, _init) => {
      httpCalls++;
      if (httpCalls === 1) {
        return {
          ok: false,
          status: 429,
          async arrayBuffer() {
            return new ArrayBuffer(0);
          },
          async text() {
            return 'rate_limited';
          },
        };
      }
      return {
        ok: true,
        status: 200,
        async arrayBuffer() {
          return new Uint8Array([0x49, 0x44, 0x33, 0x01, 0x02]).buffer;
        },
        async text() {
          return '';
        },
      };
    };

    const client = new ElevenLabsTtsClient(
      {
        apiKey: 'test-key',
        voiceId: 'voice-tr-1',
        modelId: 'eleven_turbo_v2_5',
        narratorId: 'narrator-1',
      },
      fakeFetch,
    );

    // 1. Sacred verse MUST be blocked BEFORE any HTTP call
    const blocked = await client.synthesizePassage({
      segment: {
        passage_id: 'P-AYET-1',
        text: 'Bismillahirrahmanirrahim',
        speaker_role: 'quran_verse',
      },
      lexicon: DEFAULT_OTTOMAN_TR_LEXICON,
      cacheDir: dir,
    });
    assert.equal(blocked, null);
    assert.equal(httpCalls, 0);

    // 2. Normal passage retries 429 once and succeeds on attempt 2
    const first = await client.synthesizePassage({
      segment: {
        passage_id: 'P-NORMAL-1',
        text: "Ye's en dehşetli bir hastalıktır.",
        speaker_role: 'author',
      },
      lexicon: DEFAULT_OTTOMAN_TR_LEXICON,
      cacheDir: dir,
    });
    assert.ok(first);
    assert.equal(first.cached, false);
    assert.equal(httpCalls, 2);

    // 3. Re-running same passage hits disk cache with 0 HTTP calls & 0 billable chars
    const second = await client.synthesizePassage({
      segment: {
        passage_id: 'P-NORMAL-1',
        text: "Ye's en dehşetli bir hastalıktır.",
        speaker_role: 'author',
      },
      lexicon: DEFAULT_OTTOMAN_TR_LEXICON,
      cacheDir: dir,
    });
    assert.ok(second);
    assert.equal(second.cached, true);
    assert.equal(second.billable_chars, 0);
    assert.equal(httpCalls, 2);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('packageChapterM4a computes exact millisecond timestamps and SHA-256 track digest', () => {
  const dir = mkdtempSync(join(tmpdir(), 'nurai-m4a-test-'));
  try {
    const clip1 = join(dir, 'c1.mp3');
    const clip2 = join(dir, 'c2.mp3');
    writeFileSync(clip1, 'clip1');
    writeFileSync(clip2, 'clip2');

    let capturedConcat = '';
    const fakeFfmpeg: FfmpegRunnerPort = {
      probeDurationMs(filePath) {
        return filePath.endsWith('c1.mp3') ? 4200 : 5800;
      },
      concatTo48KbpsM4a(concatListFilePath, outputM4aPath) {
        capturedConcat = readFileSync(concatListFilePath, 'utf8');
        writeFileSync(outputM4aPath, Buffer.from('FAKE-M4A-48KBPS-STREAM'));
      },
    };

    const res = packageChapterM4a({
      trackId: 'TRK-001',
      editionId: 'ED-TR-01',
      chapterPath: 'Yirmi Üçüncü Söz',
      narratorName: 'Test Narrator',
      sourceType: 'tts_verified',
      r2Prefix: 'audio/ED-TR-01',
      clips: [
        { passage_id: 'P-1', clip_path: clip1, sacred_text_verified: true },
        { passage_id: 'P-2', clip_path: clip2, sacred_text_verified: true },
      ],
      outDir: join(dir, 'out'),
      ffmpeg: fakeFfmpeg,
    });

    assert.equal(res.track.duration_ms, 10000);
    assert.equal(res.track.bitrate_kbps, 48);
    assert.equal(res.track.r2_object_key, 'audio/ED-TR-01/TRK-001.m4a');
    assert.equal(res.track.file_sha256.length, 64);
    assert.equal(res.segments.length, 2);
    assert.equal(res.segments[0]?.start_ms, 0);
    assert.equal(res.segments[0]?.end_ms, 4200);
    assert.equal(res.segments[1]?.start_ms, 4200);
    assert.equal(res.segments[1]?.end_ms, 10000);
    assert.ok(capturedConcat.includes('c1.mp3'));
    assert.ok(capturedConcat.includes('c2.mp3'));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
