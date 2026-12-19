import type {
  ReleaseChannel,
  RevocationList,
  SignedPackManifest,
} from '@nurai/shared-contracts';

export interface StoredManifestRecord {
  readonly manifest: SignedPackManifest;
  readonly etag: string;
}

export interface StoredRevocationRecord {
  readonly revocations: RevocationList;
  readonly etag: string;
}

/// DIP Port isolating catalog storage (Cloudflare R2 in prod, in-memory in tests).
export interface ManifestStorePort {
  getSignedManifest(
    channel: ReleaseChannel,
    langCode: string,
  ): Promise<StoredManifestRecord | null>;

  getSignedModelManifest?(
    channel: ReleaseChannel,
    langCode: string,
  ): Promise<StoredManifestRecord | null>;

  getRevocations(): Promise<StoredRevocationRecord | null>;
}
