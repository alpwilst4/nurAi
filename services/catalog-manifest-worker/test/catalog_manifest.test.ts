import assert from 'node:assert/strict';
import test from 'node:test';
import type { SignedPackManifest } from '@nurai/shared-contracts';
import { GetManifestUseCase } from '../src/application/get_manifest_use_case.ts';
import worker from '../src/infrastructure/worker.ts';
import type {
  ManifestStorePort,
  StoredManifestRecord,
  StoredRevocationRecord,
} from '../src/domain/manifest_store_port.ts';

function sampleManifest(expiresAtUtc: string): SignedPackManifest {
  return {
    manifest_version: 2026121301,
    pack_id: 'tr-synthetic-v1',
    channel: 'stable',
    lang_code: 'tr',
    min_app_version: '1.0.0',
    issued_at_utc: '2026-12-13T00:00:00Z',
    expires_at_utc: expiresAtUtc,
    full_artifact_sha256: 'a'.repeat(64),
    chunks: [
      {
        index: 0,
        relative_url: 'packs/tr-synthetic-v1/chunk-000.bin',
        size_bytes: 1024,
        sha256: 'b'.repeat(64),
      },
    ],
    revoked_card_ids: [],
    revoked_pack_ids: [],
    signature_alg: 'Ed25519',
    key_id: 'root-2026-01',
    signature_base64: 'c2ln',
  };
}

class InMemoryManifestStore implements ManifestStorePort {
  readonly #record: StoredManifestRecord | null;
  readonly #revocations: StoredRevocationRecord | null;
  constructor(
    record: StoredManifestRecord | null,
    revocations: StoredRevocationRecord | null = null,
  ) {
    this.#record = record;
    this.#revocations = revocations;
  }
  async getSignedManifest(): Promise<StoredManifestRecord | null> {
    return this.#record;
  }
  async getRevocations(): Promise<StoredRevocationRecord | null> {
    return this.#revocations;
  }
}

test('returns 200 with ETag and cache headers for valid signed manifest', async () => {
  const useCase = new GetManifestUseCase(
    new InMemoryManifestStore({
      manifest: sampleManifest('2027-01-15T00:00:00Z'),
      etag: '"v1-etag"',
    }),
    () => new Date('2026-12-13T12:00:00Z'),
  );

  const res = await useCase.execute({ channel: 'stable', langCode: 'tr' });
  assert.equal(res.status, 200);
  assert.equal(res.headers.etag, '"v1-etag"');
  assert.match(res.headers['cache-control'] ?? '', /max-age=300/);
});

test('returns 304 Not Modified when client ETag matches', async () => {
  const useCase = new GetManifestUseCase(
    new InMemoryManifestStore({
      manifest: sampleManifest('2027-01-15T00:00:00Z'),
      etag: '"v1-etag"',
    }),
    () => new Date('2026-12-13T12:00:00Z'),
  );

  const res = await useCase.execute({
    channel: 'stable',
    langCode: 'tr',
    ifNoneMatch: '"v1-etag"',
  });
  assert.equal(res.status, 304);
  assert.equal(res.body, null);
});

test('refuses to serve expired manifest with 503', async () => {
  const useCase = new GetManifestUseCase(
    new InMemoryManifestStore({
      manifest: sampleManifest('2026-12-01T00:00:00Z'),
      etag: '"expired"',
    }),
    () => new Date('2026-12-13T12:00:00Z'),
  );

  const res = await useCase.execute({ channel: 'stable', langCode: 'tr' });
  assert.equal(res.status, 503);
});

test('rejects invalid channel and lang code with 400', async () => {
  const useCase = new GetManifestUseCase(new InMemoryManifestStore(null));
  const badChannel = await useCase.execute({ channel: 'prod', langCode: 'tr' });
  const badLang = await useCase.execute({
    channel: 'stable',
    langCode: '../etc',
  });
  assert.equal(badChannel.status, 400);
  assert.equal(badLang.status, 400);
});

test('serves /v1/revocations list with ETag 304 caching for emergency card/pack withdrawal', async () => {
  const useCase = new GetManifestUseCase(
    new InMemoryManifestStore(null, {
      etag: '"rev-2026-01"',
      revocations: {
        issued_at_utc: '2026-12-13T12:00:00Z',
        revoked_pack_ids: [],
        revoked_card_ids: ['CARD-BAD-009'],
        reason_notes: { 'CARD-BAD-009': 'Iki uzman karari ile duzeltme bekliyor' },
      },
    }),
  );

  const res200 = await useCase.executeRevocations();
  assert.equal(res200.status, 200);
  assert.equal(res200.headers.etag, '"rev-2026-01"');

  const res304 = await useCase.executeRevocations('"rev-2026-01"');
  assert.equal(res304.status, 304);
  assert.equal(res304.body, null);
});

test('worker /health endpoint returns 200 ok JSON', async () => {
  const res = await worker.fetch(new Request('https://manifest.nurai.app/health'), {
    CORPUS_PACKS_R2: { get: async () => null },
  });
  assert.equal(res.status, 200);
  const body = (await res.json()) as { status: string; service: string };
  assert.equal(body.status, 'ok');
  assert.equal(body.service, 'catalog-manifest-worker');
});
