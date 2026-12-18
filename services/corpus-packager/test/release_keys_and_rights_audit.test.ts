import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import {
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { auditCorpusPackRights } from '../src/application/audit_pack_rights.ts';
import { buildSignedCorpusPack, type CorpusSourceBundle } from '../src/application/build_corpus_pack.ts';
import { generateProductionEd25519KeypairFiles } from '../src/application/generate_keypair_files.ts';
import { generateEphemeralEd25519KeyPair } from '../src/domain/ed25519_signer.ts';

const here = dirname(fileURLToPath(import.meta.url));
const cliPath = resolve(here, '../src/cli.ts');
const schemaSqlPath = resolve(here, '../../../docs/database/corpus_pack.sql');
const fixturePath = resolve(here, '../fixtures/synthetic_corpus.json');

test('generateProductionEd25519KeypairFiles writes 0600 private key, refuses accidental overwrite, and self-verifies', () => {
  const workDir = mkdtempSync(join(tmpdir(), 'nurai-keygen-'));
  try {
    const res = generateProductionEd25519KeypairFiles({
      outKeyDir: workDir,
      keyId: 'prod-test-01',
    });
    assert.equal(res.selfVerified, true);
    assert.equal(existsSync(res.privateKeyPath), true);
    assert.equal(existsSync(res.publicKeyPath), true);
    assert.equal(existsSync(res.dartDefinesExamplePath), true);
    assert.equal(statSync(res.privateKeyPath).mode & 0o777, 0o600);

    const defines = JSON.parse(readFileSync(res.dartDefinesExamplePath, 'utf8')) as {
      NURAI_MANIFEST_PUBKEY_PEM: string;
      NURAI_RELEASE_CHANNEL: string;
    };
    assert.equal(defines.NURAI_RELEASE_CHANNEL, 'stable');
    assert.ok(defines.NURAI_MANIFEST_PUBKEY_PEM.includes('BEGIN PUBLIC KEY'));

    assert.throws(
      () =>
        generateProductionEd25519KeypairFiles({
          outKeyDir: workDir,
          keyId: 'prod-test-01',
        }),
      /Refusing to overwrite/,
    );
  } finally {
    rmSync(workDir, { recursive: true, force: true });
  }
});

test('auditCorpusPackRights passes dev audit on synthetic pack and blocks dev license refs on production signoff', () => {
  const workDir = mkdtempSync(join(tmpdir(), 'nurai-audit-'));
  try {
    const bundle = JSON.parse(readFileSync(fixturePath, 'utf8')) as CorpusSourceBundle;
    const keys = generateEphemeralEd25519KeyPair();
    const built = buildSignedCorpusPack({
      bundle,
      schemaSqlPath,
      outDir: workDir,
      privateKeyPem: keys.privateKeyPem,
      keyId: 'dev-audit',
    });

    const devAudit = auditCorpusPackRights({
      sqlitePath: built.sqlitePath,
      requireProductionSignoff: false,
    });
    assert.equal(devAudit.passed, true);
    assert.equal(devAudit.blockers.length, 0);

    const prodAudit = auditCorpusPackRights({
      sqlitePath: built.sqlitePath,
      requireProductionSignoff: true,
    });
    assert.equal(prodAudit.passed, false);
    assert.ok(
      prodAudit.blockers.some((b) => b.startsWith('unapproved_dev_license_ref:')),
    );

    // CLI --generate-keypair & --audit-rights smoke check (must not print private key material)
    const keyOut = join(workDir, 'keys');
    const keyStdout = execFileSync(
      process.execPath,
      [cliPath, '--generate-keypair', '--out-key-dir', keyOut, '--key-id', 'cli-k1'],
      { encoding: 'utf8' },
    );
    assert.equal(keyStdout.includes('PRIVATE KEY'), false);
    const parsedKey = JSON.parse(keyStdout) as { status: string; selfVerified: boolean };
    assert.equal(parsedKey.status, 'ok');
    assert.equal(parsedKey.selfVerified, true);

    const auditStdout = execFileSync(
      process.execPath,
      [cliPath, '--audit-rights', built.sqlitePath],
      { encoding: 'utf8' },
    );
    const parsedAudit = JSON.parse(auditStdout) as { passed: boolean };
    assert.equal(parsedAudit.passed, true);
  } finally {
    rmSync(workDir, { recursive: true, force: true });
  }
});
