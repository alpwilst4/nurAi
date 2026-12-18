import { DatabaseSync } from 'node:sqlite';
import { sha256Hex } from '../domain/ed25519_signer.ts';

const DEV_OR_TEST_LICENSE_RE =
  /^(DEV-|TEST|SYNTHETIC|LIC-|AUTHOR-DIRECT-GRANT-2026|LOCAL-RESEARCH)/i;
const DEV_OR_TEST_PUBLISHER_RE =
  /DEV-LOCAL|Sentetik|Test Yayınevi|Yetkili Yayınevi/i;

export interface RightsAuditResult {
  readonly passed: boolean;
  readonly requireProductionSignoff: boolean;
  readonly editionCount: number;
  readonly passageCount: number;
  readonly alignmentCount: number;
  readonly blockers: readonly string[];
}

export function auditCorpusPackRights(params: {
  readonly sqlitePath: string;
  readonly requireProductionSignoff?: boolean;
  readonly now?: Date;
}): RightsAuditResult {
  const requireProductionSignoff = params.requireProductionSignoff ?? false;
  const now = params.now ?? new Date();
  const blockers: string[] = [];

  const db = new DatabaseSync(params.sqlitePath, { readOnly: true });
  try {
    const editions = db
      .prepare(
        `SELECT e.edition_id, e.publisher_name, r.rights_id, r.license_doc_ref,
                r.valid_until_utc, r.allow_display, r.allow_offline_copy, r.allow_fts_index
         FROM editions e
         LEFT JOIN rights_matrix r ON r.edition_id = e.edition_id`,
      )
      .all() as Array<{
      edition_id: string;
      publisher_name: string;
      rights_id: string | null;
      license_doc_ref: string | null;
      valid_until_utc: string | null;
      allow_display: number | null;
      allow_offline_copy: number | null;
      allow_fts_index: number | null;
    }>;

    if (editions.length === 0) {
      blockers.push('no_editions_found');
    }

    for (const row of editions) {
      if (!row.rights_id) {
        blockers.push(`missing_rights_matrix:${row.edition_id}`);
        continue;
      }
      if (!row.license_doc_ref || row.license_doc_ref.trim().length < 5) {
        blockers.push(`missing_license_doc_ref:${row.edition_id}`);
      }
      if (
        row.allow_display !== 1 ||
        row.allow_offline_copy !== 1 ||
        row.allow_fts_index !== 1
      ) {
        blockers.push(`missing_required_permissions:${row.edition_id}`);
      }
      if (row.valid_until_utc) {
        const expiry = new Date(row.valid_until_utc);
        if (Number.isNaN(expiry.getTime()) || expiry <= now) {
          blockers.push(`expired_license:${row.edition_id}`);
        }
      }
      if (requireProductionSignoff) {
        if (
          row.license_doc_ref &&
          DEV_OR_TEST_LICENSE_RE.test(row.license_doc_ref.trim())
        ) {
          blockers.push(
            `unapproved_dev_license_ref:${row.edition_id}:${row.license_doc_ref}`,
          );
        }
        if (DEV_OR_TEST_PUBLISHER_RE.test(row.publisher_name.trim())) {
          blockers.push(
            `unapproved_dev_publisher:${row.edition_id}:${row.publisher_name}`,
          );
        }
      }
    }

    const passages = db
      .prepare('SELECT passage_id, original_text, sha256_utf8 FROM passages')
      .all() as Array<{
      passage_id: string;
      original_text: string;
      sha256_utf8: string;
    }>;
    for (const p of passages) {
      if (sha256Hex(p.original_text) !== p.sha256_utf8) {
        blockers.push(`passage_sha256_mismatch:${p.passage_id}`);
      }
    }

    const alignments = db
      .prepare(
        `SELECT a.alignment_id, a.approval_status,
                sp.sha256_utf8 AS source_sha, se.lang_code AS source_lang,
                tp.sha256_utf8 AS target_sha, te.lang_code AS target_lang
         FROM passage_alignments a
         JOIN passages sp ON sp.passage_id = a.source_passage_id
         JOIN editions se ON se.edition_id = sp.edition_id
         JOIN passages tp ON tp.passage_id = a.target_passage_id
         JOIN editions te ON te.edition_id = tp.edition_id`,
      )
      .all() as Array<{
      alignment_id: string;
      approval_status: string;
      source_sha: string;
      source_lang: string;
      target_sha: string;
      target_lang: string;
    }>;
    for (const a of alignments) {
      if (
        a.approval_status === 'approved' &&
        a.source_lang !== a.target_lang &&
        a.source_sha === a.target_sha
      ) {
        blockers.push(`r47_approved_fallback_alignment:${a.alignment_id}`);
      }
    }

    return {
      passed: blockers.length === 0,
      requireProductionSignoff,
      editionCount: editions.length,
      passageCount: passages.length,
      alignmentCount: alignments.length,
      blockers,
    };
  } finally {
    db.close();
  }
}
