import {
  SyncBlindVaultUseCase,
  type BlindVaultStorePort,
  type StoredBlindVault,
} from '../application/sync_vault_use_case.ts';

interface R2BucketLike {
  get(key: string): Promise<{ json<T>(): Promise<T> } | null>;
  put(key: string, value: string): Promise<void>;
}

export interface SyncWorkerEnv {
  readonly BLIND_VAULT_R2: R2BucketLike;
}

class R2BlindVaultAdapter implements BlindVaultStorePort {
  readonly #bucket: R2BucketLike;
  constructor(bucket: R2BucketLike) {
    this.#bucket = bucket;
  }

  async get(vaultId: string): Promise<StoredBlindVault | null> {
    const obj = await this.#bucket.get(`vaults/${vaultId}.json`);
    return obj ? obj.json<StoredBlindVault>() : null;
  }

  async put(record: StoredBlindVault): Promise<void> {
    await this.#bucket.put(
      `vaults/${record.vault_id}.json`,
      JSON.stringify(record),
    );
  }
}

export default {
  async fetch(request: Request, env: SyncWorkerEnv): Promise<Response> {
    const url = new URL(request.url);
    if (request.method === 'GET' && url.pathname === '/health') {
      return Response.json({ status: 'ok', service: 'e2ee-sync-worker' });
    }

    const match = url.pathname.match(/^\/v1\/vault\/([a-zA-Z0-9_-]{8,64})$/);
    if (!match) {
      return Response.json({ error: 'not_found' }, { status: 404 });
    }

    try {
      const useCase = new SyncBlindVaultUseCase(
        new R2BlindVaultAdapter(env.BLIND_VAULT_R2),
      );

      if (request.method === 'GET') {
        const res = await useCase.pull(match[1]!);
        return Response.json(res.body, { status: res.status });
      }

      if (request.method === 'PUT') {
        let body: unknown;
        try {
          body = await request.json();
        } catch {
          return Response.json({ error: 'invalid_json' }, { status: 400 });
        }
        const res = await useCase.push(body);
        return Response.json(res.body, { status: res.status });
      }

      return Response.json({ error: 'method_not_allowed' }, { status: 405 });
    } catch (error) {
      console.error(
        JSON.stringify({
          message: 'e2ee_sync_worker_error',
          path: url.pathname,
          error: error instanceof Error ? error.message : String(error),
        }),
      );
      return Response.json({ error: 'internal_error' }, { status: 500 });
    }
  },
};
