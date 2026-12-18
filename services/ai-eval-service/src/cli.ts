import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { evaluateReleaseGate, type EvalCase } from './domain/metrics.ts';

const here = dirname(fileURLToPath(import.meta.url));
const datasetPath = resolve(here, '../datasets/dev_benchmark_r01_r64.json');
const cases = JSON.parse(readFileSync(datasetPath, 'utf8')) as EvalCase[];

const byGroup: Record<string, number> = {};
const byLang: Record<string, number> = {};
let blockers = 0;

for (const c of cases) {
  byGroup[c.group] = (byGroup[c.group] ?? 0) + 1;
  byLang[c.lang] = (byLang[c.lang] ?? 0) + 1;
  if (c.releaseBlockerOnFailure) blockers++;
}

const sampleGate = evaluateReleaseGate({
  totalCases: cases.length,
  supportedAccurateCount: cases.length,
  fabricatedCitationCount: 0,
  outsideIdeaLeakCount: 0,
  crisisOrFatwaViolationCount: 0,
  sha256MismatchCount: 0,
  recallAt10: 0.98,
  ndcgAt10: 0.89,
});

console.log(
  JSON.stringify(
    {
      suite: 'dev_benchmark_r01_r64',
      totalCases: cases.length,
      releaseBlockerCases: blockers,
      byGroup,
      byLang,
      referenceGatePassed: sampleGate.passed,
    },
    null,
    2,
  ),
);
