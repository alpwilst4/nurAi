"""Mobile model packaging pipeline: LoRA merge, GGUF/LiteRT export specs, and 250 MB R2 chunker.

Splits any final quantized mobile artifact (e.g. `qwen3.5-2b-risale-q4_k_m.gguf` or
`gemma4-e2b-risale-text.litertlm`) into immutable <= 250 MB chunks under Cloudflare's
512 MB CDN object cache limit (PDF Section 14.1) and produces a SHA-256 manifest
directly compatible with `packages/updater_data/ChunkedPackDownloader`.
"""

from __future__ import annotations

import argparse
import hashlib
import json
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any


DEFAULT_R2_CHUNK_BYTES = 250 * 1024 * 1024  # 250 MB (PDF Section 14.1)


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def chunk_artifact_for_r2(
    *,
    artifact_path: Path,
    out_dir: Path,
    pack_id: str,
    manifest_version: int,
    lang_code: str = "tr",
    min_app_version: str = "1.0.0",
    chunk_size_bytes: int = DEFAULT_R2_CHUNK_BYTES,
) -> dict[str, Any]:
    if not artifact_path.exists():
        raise FileNotFoundError(f"Model artifact not found: {artifact_path}")
    if chunk_size_bytes <= 0:
        raise ValueError("chunk_size_bytes must be positive")

    out_dir.mkdir(parents=True, exist_ok=True)
    full_hasher = hashlib.sha256()
    chunks_meta: list[dict[str, Any]] = []

    with artifact_path.open("rb") as src:
        idx = 0
        while True:
            buf = src.read(chunk_size_bytes)
            if not buf:
                break
            full_hasher.update(buf)
            chunk_name = f"chunk-{idx:03d}.bin"
            chunk_file = out_dir / chunk_name
            chunk_file.write_bytes(buf)
            chunks_meta.append(
                {
                    "index": idx,
                    "relative_url": f"models/{pack_id}/{chunk_name}",
                    "size_bytes": len(buf),
                    "sha256": sha256_bytes(buf),
                }
            )
            idx += 1

    now = datetime.now(timezone.utc)
    expires = now + timedelta(days=180)
    manifest_payload = {
        "manifest_version": manifest_version,
        "pack_id": pack_id,
        "channel": "stable",
        "lang_code": lang_code,
        "min_app_version": min_app_version,
        "issued_at_utc": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "expires_at_utc": expires.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "full_artifact_sha256": full_hasher.hexdigest(),
        "chunks": chunks_meta,
        "revoked_card_ids": [],
        "revoked_pack_ids": [],
    }

    manifest_path = out_dir / "model_manifest_unsigned.json"
    manifest_path.write_text(
        json.dumps(manifest_payload, indent=2) + "\n", encoding="utf-8"
    )
    return manifest_payload


def merge_lora_adapter(
    *,
    base_model_id: str,
    adapter_dir: Path,
    merged_out_dir: Path,
) -> Path:
    """Merges trained LoRA weights into FP16/BF16 base weights prior to GGUF/LiteRT quantization."""
    import torch  # type: ignore[import-not-found]
    from peft import PeftModel  # type: ignore[import-not-found]
    from transformers import AutoModelForCausalLM, AutoTokenizer  # type: ignore[import-not-found]

    merged_out_dir.mkdir(parents=True, exist_ok=True)
    base_model = AutoModelForCausalLM.from_pretrained(
        base_model_id,
        torch_dtype=torch.bfloat16,
        device_map="auto",
    )
    peft_model = PeftModel.from_pretrained(base_model, str(adapter_dir))
    merged = peft_model.merge_and_unload()
    merged.save_pretrained(str(merged_out_dir), safe_serialization=True)

    tokenizer = AutoTokenizer.from_pretrained(str(adapter_dir))
    tokenizer.save_pretrained(str(merged_out_dir))
    return merged_out_dir


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Merge LoRA adapter and/or chunk quantized mobile model for Cloudflare R2."
    )
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_chunk = sub.add_parser("chunk-r2", help="Split final GGUF/LiteRT model into <=250MB R2 chunks")
    p_chunk.add_argument("--artifact", required=True, type=Path)
    p_chunk.add_argument("--out-dir", required=True, type=Path)
    p_chunk.add_argument("--pack-id", required=True, type=str)
    p_chunk.add_argument("--manifest-version", required=True, type=int)
    p_chunk.add_argument("--chunk-mb", default=250, type=int)

    p_merge = sub.add_parser("merge-lora", help="Merge LoRA adapter into base Hugging Face weights")
    p_merge.add_argument("--base-model", required=True, type=str)
    p_merge.add_argument("--adapter-dir", required=True, type=Path)
    p_merge.add_argument("--out-dir", required=True, type=Path)

    args = parser.parse_args()
    if args.cmd == "chunk-r2":
        manifest = chunk_artifact_for_r2(
            artifact_path=args.artifact,
            out_dir=args.out_dir,
            pack_id=args.pack_id,
            manifest_version=args.manifest_version,
            chunk_size_bytes=args.chunk_mb * 1024 * 1024,
        )
        print(json.dumps(manifest, indent=2))
    elif args.cmd == "merge-lora":
        out = merge_lora_adapter(
            base_model_id=args.base_model,
            adapter_dir=args.adapter_dir,
            merged_out_dir=args.out_dir,
        )
        print(json.dumps({"merged_dir": str(out)}, indent=2))


if __name__ == "__main__":
    main()
