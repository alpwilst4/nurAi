import assert from 'node:assert/strict';
import test from 'node:test';
import {
  SyncBlindVaultUseCase,
  type BlindVaultStorePort,
  type StoredBlindVault,
} from '../src/application/sync_vault_use_case.ts';
import worker from '../src/infrastructure/worker.ts';

class InMemoryVaultStore implements BlindVaultStorePort {
  readonly #map = new Map<string, StoredBlindVault>();
  async get(vaultId: string): Promise<StoredBlindVault | null> {
    return this.#map.get(vaultId) ?? null;
  }
  async put(record: StoredBlindVault): Promise<void> {
    this.#map.set(record.vault_id, record);
  }
}

const VALID_PUSH = {
  vault_id: 'vault-anon-9911',
  expected_revision: 0,
  schema_version: 1,
  salt_base64: 'c2FsdDEyMzQ1Njc4OTA=',
  nonce_base64: 'bm9uY2UxMjM0NTY=',
  ciphertext_base64: 'ZW5jcnlwdGVkX2Jsb2I=',
  mac_base64: 'bWFjMTIzNDU2Nzg5MA==',
};

test('stores and pulls blind E2EE vault and returns 409 Conflict on stale revision', async () => {
  const useCase = new SyncBlindVaultUseCase(new InMemoryVaultStore());

  const first = await useCase.push(VALID_PUSH);
  assert.equal(first.status, 200);
  assert.equal(first.body.revision, 1);

  const stale = await useCase.push(VALID_PUSH);
  assert.equal(stale.status, 409);
  assert.equal(stale.body.server_revision, 1);

  const second = await useCase.push({ ...VALID_PUSH, expected_revision: 1 });
  assert.equal(second.status, 200);
  assert.equal(second.body.revision, 2);

  const pulled = await useCase.pull('vault-anon-9911');
  assert.equal(pulled.status, 200);
  assert.equal(pulled.body.revision, 2);
});

test('strictly rejects any plaintext fields like bookmarks or user notes', async () => {
  const useCase = new SyncBlindVaultUseCase(new InMemoryVaultStore());
  const bad = await useCase.push({
    ...VALID_PUSH,
    notes: 'Sifresiz kullanici notu',
  });
  assert.equal(bad.status, 400);
  assert.match(String(bad.body.error), /forbidden_or_plaintext_field/);
});

test('worker /health endpoint returns 200 ok JSON', async () => {
  const res = await worker.fetch(new Request('https://sync.nurai.app/health'), {
    BLIND_VAULT_R2: { get: async () => null, put: async () => {} },
  });
  assert.equal(res.status, 200);
  const body = (await res.json()) as { status: string; service: string };
  assert.equal(body.status, 'ok');
  assert.equal(body.service, 'e2ee-sync-worker');
});
