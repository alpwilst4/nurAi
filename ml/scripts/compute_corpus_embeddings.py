#!/usr/bin/env python3
"""
Computes Matryoshka 256-dim L2-normalized INT8 passage embeddings for Risale-i Nur
corpus bundles using `intfloat/multilingual-e5-small` or `google/embeddinggemma-2`
(compatible with `services/corpus-packager` and `NativeSemanticQueryEmbedder`).

Usage:
  # Local or Colab GPU run with real multilingual neural model:
  python3 ml/scripts/compute_corpus_embeddings.py \
    --corpus-json services/corpus-packager/fixtures/synthetic_corpus.json \
    --out-json out/embeddings.json \
    --model-name intfloat/multilingual-e5-small \
    --model-rev multilingual-e5-small-int8-256 \
    --dim 256

  # Zero-GPU CI / dry-run deterministic mode:
  python3 ml/scripts/compute_corpus_embeddings.py \
    --corpus-json services/corpus-packager/fixtures/synthetic_corpus.json \
    --out-json out/embeddings.json \
    --mock
"""

from __future__ import annotations

import argparse
import base64
import gzip
import hashlib
import json
import math
from pathlib import Path
from typing import Any


def load_json_maybe_gz(path: Path) -> Any:
    if path.suffix == ".gz":
        with gzip.open(path, "rt", encoding="utf-8") as fh:
            return json.load(fh)
    return json.loads(path.read_text(encoding="utf-8"))


def quantize_float_vector_int8(values: list[float], target_dim: int = 256) -> bytes:
    """Truncates (Matryoshka), L2-normalizes, and quantizes to signed INT8 [-127, 127]."""
    sliced = [float(v) for v in values[:target_dim]]
    if len(sliced) < target_dim:
        sliced.extend([0.0] * (target_dim - len(sliced)))

    norm = math.sqrt(sum(v * v for v in sliced))
    out = bytearray(target_dim)
    if norm == 0.0:
        return bytes(out)

    for idx, val in enumerate(sliced):
        q = max(-127, min(127, int(round((val / norm) * 127.0))))
        out[idx] = q & 0xFF
    return bytes(out)


def _deterministic_mock_vector(text: str, dim: int) -> list[float]:
    seed = hashlib.sha256(text.encode("utf-8")).digest()
    vec: list[float] = []
    for i in range(dim):
        b = seed[i % len(seed)]
        sign = 1.0 if ((b >> (i % 8)) & 1) == 0 else -1.0
        vec.append(sign * (((b + i * 17) % 100) / 100.0))
    return vec


def compute_embeddings_for_bundle(
    corpus_bundle: dict[str, Any],
    *,
    model_name: str = "intfloat/multilingual-e5-small",
    model_rev: str = "multilingual-e5-small-int8-256",
    dim: int = 256,
    passage_prefix: str = "passage: ",
    batch_size: int = 32,
    mock: bool = False,
) -> dict[str, Any]:
    rights_by_edition = {
        r["edition_id"]: r for r in corpus_bundle.get("rights", [])
    }

    eligible_passages: list[dict[str, Any]] = []
    skipped_unlicensed = 0
    for p in corpus_bundle.get("passages", []):
        r = rights_by_edition.get(p.get("edition_id", ""))
        if not r or not r.get("allow_vector_index", False):
            skipped_unlicensed += 1
            continue
        eligible_passages.append(p)

    texts = [
        f"{passage_prefix}{p.get('chapter_path', '')} {p.get('original_text', '')}".strip()
        for p in eligible_passages
    ]

    raw_vectors: list[list[float]] = []
    if mock:
        raw_vectors = [_deterministic_mock_vector(t, dim) for t in texts]
    else:
        try:
            import torch  # type: ignore
            from sentence_transformers import SentenceTransformer  # type: ignore
        except ImportError as exc:
            raise SystemExit(
                "sentence-transformers is required for neural embeddings. "
                "Install via `pip install sentence-transformers torch` or pass --mock."
            ) from exc

        if torch.cuda.is_available():
            device = "cuda"
        elif hasattr(torch.backends, "mps") and torch.backends.mps.is_available():
            device = "mps"
        else:
            device = "cpu"

        encoder = SentenceTransformer(model_name, device=device)
        encoded = encoder.encode(
            texts,
            batch_size=batch_size,
            normalize_embeddings=False,
            show_progress_bar=False,
        )
        raw_vectors = [list(map(float, row)) for row in encoded]

    vectors_b64: dict[str, str] = {}
    for passage, vec in zip(eligible_passages, raw_vectors):
        q_bytes = quantize_float_vector_int8(vec, target_dim=dim)
        vectors_b64[passage["passage_id"]] = base64.b64encode(q_bytes).decode("ascii")

    return {
        "embedding_model_name": model_name,
        "embedding_model_rev": model_rev,
        "dimensions": dim,
        "quantization": "int8",
        "passage_count": len(vectors_b64),
        "skipped_unlicensed": skipped_unlicensed,
        "vectors_b64": vectors_b64,
    }


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Compute 256-dim INT8 semantic passage embeddings for corpus-packager."
    )
    parser.add_argument("--corpus-json", required=True)
    parser.add_argument("--out-json", required=True)
    parser.add_argument("--model-name", default="intfloat/multilingual-e5-small")
    parser.add_argument("--model-rev", default="multilingual-e5-small-int8-256")
    parser.add_argument("--dim", type=int, default=256)
    parser.add_argument("--passage-prefix", default="passage: ")
    parser.add_argument("--batch-size", type=int, default=32)
    parser.add_argument("--mock", action="store_true")
    args = parser.parse_args()

    bundle = load_json_maybe_gz(Path(args.corpus_json))
    result = compute_embeddings_for_bundle(
        bundle,
        model_name=args.model_name,
        model_rev=args.model_rev,
        dim=args.dim,
        passage_prefix=args.passage_prefix,
        batch_size=args.batch_size,
        mock=args.mock,
    )

    out_path = Path(args.out_json)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(
        json.dumps(
            {
                "status": "ok",
                "out_json": str(out_path),
                "embedding_model_rev": result["embedding_model_rev"],
                "passage_count": result["passage_count"],
                "skipped_unlicensed": result["skipped_unlicensed"],
            },
            indent=2,
        )
    )


if __name__ == "__main__":
    main()
