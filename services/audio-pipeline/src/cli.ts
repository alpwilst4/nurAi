import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { planAudioBatch } from './application/plan_audio_chunks.ts';
import { DEFAULT_OTTOMAN_TR_LEXICON } from './domain/pronunciation_lexicon.ts';
import {
  ElevenLabsTtsClient,
  type SynthesizedClip,
} from './infrastructure/elevenlabs_tts_client.ts';
import { packageChapterM4a } from './infrastructure/ffmpeg_m4a_packager.ts';

function parseArg(args: readonly string[], flag: string, fallback: string): string {
  const idx = args.indexOf(flag);
  if (idx >= 0 && idx + 1 < args.length) {
    return args[idx + 1]!;
  }
  return fallback;
}

async function main(): Promise<void> {
  const args = process.argv.slice(2);
  const command = args[0] && !args[0].startsWith('--') ? args[0] : 'plan';

  const here = dirname(fileURLToPath(import.meta.url));
  const defaultFixture = resolve(
    here,
    '../../corpus-packager/fixtures/synthetic_corpus.json',
  );
  const inputPath = resolve(parseArg(args, '--input', defaultFixture));
  const bundle = JSON.parse(readFileSync(inputPath, 'utf8')) as {
    pack_id?: string;
    passages: Array<{
      passage_id: string;
      edition_id: string;
      chapter_path: string;
      original_text: string;
      speaker_role: string;
    }>;
  };

  const narratorId = parseArg(args, '--narrator-id', 'tr-licensed-narrator-01');
  const modelId = parseArg(args, '--model-id', 'eleven_turbo_v2_5');

  if (command === 'plan') {
    const plan = planAudioBatch({
      narratorId,
      modelId,
      lexicon: DEFAULT_OTTOMAN_TR_LEXICON,
      existingCacheKeys: new Set(),
      segments: bundle.passages.map((p) => ({
        passage_id: p.passage_id,
        text: p.original_text,
        speaker_role: p.speaker_role,
      })),
    });

    console.log(
      JSON.stringify(
        {
          status: 'ok',
          mode: 'plan',
          chunks: plan.chunks.length,
          totalBillableTtsChars: plan.total_billable_tts_chars,
          skippedUnverifiedSacred: plan.skipped_sacred_count,
          cacheHits: plan.cache_hit_count,
          estimatedTurboUsd: plan.estimated_turbo_usd,
        },
        null,
        2,
      ),
    );
    return;
  }

  if (command === 'synthesize') {
    const apiKey = process.env.ELEVENLABS_API_KEY ?? '';
    const voiceId = parseArg(args, '--voice-id', process.env.ELEVENLABS_VOICE_ID ?? '');
    if (!apiKey || !voiceId) {
      throw new Error(
        'Live synthesis requires ELEVENLABS_API_KEY env var and --voice-id (or ELEVENLABS_VOICE_ID).',
      );
    }

    const outDir = resolve(parseArg(args, '--out', resolve(here, '../out/audio')));
    const cacheDir = join(outDir, 'sentence_cache');
    mkdirSync(cacheDir, { recursive: true });

    const client = new ElevenLabsTtsClient({
      apiKey,
      voiceId,
      modelId,
      narratorId,
    });

    const synthesized: SynthesizedClip[] = [];
    let skippedSacred = 0;

    for (const p of bundle.passages) {
      const clip = await client.synthesizePassage({
        segment: {
          passage_id: p.passage_id,
          text: p.original_text,
          speaker_role: p.speaker_role,
        },
        lexicon: DEFAULT_OTTOMAN_TR_LEXICON,
        cacheDir,
      });
      if (clip === null) {
        skippedSacred++;
      } else {
        synthesized.push(clip);
      }
    }

    const editionId = bundle.passages[0]?.edition_id ?? 'ED-TR-01';
    const chapterPath = bundle.passages[0]?.chapter_path ?? 'Bölüm 1';
    const trackId = `${bundle.pack_id ?? 'pack'}-TRACK-001`;
    const packaged = packageChapterM4a({
      trackId,
      editionId,
      chapterPath,
      narratorName: narratorId,
      sourceType: 'tts_verified',
      r2Prefix: `audio/${editionId}`,
      clips: synthesized.map((c) => ({
        passage_id: c.passage_id,
        clip_path: c.clip_path,
        sacred_text_verified: true,
      })),
      outDir: join(outDir, 'tracks'),
    });

    const manifestOut = join(outDir, 'audio_catalog_patch.json');
    writeFileSync(
      manifestOut,
      `${JSON.stringify(
        {
          audio_tracks: [packaged.track],
          audio_segments: packaged.segments,
          skipped_unverified_sacred: skippedSacred,
        },
        null,
        2,
      )}\n`,
      'utf8',
    );

    console.log(
      JSON.stringify(
        {
          status: 'ok',
          mode: 'synthesize',
          track_m4a: packaged.track.local_m4a_path,
          duration_ms: packaged.track.duration_ms,
          segments: packaged.segments.length,
          skipped_unverified_sacred: skippedSacred,
          audio_catalog_patch: manifestOut,
        },
        null,
        2,
      ),
    );
    return;
  }

  throw new Error(`Unknown command: ${command}. Use "plan" or "synthesize".`);
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : String(err));
  process.exit(1);
});
