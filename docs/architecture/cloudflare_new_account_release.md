# Dedicated Cloudflare Account Release & Rights Sign-Off Runbook

This runbook deploys the 3 NurAI Cloudflare Workers (`catalog-manifest-worker`, `feedback-intake-worker`, `e2ee-sync-worker`), R2 buckets, and signed corpus packs into a **dedicated release Cloudflare account** — completely isolated from any personal/main Cloudflare account.

## 1. Account Isolation Guardrails

`scripts/release/deploy_cloudflare_stack.mjs` enforces fail-closed isolation:
- `--apply` **requires** both `CLOUDFLARE_ACCOUNT_ID` (32-char hex) and `CLOUDFLARE_API_TOKEN` in the environment.
- Every `wrangler` subprocess receives a fresh temporary `XDG_CONFIG_HOME` directory so cached OAuth credentials in `~/.wrangler` on your machine are **never** read.
- Set `NURAI_FORBIDDEN_CF_ACCOUNT_ID` to your main account ID as an extra safety lock; the script aborts immediately if `CLOUDFLARE_ACCOUNT_ID` matches it.

Create an API token on the **new** Cloudflare account with only:
- `Account -> Workers Scripts -> Edit`
- `Account -> Workers R2 Storage -> Edit`

## 2. Generate Offline Ed25519 Production Keys

Keys are written to `release_keys/` (git-ignored) with `0600` permissions on the private key:

```bash
node services/corpus-packager/src/cli.ts \
  --generate-keypair \
  --out-key-dir release_keys \
  --key-id prod-2026-01
```

## 3. Build, Audit `rights_matrix`, and Sign Production Pack

Build the pack with your written publisher `license_doc_ref` and production key, then run the release blocker audit:

```bash
node services/corpus-packager/src/cli.ts \
  --audit-rights services/corpus-packager/out/prod-tr-v1.db \
  --require-production-signoff
```

Any `DEV-*`, `SYNTHETIC*`, `TEST*`, or missing/expired `rights_matrix` entry causes a non-zero exit and blocks deployment.

## 4. Dry-Run & Apply to the New Cloudflare Account

Preview the exact plan offline first:

```bash
node scripts/release/deploy_cloudflare_stack.mjs --dry-run
```

When ready to deploy to the **new** account:

```bash
export CLOUDFLARE_ACCOUNT_ID="<NEW_32_HEX_ACCOUNT_ID>"
export CLOUDFLARE_API_TOKEN="<NEW_ACCOUNT_SCOPED_API_TOKEN>"
export NURAI_FORBIDDEN_CF_ACCOUNT_ID="<MAIN_ACCOUNT_ID>"

node scripts/release/deploy_cloudflare_stack.mjs \
  --apply \
  --pack-db services/corpus-packager/out/prod-tr-v1.db \
  --manifest-json services/corpus-packager/out/manifest.json \
  --channel stable \
  --lang tr
```

## 5. Build Flutter App with `--dart-define-from-file`

Copy `release_keys/prod-2026-01.dart_defines.example.json` to `release_keys/prod.dart_defines.json`, fill in your new Workers/R2 custom domain HTTPS URLs, and build:

```bash
flutter build appbundle --release \
  --dart-define-from-file=release_keys/prod.dart_defines.json
```
