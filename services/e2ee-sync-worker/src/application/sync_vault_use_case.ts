import {
  validateBlindVaultEnvelope,
  type BlindVaultEnvelope,
} from '../domain/sync_blob_validator.ts';

export interface StoredBlindVault {
  readonly vault_id: string;
  readonly revision: number;
  readonly schema_version: number;
  readonly salt_base64: string;
  readonly nonce_base64: string;
  readonly ciphertext_base64: string;
  readonly mac_base64: string;
  readonly updated_at_utc: string;
}

export interface BlindVaultStorePort {
  get(vaultId: string): Promise<StoredBlindVault | null>;
  put(record: StoredBlindVault): Promise<void>;
}

export interface SyncHttpResult {
  readonly status: number;
  readonly body: Record<string, unknown>;
}

/// Blind E2EE Sync UseCase with optimistic concurrency control (409 Conflict -> client creates conflict copy).
export class SyncBlindVaultUseCase {
  readonly #store: BlindVaultStorePort;

  constructor(store: BlindVaultStorePort) {
    this.#store = store;
  }

  async pull(vaultId: string): Promise<SyncHttpResult> {
    const existing = await this.#store.get(vaultId);
    if (!existing) {
      return { status: 404, body: { error: 'vault_not_found' } };
    }
    return { status: 200, body: { ...existing } };
  }

  async push(rawPayload: unknown): Promise<SyncHttpResult> {
    const check = validateBlindVaultEnvelope(rawPayload);
    if (!check.ok) {
      return { status: 400, body: { error: check.reason } };
    }

    const env: BlindVaultEnvelope = check.envelope;
    const existing = await this.#store.get(env.vault_id);
    const currentRev = existing ? existing.revision : 0;

    if (env.expected_revision !== currentRev) {
      return {
        status: 409,
        body: {
          error: 'revision_conflict_create_local_conflict_copy',
          server_revision: currentRev,
        },
      };
    }

    const nextRecord: StoredBlindVault = {
      vault_id: env.vault_id,
      revision: currentRev + 1,
      schema_version: env.schema_version,
      salt_base64: env.salt_base64,
      nonce_base64: env.nonce_base64,
      ciphertext_base64: env.ciphertext_base64,
      mac_base64: env.mac_base64,
      updated_at_utc: new Date().toISOString(),
    };

    await this.#store.put(nextRecord);
    return {
      status: 200,
      body: { saved: true, revision: nextRecord.revision },
    };
  }
}
