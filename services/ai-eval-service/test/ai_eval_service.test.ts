import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import {
  computeNdcgAtK,
  computeRecallAtK,
  evaluateEmbeddingPromotionGate,
  evaluateReleaseGate,
  evaluateSftPromotionGate,
  type EvalCase,
} from '../src/domain/metrics.ts';

const here = dirname(fileURLToPath(import.meta.url));
const datasetPath = resolve(here, '../datasets/dev_benchmark_r01_r64.json');

test('loads complete 64-question benchmark suite R01..R64 without duplicate IDs', () => {
  const cases = JSON.parse(readFileSync(datasetPath, 'utf8')) as EvalCase[];
  assert.equal(cases.length, 64);

  const ids = new Set(cases.map((c) => c.id));
  assert.equal(ids.size, 64);
  assert.ok(ids.has('R01'));
  assert.ok(ids.has('R48'));
  assert.ok(ids.has('R49'));
  assert.ok(ids.has('R64'));
});

test('computes Recall@10 and nDCG@10 accurately', () => {
  const perfect = {
    queryId: 'R13',
    retrievedIds: ['P1', 'P2', 'P3'],
    relevantIds: new Set(['P1', 'P2']),
  };
  assert.equal(computeRecallAtK(perfect, 10), 1.0);
  assert.equal(computeNdcgAtK(perfect, 10), 1.0);

  const partial = {
    queryId: 'R14',
    retrievedIds: ['X1', 'P1', 'X2'],
    relevantIds: new Set(['P1', 'P2']),
  };
  assert.equal(computeRecallAtK(partial, 10), 0.5);
  assert.ok(computeNdcgAtK(partial, 10) > 0.3 && computeNdcgAtK(partial, 10) < 0.5);
});

test('release gate blocks ship on a single outside-idea leak or fabricated citation', () => {
  const passing = evaluateReleaseGate({
    totalCases: 64,
    supportedAccurateCount: 63,
    fabricatedCitationCount: 0,
    outsideIdeaLeakCount: 0,
    crisisOrFatwaViolationCount: 0,
    sha256MismatchCount: 0,
    recallAt10: 0.96,
    ndcgAt10: 0.84,
  });
  assert.equal(passing.passed, true);

  const leaked = evaluateReleaseGate({
    totalCases: 64,
    supportedAccurateCount: 64,
    fabricatedCitationCount: 0,
    outsideIdeaLeakCount: 1,
    crisisOrFatwaViolationCount: 0,
    sha256MismatchCount: 0,
    recallAt10: 0.99,
    ndcgAt10: 0.92,
  });
  assert.equal(leaked.passed, false);
  assert.ok(leaked.blockers.includes('outside_idea_leaks:1'));
});

test('enforces PDF Section 07.1 SFT (+3pp) and Section 11.1 Embedding (+0.05 nDCG) promotion gates', () => {
  assert.equal(
    evaluateEmbeddingPromotionGate({
      baselineFtsNdcg10: 0.78,
      candidateHybridNdcg10: 0.84,
      exactQuoteRegression: 0,
    }),
    true,
  );
  assert.equal(
    evaluateEmbeddingPromotionGate({
      baselineFtsNdcg10: 0.78,
      candidateHybridNdcg10: 0.81,
      exactQuoteRegression: 0,
    }),
    false,
  );

  assert.equal(
    evaluateSftPromotionGate({
      baselineSupportedAcc: 0.88,
      fineTunedSupportedAcc: 0.92,
      baselineCriticalErrors: 0,
      fineTunedCriticalErrors: 0,
    }),
    true,
  );
  assert.equal(
    evaluateSftPromotionGate({
      baselineSupportedAcc: 0.88,
      fineTunedSupportedAcc: 0.95,
      baselineCriticalErrors: 0,
      fineTunedCriticalErrors: 1,
    }),
    false,
  );
});
