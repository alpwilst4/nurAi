import {
  computeSentenceAudioCacheKey,
  renderSynthesisText,
  type PronunciationLexicon,
} from '../domain/pronunciation_lexicon.ts';
import {
  classifySegmentForAudio,
  type TaggedAudioSegmentInput,
} from '../domain/segment_tagger.ts';

export interface PlannedSegment {
  readonly passage_id: string;
  readonly start_ms: number;
  readonly end_ms: number;
  readonly cache_key: string;
  readonly reused_from_cache: boolean;
  readonly source_mode: 'human_licensed' | 'tts_verified' | 'skipped_unverified_sacred';
  readonly billable_chars: number;
}

export interface PlannedTrackChunk {
  readonly chunk_index: number;
  readonly codec: 'aac_lc_m4a';
  readonly bitrate_kbps: 48;
  readonly duration_ms: number;
  readonly estimated_bytes: number;
  readonly segments: readonly PlannedSegment[];
}

export interface AudioBatchPlan {
  readonly chunks: readonly PlannedTrackChunk[];
  readonly total_billable_tts_chars: number;
  readonly skipped_sacred_count: number;
  readonly cache_hit_count: number;
  readonly estimated_turbo_usd: number;
}

/// Plans 5-10 min AAC-LC 48 kbps chunks with sentence-level timestamps without cutting mid-passage.
export function planAudioBatch(params: {
  readonly segments: readonly TaggedAudioSegmentInput[];
  readonly narratorId: string;
  readonly modelId: string;
  readonly lexicon: PronunciationLexicon;
  readonly existingCacheKeys: ReadonlySet<string>;
  readonly maxChunkDurationMs?: number;
  readonly wordsPerMinute?: number;
}): AudioBatchPlan {
  const maxChunkMs = params.maxChunkDurationMs ?? 600_000; // 10 min default (PDF Section 12.3)
  const wpm = params.wordsPerMinute ?? 130;

  const chunks: PlannedTrackChunk[] = [];
  let currentSegments: PlannedSegment[] = [];
  let currentCursorMs = 0;
  let totalBillableChars = 0;
  let skippedSacredCount = 0;
  let cacheHitCount = 0;

  const flushChunk = () => {
    if (currentSegments.length === 0) return;
    const durationMs = currentCursorMs;
    const estimatedBytes = Math.round((durationMs / 1000) * (48_000 / 8));
    chunks.push({
      chunk_index: chunks.length,
      codec: 'aac_lc_m4a',
      bitrate_kbps: 48,
      duration_ms: durationMs,
      estimated_bytes: estimatedBytes,
      segments: currentSegments,
    });
    currentSegments = [];
    currentCursorMs = 0;
  };

  for (const input of params.segments) {
    const decision = classifySegmentForAudio(input);
    const words = input.text.trim().split(/\s+/).filter(Boolean).length;
    const estDurationMs = Math.max(1500, Math.round((words / wpm) * 60_000));

    if (currentCursorMs > 0 && currentCursorMs + estDurationMs > maxChunkMs) {
      flushChunk();
    }

    if (decision.block_reason) {
      skippedSacredCount++;
      currentSegments.push({
        passage_id: input.passage_id,
        start_ms: currentCursorMs,
        end_ms: currentCursorMs,
        cache_key: '',
        reused_from_cache: false,
        source_mode: 'skipped_unverified_sacred',
        billable_chars: 0,
      });
      continue;
    }

    const synthesisText = renderSynthesisText(input.text, params.lexicon);
    const cacheKey = computeSentenceAudioCacheKey({
      narratorId: params.narratorId,
      modelId: params.modelId,
      speed: 1.0,
      lexiconVersion: params.lexicon.version,
      synthesisText,
    });
    const isHuman = decision.requiresHumanRecitation;
    const reused = !isHuman && params.existingCacheKeys.has(cacheKey);
    if (reused) cacheHitCount++;

    const billableChars = isHuman || reused ? 0 : synthesisText.length;
    totalBillableChars += billableChars;

    const startMs = currentCursorMs;
    const endMs = startMs + estDurationMs;
    currentCursorMs = endMs;

    currentSegments.push({
      passage_id: input.passage_id,
      start_ms: startMs,
      end_ms: endMs,
      cache_key: cacheKey,
      reused_from_cache: reused,
      source_mode: isHuman ? 'human_licensed' : 'tts_verified',
      billable_chars: billableChars,
    });
  }

  flushChunk();

  // $40 / 1M chars ElevenLabs v4 Turbo reference rate with 15% retry margin
  const estimatedTurboUsd = Number(
    ((totalBillableChars * 1.15 * 40) / 1_000_000).toFixed(4),
  );

  return {
    chunks,
    total_billable_tts_chars: totalBillableChars,
    skipped_sacred_count: skippedSacredCount,
    cache_hit_count: cacheHitCount,
    estimated_turbo_usd: estimatedTurboUsd,
  };
}
