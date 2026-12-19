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

interface R2RangeLike {
  readonly offset?: number;
  readonly length?: number;
  readonly suffix?: number;
}

interface R2ObjectLike {
  readonly httpEtag: string;
  readonly size?: number;
  readonly range?: R2RangeLike;
  readonly body?: ReadableStream<Uint8Array> | null;
  writeHttpMetadata?(headers: Headers): void;
  json?<T>(): Promise<T>;
}

interface R2GetOptionsLike {
  readonly range?: Headers;
  readonly onlyIf?: Headers;
}

interface R2BucketLike {
  get(key: string, options?: R2GetOptionsLike): Promise<R2ObjectLike | null>;
  head?(key: string): Promise<R2ObjectLike | null>;
}

export interface WorkerEnv {
  readonly CORPUS_PACKS_R2: R2BucketLike;
}

const ARTIFACT_ROUTE_REGEX =
  /^\/(models|packs)\/([a-zA-Z0-9._-]+)\/([a-zA-Z0-9._-]+)$/;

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
    if (!obj || !obj.json) return null;
    const manifest = await obj.json<SignedPackManifest>();
    return { manifest, etag: obj.httpEtag };
  }

  async getSignedModelManifest(
    channel: ReleaseChannel,
    langCode: string,
  ): Promise<StoredManifestRecord | null> {
    const key = `manifests/models/${channel}/${langCode}/manifest.json`;
    const obj = await this.#bucket.get(key);
    if (!obj || !obj.json) return null;
    const manifest = await obj.json<SignedPackManifest>();
    return { manifest, etag: obj.httpEtag };
  }

  async getRevocations(): Promise<StoredRevocationRecord | null> {
    const obj = await this.#bucket.get('manifests/revocations.json');
    if (!obj || !obj.json) return null;
    const revocations = await obj.json<RevocationList>();
    return { revocations, etag: obj.httpEtag };
  }
}

function buildArtifactHeaders(object: R2ObjectLike): Headers {
  const headers = new Headers();
  object.writeHttpMetadata?.(headers);
  if (!headers.has('content-type')) {
    headers.set('content-type', 'application/octet-stream');
  }
  if (!headers.has('cache-control')) {
    headers.set('cache-control', 'public, max-age=31536000, immutable');
  }
  headers.set('etag', object.httpEtag);
  headers.set('accept-ranges', 'bytes');
  headers.set('x-content-type-options', 'nosniff');
  return headers;
}

async function handleArtifactRequest(
  request: Request,
  bucket: R2BucketLike,
  key: string,
): Promise<Response> {
  if (request.method === 'HEAD') {
    const head = bucket.head ? await bucket.head(key) : await bucket.get(key);
    if (!head) {
      return Response.json({ error: 'artifact_not_found' }, { status: 404 });
    }
    const headers = buildArtifactHeaders(head);
    if (typeof head.size === 'number') {
      headers.set('content-length', String(head.size));
    }
    return new Response(null, { status: 200, headers });
  }

  const rangeHeaders = request.headers.has('if-range')
    ? undefined
    : request.headers.has('range')
      ? request.headers
      : undefined;

  let object: R2ObjectLike | null;
  try {
    object = await bucket.get(key, {
      range: rangeHeaders,
      onlyIf: request.headers,
    });
  } catch (error) {
    if (error instanceof Error && error.message.endsWith('(10039)')) {
      const head = bucket.head ? await bucket.head(key) : null;
      if (!head) {
        return Response.json({ error: 'artifact_not_found' }, { status: 404 });
      }
      return new Response('Range Not Satisfiable', {
        status: 416,
        headers: {
          'content-range': `bytes */${head.size ?? 0}`,
          'accept-ranges': 'bytes',
        },
      });
    }
    throw error;
  }

  if (!object) {
    return Response.json({ error: 'artifact_not_found' }, { status: 404 });
  }

  const headers = buildArtifactHeaders(object);

  // When onlyIf preconditions fail, R2 returns an R2Object without a body stream.
  if (!('body' in object) || object.body == null) {
    const status =
      !request.headers.has('if-match') &&
      (request.headers.has('if-none-match') ||
        request.headers.has('if-modified-since'))
        ? 304
        : 412;
    return new Response(null, { status, headers });
  }

  const range = object.range;
  if (
    range &&
    typeof range.offset === 'number' &&
    typeof range.length === 'number' &&
    typeof object.size === 'number' &&
    range.length > 0 &&
    range.length < object.size
  ) {
    const end = range.offset + range.length - 1;
    headers.set('content-range', `bytes ${range.offset}-${end}/${object.size}`);
    headers.set('content-length', String(range.length));
    return new Response(object.body, { status: 206, headers });
  }

  if (typeof object.size === 'number') {
    headers.set('content-length', String(object.size));
  }
  return new Response(object.body, { status: 200, headers });
}

export default {
  async fetch(request: Request, env: WorkerEnv): Promise<Response> {
    if (request.method !== 'GET' && request.method !== 'HEAD') {
      return Response.json(
        { error: 'method_not_allowed' },
        { status: 405, headers: { allow: 'GET, HEAD' } },
      );
    }

    const url = new URL(request.url);
    if (url.pathname === '/health') {
      return Response.json({ status: 'ok', service: 'catalog-manifest-worker' });
    }

    try {
      const artifactMatch = url.pathname.match(ARTIFACT_ROUTE_REGEX);
      if (artifactMatch) {
        const prefix = artifactMatch[1] ?? '';
        const artifactId = artifactMatch[2] ?? '';
        const fileName = artifactMatch[3] ?? '';
        if (artifactId.includes('..') || fileName.includes('..')) {
          return Response.json({ error: 'invalid_artifact_path' }, { status: 400 });
        }
        return await handleArtifactRequest(
          request,
          env.CORPUS_PACKS_R2,
          `${prefix}/${artifactId}/${fileName}`,
        );
      }

      if (request.method !== 'GET') {
        return Response.json(
          { error: 'method_not_allowed' },
          { status: 405, headers: { allow: 'GET' } },
        );
      }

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

      const modelMatch = url.pathname.match(/^\/v1\/models\/([^/]+)\/([^/]+)$/);
      if (modelMatch) {
        const result = await useCase.execute({
          channel: modelMatch[1] ?? '',
          langCode: modelMatch[2] ?? '',
          ifNoneMatch: request.headers.get('if-none-match'),
          artifactKind: 'model',
        });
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
        artifactKind: 'pack',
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
