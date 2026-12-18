export interface EditionRightsInput {
  readonly rights_id: string;
  readonly edition_id: string;
  readonly license_doc_ref: string;
  readonly jurisdiction_scope: string;
  readonly valid_until_utc: string | null;
  readonly allow_display: boolean;
  readonly allow_offline_copy: boolean;
  readonly allow_share_excerpt: boolean;
  readonly allow_fts_index: boolean;
  readonly allow_vector_index: boolean;
  readonly allow_model_training: boolean;
  readonly allow_audio_synthesis: boolean;
  readonly max_share_chars: number;
}

export class RightsComplianceError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'RightsComplianceError';
  }
}

/// Hard publishing gate: Refuses to build any pack if rights documentation
/// or required display/offline/FTS permissions are missing.
export function assertEditionRightsCompliant(
  rights: EditionRightsInput | undefined,
  editionId: string,
): EditionRightsInput {
  if (!rights) {
    throw new RightsComplianceError(
      `Missing rights_matrix record for edition ${editionId}`,
    );
  }
  if (!rights.license_doc_ref || rights.license_doc_ref.trim().length < 5) {
    throw new RightsComplianceError(
      `Missing signed license_doc_ref for edition ${editionId}`,
    );
  }
  if (!rights.allow_display || !rights.allow_offline_copy || !rights.allow_fts_index) {
    throw new RightsComplianceError(
      `Edition ${editionId} lacks required display/offline/FTS permissions`,
    );
  }
  if (rights.valid_until_utc) {
    const expiry = new Date(rights.valid_until_utc);
    if (Number.isNaN(expiry.getTime()) || expiry <= new Date()) {
      throw new RightsComplianceError(
        `License expired for edition ${editionId}`,
      );
    }
  }
  return rights;
}
