import assert from 'node:assert/strict';
import test from 'node:test';
import type { PrivacySafeFeedbackReport } from '@nurai/shared-contracts';
import {
  SubmitFeedbackUseCase,
  type FeedbackSinkPort,
} from '../src/application/submit_feedback_use_case.ts';
import worker from '../src/infrastructure/worker.ts';

class RecordingSink implements FeedbackSinkPort {
  readonly saved: PrivacySafeFeedbackReport[] = [];
  async recordAccepted(report: PrivacySafeFeedbackReport): Promise<void> {
    this.saved.push(report);
  }
}

const VALID_PAYLOAD = {
  pack_version: '2026.12.1-tr',
  edition_id: 'SYN-ED-TR-2026',
  passage_id: 'SYN-TR-YEIS-001',
  issue_category: 'typo_ocr',
  app_version: '1.0.0',
  device_tier: 'tier6GbCompactLlm',
  short_technical_note: 'Sayfa 12 ikinci satirda tek harf eksik gorunuyor.',
};

test('accepts strict Zero-PII technical citation error report', async () => {
  const sink = new RecordingSink();
  const useCase = new SubmitFeedbackUseCase(sink);
  const res = await useCase.execute(VALID_PAYLOAD);

  assert.equal(res.status, 202);
  assert.equal(sink.saved.length, 1);
  assert.equal(sink.saved[0]?.passage_id, 'SYN-TR-YEIS-001');
});

test('rejects email, phone, TCKN, unexpected user_story field, or oversized note', async () => {
  const sink = new RecordingSink();
  const useCase = new SubmitFeedbackUseCase(sink);

  const cases: Record<string, unknown>[] = [
    { ...VALID_PAYLOAD, short_technical_note: 'Bana alp@example.com adresinden donun' },
    { ...VALID_PAYLOAD, short_technical_note: 'Telefonum +90 532 123 45 67 arayin' },
    { ...VALID_PAYLOAD, short_technical_note: 'TC 12345678901 ile basvurdum' },
    { ...VALID_PAYLOAD, user_story: 'Basimdan gecen ozel olay...' },
    { ...VALID_PAYLOAD, short_technical_note: 'a'.repeat(241) },
  ];

  for (const bad of cases) {
    const res = await useCase.execute(bad);
    assert.equal(res.status, 400);
  }
  assert.equal(sink.saved.length, 0);
});

test('worker /health and POST /v1/feedback use UUID object keys in R2', async () => {
  const health = await worker.fetch(new Request('https://feedback.nurai.app/health'));
  assert.equal(health.status, 200);
  const healthBody = (await health.json()) as { status: string; service: string };
  assert.equal(healthBody.status, 'ok');
  assert.equal(healthBody.service, 'feedback-intake-worker');

  const storedKeys: string[] = [];
  const res = await worker.fetch(
    new Request('https://feedback.nurai.app/v1/feedback', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(VALID_PAYLOAD),
    }),
    {
      FEEDBACK_ARCHIVE_R2: {
        put: async (key: string) => {
          storedKeys.push(key);
        },
      },
    },
  );
  assert.equal(res.status, 202);
  assert.equal(storedKeys.length, 1);
  assert.match(
    storedKeys[0]!,
    /^feedback\/\d{4}-\d{2}-\d{2}\/typo_ocr\/[0-9a-f-]{36}\.json$/,
  );
});
