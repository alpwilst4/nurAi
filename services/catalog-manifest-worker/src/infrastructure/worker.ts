import type {
  ReleaseChannel,
  RevocationList,
  SignedPackManifest,
} from '@nurai/shared-contracts';
import { GetManifestUseCase } from '../application/get_manifest_use_case.ts';
import type {
  ManifestStorePort,
  StoredManifestRecord,
  StoredRevocationRecord,
} from '../domain/manifest_store_port.ts';

interface R2ObjectLike {
  readonly httpEtag: string;
  json<T>(): Promise<T>;
}

interface R2BucketLike {
  get(key: string): Promise<R2ObjectLike | null>;
}

export interface WorkerEnv {
  readonly CORPUS_PACKS_R2: R2BucketLike;
}

class R2ManifestStoreAdapter implements ManifestStorePort {
  readonly #bucket: R2BucketLike;

  constructor(bucket: R2BucketLike) {
    this.#bucket = bucket;
  }

  async getSignedManifest(
    channel: ReleaseChannel,
    langCode: string,
  ): Promise<StoredManifestRecord | null> {
    const key = `manifests/${channel}/${langCode}/manifest.json`;
    const obj = await this.#bucket.get(key);
    if (!obj) return null;
    const manifest = await obj.json<SignedPackManifest>();
    return { manifest, etag: obj.httpEtag };
  }

  async getRevocations(): Promise<StoredRevocationRecord | null> {
    const obj = await this.#bucket.get('manifests/revocations.json');
    if (!obj) return null;
    const revocations = await obj.json<RevocationList>();
    return { revocations, etag: obj.httpEtag };
  }
}

export default {
  async fetch(request: Request, env: WorkerEnv): Promise<Response> {
    if (request.method !== 'GET') {
      return Response.json({ error: 'method_not_allowed' }, { status: 405 });
    }

    const url = new URL(request.url);
    if (url.pathname === '/health') {
      return Response.json({ status: 'ok', service: 'catalog-manifest-worker' });
    }

    try {
      const useCase = new GetManifestUseCase(
        new R2ManifestStoreAdapter(env.CORPUS_PACKS_R2),
      );

      if (url.pathname === '/v1/revocations') {
        const result = await useCase.executeRevocations(
          request.headers.get('if-none-match'),
        );
        return new Response(result.body ? JSON.stringify(result.body) : null, {
          status: result.status,
          headers: result.headers,
        });
      }

      const match = url.pathname.match(/^\/v1\/manifest\/([^/]+)\/([^/]+)$/);
      if (!match) {
        return Response.json({ error: 'not_found' }, { status: 404 });
      }

      const result = await useCase.execute({
        channel: match[1] ?? '',
        langCode: match[2] ?? '',
        ifNoneMatch: request.headers.get('if-none-match'),
      });

      return new Response(result.body ? JSON.stringify(result.body) : null, {
        status: result.status,
        headers: result.headers,
      });
    } catch (error) {
      console.error(
        JSON.stringify({
          message: 'catalog_manifest_worker_error',
          path: url.pathname,
          error: error instanceof Error ? error.message : String(error),
        }),
      );
      return Response.json({ error: 'internal_error' }, { status: 500 });
    }
  },
};
