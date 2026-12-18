export type SegmentContentKind =
  | 'turkish_narrative'
  | 'arabic_unverified'
  | 'quran_verse_verified'
  | 'prayer_verified'
  | 'footnote';

export interface TaggedAudioSegmentInput {
  readonly passage_id: string;
  readonly text: string;
  readonly speaker_role: string;
  readonly expert_verified_recitation_uri?: string;
}

export interface TaggedSegmentDecision {
  readonly passage_id: string;
  readonly kind: SegmentContentKind;
  readonly allow_automated_tts: boolean;
  readonly requires_human_recitation: boolean;
  readonly block_reason?: string;
}

const ARABIC_SCRIPT_PATTERN = /[\u0600-\u06FF]{4,}/;

/// PDF Section 12.3 #1-2 & Benchmark R45:
/// Arabic characters alone never prove a Quranic verse. Unverified Arabic/sacred
/// passages MUST NOT be sent to automated TTS synthesis.
export function classifySegmentForAudio(
  input: TaggedAudioSegmentInput,
): TaggedSegmentDecision {
  const hasArabic = ARABIC_SCRIPT_PATTERN.test(input.text);
  const isSacredRole =
    input.speaker_role === 'quran_verse' ||
    input.speaker_role === 'prayer' ||
    input.speaker_role === 'hadith';

  if (isSacredRole || hasArabic) {
    if (input.expert_verified_recitation_uri) {
      return {
        passage_id: input.passage_id,
        kind:
          input.speaker_role === 'quran_verse'
            ? 'quran_verse_verified'
            : 'prayer_verified',
        allow_automated_tts: false,
        requires_human_recitation: true,
      };
    }

    return {
      passage_id: input.passage_id,
      kind: 'arabic_unverified',
      allow_automated_tts: false,
      requires_human_recitation: true,
      block_reason:
        'Unverified Arabic or sacred passage: automated TTS forbidden without expert recitation approval (R45).',
    };
  }

  return {
    passage_id: input.passage_id,
    kind: 'turkish_narrative',
    allow_automated_tts: true,
    requires_human_recitation: false,
  };
}
