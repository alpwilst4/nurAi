import { createHash } from 'node:crypto';

export interface PronunciationRule {
  readonly term: string;
  readonly alias_for_tts: string;
  readonly lang: string;
  readonly expert_id: string;
}

export interface PronunciationLexicon {
  readonly version: string;
  readonly rules: readonly PronunciationRule[];
}

export const DEFAULT_OTTOMAN_TR_LEXICON: PronunciationLexicon = {
  version: 'tr-ottoman-lex-2026.12.1',
  rules: [
    { term: "ye's", alias_for_tts: 'yeis', lang: 'tr', expert_id: 'dil-uzmani-1' },
    { term: 'Şuâlar', alias_for_tts: 'Şualar', lang: 'tr', expert_id: 'dil-uzmani-1' },
    { term: 'Lâhika', alias_for_tts: 'Lahika', lang: 'tr', expert_id: 'dil-uzmani-1' },
    { term: 'İhlâs', alias_for_tts: 'İhlas', lang: 'tr', expert_id: 'dil-uzmani-1' },
  ],
};

/// Applies pronunciation aliases strictly to a temporary TTS input copy — NEVER mutating original_text.
export function renderSynthesisText(
  originalText: string,
  lexicon: PronunciationLexicon,
): string {
  let rendered = originalText;
  for (const rule of lexicon.rules) {
    const escaped = rule.term.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    rendered = rendered.replace(new RegExp(escaped, 'gi'), rule.alias_for_tts);
  }
  return rendered;
}

/// PDF Section 12.3 #5: Deterministic cache key so editing 1 sentence never regenerates the whole book.
export function computeSentenceAudioCacheKey(params: {
  readonly narratorId: string;
  readonly modelId: string;
  readonly speed: number;
  readonly lexiconVersion: string;
  readonly synthesisText: string;
}): string {
  const canonical = JSON.stringify({
    narratorId: params.narratorId,
    modelId: params.modelId,
    speed: params.speed.toFixed(2),
    lexiconVersion: params.lexiconVersion,
    synthesisText: params.synthesisText.trim(),
  });
  return createHash('sha256').update(canonical, 'utf8').digest('hex');
}
