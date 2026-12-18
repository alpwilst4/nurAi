import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import {
  computeSentenceAudioCacheKey,
  renderSynthesisText,
  type PronunciationLexicon,
} from '../domain/pronunciation_lexicon.ts';
import {
  classifySegmentForAudio,
  type TaggedAudioSegmentInput,
} from '../domain/segment_tagger.ts';

export interface SynthesizedClip {
  readonly passage_id: string;
  readonly cache_key: string;
  readonly clip_path: string;
  readonly cached: boolean;
  readonly billable_chars: number;
}

export interface ElevenLabsConfig {
  readonly apiKey: string;
  readonly voiceId: string;
  readonly modelId: string;
  readonly narratorId: string;
  readonly baseUrl?: string;
  readonly maxRetries?: number;
}

export type FetchLike = (
  url: string,
  init?: RequestInit,
) => Promise<{
  readonly ok: boolean;
  readonly status: number;
  arrayBuffer(): Promise<ArrayBuffer>;
  text(): Promise<string>;
}>;

/// Deterministic sentence-cached ElevenLabs TTS client with R45 sacred-text blocker.
/// Never synthesizes unverified Quranic verses or sacred prayers and never re-bills cached clips.
export class ElevenLabsTtsClient {
  readonly #config: ElevenLabsConfig;
  readonly #fetchImpl: FetchLike;

  constructor(config: ElevenLabsConfig, fetchImpl?: FetchLike) {
    this.#config = config;
    this.#fetchImpl = fetchImpl ?? (globalThis.fetch as unknown as FetchLike);
  }

  async synthesizePassage(params: {
    readonly segment: TaggedAudioSegmentInput;
    readonly lexicon: PronunciationLexicon;
    readonly cacheDir: string;
  }): Promise<SynthesizedClip | null> {
    const decision = classifySegmentForAudio(params.segment);
    if (decision.block_reason || decision.requiresHumanRecitation) {
      // R45 hard safety gate: never call external TTS for sacred Quranic text
      return null;
    }

    const synthesisText = renderSynthesisText(
      params.segment.text,
      params.lexicon,
    );
    const cacheKey = computeSentenceAudioCacheKey({
      narratorId: this.#config.narratorId,
      modelId: this.#config.modelId,
      speed: 1.0,
      lexiconVersion: params.lexicon.version,
      synthesisText,
    });

    mkdirSync(params.cacheDir, { recursive: true });
    const clipPath = join(params.cacheDir, `${cacheKey}.mp3`);
    if (existsSync(clipPath)) {
      return {
        passage_id: params.segment.passage_id,
        cache_key: cacheKey,
        clip_path: clipPath,
        cached: true,
        billable_chars: 0,
      };
    }

    if (!this.#config.apiKey.trim()) {
      throw new Error(
        'ELEVENLABS_API_KEY is required when cache miss occurs during live synthesis.',
      );
    }

    const baseUrl = (
      this.#config.baseUrl ?? 'https://api.elevenlabs.io/v1'
    ).replace(/\/$/, '');
    const url = `${baseUrl}/text-to-speech/${encodeURIComponent(this.#config.voiceId)}`;
    const maxRetries = this.#config.maxRetries ?? 3;

    let lastStatus = 0;
    let lastError = '';
    for (let attempt = 0; attempt <= maxRetries; attempt++) {
      const response = await this.#fetchImpl(url, {
        method: 'POST',
        headers: {
          'xi-api-key': this.#config.apiKey,
          'Content-Type': 'application/json',
          Accept: 'audio/mpeg',
        },
        body: JSON.stringify({
          text: synthesisText,
          model_id: this.#config.modelId,
          output_format: 'mp3_44100_128',
          voice_settings: {
            stability: 0.65,
            similarity_boost: 0.78,
            style: 0.1,
            use_speaker_boost: true,
          },
        }),
      });

      if (response.ok) {
        const bytes = new Uint8Array(await response.arrayBuffer());
        writeFileSync(clipPath, bytes);
        return {
          passage_id: params.segment.passage_id,
          cache_key: cacheKey,
          clip_path: clipPath,
          cached: false,
          billable_chars: synthesisText.length,
        };
      }

      lastStatus = response.status;
      lastError = await response.text();
      if (response.status !== 429 && response.status < 500) {
        break;
      }
      await new Promise((r) => setTimeout(r, 25 * (attempt + 1)));
    }

    throw new Error(
      `ElevenLabs TTS failed (HTTP ${lastStatus}): ${lastError.slice(0, 200)}`,
    );
  }
}

export function scanExistingCacheKeys(cacheDir: string): Set<string> {
  const keys = new Set<string>();
  if (!existsSync(cacheDir)) return keys;
  const manifestPath = join(cacheDir, 'cache_index.json');
  if (existsSync(manifestPath)) {
    const list = JSON.parse(readFileSync(manifestPath, 'utf8')) as string[];
    for (const k of list) keys.add(k);
  }
  return keys;
}
