import assert from 'node:assert/strict';
import test from 'node:test';
import { planAudioBatch } from '../src/application/plan_audio_chunks.ts';
import {
  computeSentenceAudioCacheKey,
  DEFAULT_OTTOMAN_TR_LEXICON,
  renderSynthesisText,
} from '../src/domain/pronunciation_lexicon.ts';
import { classifySegmentForAudio } from '../src/domain/segment_tagger.ts';

test('R45: forbids automated TTS on unverified Arabic text and permits verified human recitation', () => {
  const unverified = classifySegmentForAudio({
    passage_id: 'P-AR-1',
    text: 'بسم الله الرحمن الرحيم',
    speaker_role: 'author',
  });
  assert.equal(unverified.allow_automated_tts, false);
  assert.equal(unverified.requires_human_recitation, true);
  assert.ok(unverified.block_reason);

  const verifiedHuman = classifySegmentForAudio({
    passage_id: 'P-AR-2',
    text: 'بسم الله الرحمن الرحيم',
    speaker_role: 'quran_verse',
    expert_verified_recitation_uri: 'human/basmala-verified.wav',
  });
  assert.equal(verifiedHuman.allow_automated_tts, false);
  assert.equal(verifiedHuman.kind, 'quran_verse_verified');
  assert.equal(verifiedHuman.block_reason, undefined);
});

test('reuses cached unchanged sentences so updating 1 passage avoids full book re-synthesis', () => {
  const text1 = "Ye's insanın azmini kıran bir engeldir.";
  const synth1 = renderSynthesisText(text1, DEFAULT_OTTOMAN_TR_LEXICON);
  assert.equal(synth1, 'yeis insanın azmini kıran bir engeldir.');

  const existingKey = computeSentenceAudioCacheKey({
    narratorId: 'tr-narrator-1',
    modelId: 'eleven-v4-turbo',
    speed: 1.0,
    lexiconVersion: DEFAULT_OTTOMAN_TR_LEXICON.version,
    synthesisText: synth1,
  });

  const plan = planAudioBatch({
    narratorId: 'tr-narrator-1',
    modelId: 'eleven-v4-turbo',
    lexicon: DEFAULT_OTTOMAN_TR_LEXICON,
    existingCacheKeys: new Set([existingKey]),
    segments: [
      { passage_id: 'P1', text: text1, speaker_role: 'author' },
      { passage_id: 'P2', text: 'Yeni eklenen ikinci cümle.', speaker_role: 'author' },
      { passage_id: 'P3', text: 'الحمد لله رب العالمين', speaker_role: 'quran_verse' },
    ],
  });

  assert.equal(plan.cache_hit_count, 1);
  assert.equal(plan.skipped_sacred_count, 1);
  assert.equal(plan.total_billable_tts_chars, 'Yeni eklenen ikinci cümle.'.length);
  assert.equal(plan.chunks.length, 1);
  assert.equal(plan.chunks[0]?.bitrate_kbps, 48);
});
