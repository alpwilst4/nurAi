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
import shutil
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any


DEFAULT_R2_CHUNK_BYTES = 250 * 1024 * 1024  # 250 MB (PDF Section 14.1)
SUPPORTED_GGUF_QUANTS = frozenset({"Q4_K_M", "Q4_K_S", "Q5_K_M", "Q6_K", "Q8_0"})


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def build_gguf_export_commands(
    *,
    merged_dir: Path,
    llama_cpp_dir: Path,
    out_gguf: Path,
    quant: str = "Q4_K_M",
    work_dir: Path | None = None,
    python_bin: str | None = None,
    quantize_bin: Path | None = None,
) -> dict[str, Any]:
    quant_upper = quant.upper()
    if quant_upper not in SUPPORTED_GGUF_QUANTS:
        raise ValueError(
            f"Unsupported GGUF quant '{quant}'. Choose from {sorted(SUPPORTED_GGUF_QUANTS)}"
        )
    py = python_bin or sys.executable
    converter = llama_cpp_dir / "convert_hf_to_gguf.py"
    qbin = quantize_bin
    if qbin is None:
        for cand in (
            llama_cpp_dir / "build" / "bin" / "llama-quantize",
            llama_cpp_dir / "build" / "llama-quantize",
        ):
            if cand.exists():
                qbin = cand
                break
        if qbin is None:
            on_path = shutil.which("llama-quantize")
            qbin = Path(on_path) if on_path else (llama_cpp_dir / "build" / "bin" / "llama-quantize")

    tmp_dir = work_dir or out_gguf.parent
    f16_gguf = tmp_dir / f"{out_gguf.stem}-f16.gguf"
    return {
        "f16_gguf": str(f16_gguf),
        "out_gguf": str(out_gguf),
        "quant": quant_upper,
        "convert_cmd": [
            py,
            str(converter),
            str(merged_dir),
            "--outfile",
            str(f16_gguf),
            "--outtype",
            "f16",
        ],
        "quantize_cmd": [
            str(qbin),
            str(f16_gguf),
            str(out_gguf),
            quant_upper,
        ],
    }


def convert_merged_to_gguf(
    *,
    merged_dir: Path,
    llama_cpp_dir: Path,
    out_gguf: Path,
    quant: str = "Q4_K_M",
    work_dir: Path | None = None,
    keep_f16: bool = False,
    dry_run: bool = False,
) -> dict[str, Any]:
    plan = build_gguf_export_commands(
        merged_dir=merged_dir,
        llama_cpp_dir=llama_cpp_dir,
        out_gguf=out_gguf,
        quant=quant,
        work_dir=work_dir,
    )
    if dry_run:
        return {"mode": "dry_run", **plan}

    if not merged_dir.is_dir():
        raise FileNotFoundError(f"Merged Hugging Face model dir not found: {merged_dir}")
    converter_path = Path(plan["convert_cmd"][1])
    if not converter_path.is_file():
        raise FileNotFoundError(f"llama.cpp converter not found: {converter_path}")
    quantize_path = Path(plan["quantize_cmd"][0])
    if not quantize_path.is_file():
        raise FileNotFoundError(f"llama-quantize binary not found: {quantize_path}")

    f16_path = Path(plan["f16_gguf"])
    f16_path.parent.mkdir(parents=True, exist_ok=True)
    out_gguf.parent.mkdir(parents=True, exist_ok=True)

    subprocess.run(plan["convert_cmd"], check=True)
    try:
        subprocess.run(plan["quantize_cmd"], check=True)
    finally:
        if not keep_f16 and f16_path.exists():
            f16_path.unlink()

    return {
        "mode": "converted",
        "out_gguf": str(out_gguf),
        "quant": plan["quant"],
        "size_bytes": out_gguf.stat().st_size,
        "sha256": sha256_file(out_gguf),
    }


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

    p_gguf = sub.add_parser("convert-gguf", help="Convert merged HF weights to quantized GGUF and optionally chunk for R2")
    p_gguf.add_argument("--merged-dir", required=True, type=Path)
    p_gguf.add_argument("--llama-cpp-dir", required=True, type=Path)
    p_gguf.add_argument("--out-gguf", required=True, type=Path)
    p_gguf.add_argument("--quant", default="Q4_K_M", type=str)
    p_gguf.add_argument("--work-dir", default=None, type=Path)
    p_gguf.add_argument("--keep-f16", action="store_true")
    p_gguf.add_argument("--dry-run", action="store_true")
    p_gguf.add_argument("--chunk-out-dir", default=None, type=Path)
    p_gguf.add_argument("--pack-id", default=None, type=str)
    p_gguf.add_argument("--manifest-version", default=None, type=int)
    p_gguf.add_argument("--chunk-mb", default=250, type=int)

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
    elif args.cmd == "convert-gguf":
        res = convert_merged_to_gguf(
            merged_dir=args.merged_dir,
            llama_cpp_dir=args.llama_cpp_dir,
            out_gguf=args.out_gguf,
            quant=args.quant,
            work_dir=args.work_dir,
            keep_f16=args.keep_f16,
            dry_run=args.dry_run,
        )
        if not args.dry_run and args.chunk_out_dir:
            if not args.pack_id or args.manifest_version is None:
                parser.error("--chunk-out-dir requires --pack-id and --manifest-version")
            res["r2_manifest"] = chunk_artifact_for_r2(
                artifact_path=args.out_gguf,
                out_dir=args.chunk_out_dir,
                pack_id=args.pack_id,
                manifest_version=args.manifest_version,
                chunk_size_bytes=args.chunk_mb * 1024 * 1024,
            )
        print(json.dumps(res, indent=2))


if __name__ == "__main__":
    main()
