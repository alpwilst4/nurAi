import {
  ALLOWED_CHANNELS,
  type ReleaseChannel,
  type RevocationList,
  type SignedPackManifest,
} from '@nurai/shared-contracts';
import type { ManifestStorePort } from '../domain/manifest_store_port.ts';

export interface ManifestHttpResult {
  readonly status: number;
  readonly headers: Record<string, string>;
  readonly body:
    | SignedPackManifest
    | RevocationList
    | { readonly error: string }
    | null;
}

const LANG_CODE_REGEX = /^[a-z]{2,3}(-[a-z]{2,4})?$/;

function stripWeakPrefix(etag: string): string {
  const trimmed = etag.trim();
  return trimmed.startsWith('W/') ? trimmed.slice(2).trim() : trimmed;
}

/// RFC 9110 §13.1.2 weak ETag comparison: handles Cloudflare edge gzip/br weak ETags (`W/"..."`)
/// and comma-separated `If-None-Match` lists.
function matchesIfNoneMatch(
  ifNoneMatchHeader: string | null | undefined,
  currentEtag: string,
): boolean {
  if (!ifNoneMatchHeader) return false;
  const trimmed = ifNoneMatchHeader.trim();
  if (!trimmed) return false;
  if (trimmed === '*') return true;
  const target = stripWeakPrefix(currentEtag);
  return trimmed
    .split(',')
    .some((candidate) => stripWeakPrefix(candidate) === target);
}

/// SRP UseCase: Validates channel/language, enforces expiry & ETag 304 caching
/// to minimize R2 Class B operations and protect mobile clients from expired manifests.
export class GetManifestUseCase {
  readonly #store: ManifestStorePort;
  readonly #clock: () => Date;

  constructor(store: ManifestStorePort, clock: () => Date = () => new Date()) {
    this.#store = store;
    this.#clock = clock;
  }

  async execute(params: {
    readonly channel: string;
    readonly langCode: string;
    readonly ifNoneMatch?: string | null;
    readonly artifactKind?: 'pack' | 'model';
  }): Promise<ManifestHttpResult> {
    if (!ALLOWED_CHANNELS.has(params.channel)) {
      return {
        status: 400,
        headers: { 'content-type': 'application/json' },
        body: { error: 'invalid_release_channel' },
      };
    }

    if (!LANG_CODE_REGEX.test(params.langCode)) {
      return {
        status: 400,
        headers: { 'content-type': 'application/json' },
        body: { error: 'invalid_lang_code' },
      };
    }

    const record =
      params.artifactKind === 'model'
        ? this.#store.getSignedModelManifest
          ? await this.#store.getSignedModelManifest(
              params.channel as ReleaseChannel,
              params.langCode,
            )
          : null
        : await this.#store.getSignedManifest(
            params.channel as ReleaseChannel,
            params.langCode,
          );

    if (!record) {
      return {
        status: 404,
        headers: { 'content-type': 'application/json' },
        body: { error: 'manifest_not_found' },
      };
    }

    const expiresAt = new Date(record.manifest.expires_at_utc);
    if (Number.isNaN(expiresAt.getTime()) || expiresAt <= this.#clock()) {
      return {
        status: 503,
        headers: { 'content-type': 'application/json' },
        body: { error: 'manifest_expired_refusing_to_serve' },
      };
    }

    const commonHeaders: Record<string, string> = {
      'content-type': 'application/json; charset=utf-8',
      etag: record.etag,
      'cache-control': 'public, max-age=300, stale-while-revalidate=3600',
      'x-content-type-options': 'nosniff',
    };

    if (matchesIfNoneMatch(params.ifNoneMatch, record.etag)) {
      return {
        status: 304,
        headers: commonHeaders,
        body: null,
      };
    }

    return {
      status: 200,
      headers: commonHeaders,
      body: record.manifest,
    };
  }

  async executeRevocations(ifNoneMatch?: string | null): Promise<ManifestHttpResult> {
    const record = await this.#store.getRevocations();
    if (!record) {
      return {
        status: 200,
        headers: {
          'content-type': 'application/json; charset=utf-8',
          'cache-control': 'public, max-age=60',
        },
        body: {
          issued_at_utc: this.#clock().toISOString(),
          revoked_pack_ids: [],
          revoked_card_ids: [],
          reason_notes: {},
        },
      };
    }

    const headers: Record<string, string> = {
      'content-type': 'application/json; charset=utf-8',
      etag: record.etag,
      'cache-control': 'public, max-age=60, stale-while-revalidate=300',
      'x-content-type-options': 'nosniff',
    };

    if (matchesIfNoneMatch(ifNoneMatch, record.etag)) {
      return { status: 304, headers, body: null };
    }

    return { status: 200, headers, body: record.revocations };
  }
}
