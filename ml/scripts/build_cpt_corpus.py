#!/usr/bin/env python3
"""Build deduplicated, leak-free Stage-1 Continued Pre-Training (CPT) JSONL corpus.

Reads a `corpus-packager` source bundle (`.json` or `.json.gz`) containing all
TR (Ottoman-Turkish original), AR (including Arabic originals such as Isarat
al-I'caz, al-Mathnawi al-Arabi, Kizil I'caz, Ta'likat, Damascus Sermon, and
Cevsen), and EN editions plus trilingual lexicon entries.

Strict invariants:
- Enforces rights (`allow_model_training == True` or `--allow-dev-training`).
- Holds out `--holdout-work-id` (all TR/AR/EN editions) completely so downstream
  evaluation on that book stays 100% leak-free.
- Deduplicates identical passage texts via SHA-256 of whitespace-normalized text.
- Splits oversized texts cleanly on paragraph/line boundaries with overlap.
- Groups train/val splits deterministically by `(work_id, duplicate_cluster_id)`.
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import re
from collections import Counter
from pathlib import Path
from typing import Any


def load_json_maybe_gz(path: Path) -> Any:
    if path.suffix == ".gz":
        with gzip.open(path, "rt", encoding="utf-8") as fh:
            return json.load(fh)
    return json.loads(path.read_text(encoding="utf-8"))


def _norm_ws_hash(text: str) -> str:
    collapsed = re.sub(r"\s+", " ", text).strip()
    return hashlib.sha256(collapsed.encode("utf-8")).hexdigest()


def _deterministic_bucket(group_key: str, seed: int) -> float:
    digest = hashlib.sha256(f"{seed}:{group_key}".encode("utf-8")).digest()
    return int.from_bytes(digest[:8], "big") / float(1 << 64)


def split_text_with_overlap(
    text: str,
    *,
    max_chars: int = 4500,
    overlap_chars: int = 200,
) -> list[str]:
    """Splits long passages on paragraph/line boundaries into <= max_chars chunks."""
    cleaned = text.strip()
    if not cleaned:
        return []
    if len(cleaned) <= max_chars:
        return [cleaned]

    paragraphs = [p.strip() for p in re.split(r"\n{2,}", cleaned) if p.strip()]
    units: list[str] = []
    for para in paragraphs:
        if len(para) <= max_chars:
            units.append(para)
            continue
        lines = [ln.strip() for ln in para.split("\n") if ln.strip()]
        for ln in lines:
            if len(ln) <= max_chars:
                units.append(ln)
            else:
                step = max(1, max_chars - max(0, overlap_chars))
                for offset in range(0, len(ln), step):
                    piece = ln[offset : offset + max_chars].strip()
                    if piece:
                        units.append(piece)
                    if offset + max_chars >= len(ln):
                        break

    chunks: list[str] = []
    current = ""
    for unit in units:
        if not current:
            current = unit
            continue
        candidate_len = len(current) + 2 + len(unit)
        if candidate_len <= max_chars:
            current = f"{current}\n\n{unit}"
        else:
            chunks.append(current.strip())
            if overlap_chars > 0:
                tail = current[-overlap_chars:].lstrip()
                if " " in tail:
                    tail = tail.split(" ", 1)[1]
                prefixed = f"{tail}\n\n{unit}".strip() if tail else unit
                current = prefixed if len(prefixed) <= max_chars else unit
            else:
                current = unit
    if current.strip():
        chunks.append(current.strip())
    return chunks


def _build_lexicon_blocks(
    lexicon: list[dict[str, Any]],
    *,
    entries_per_block: int = 10,
) -> list[dict[str, Any]]:
    formatted_lines: list[str] = []
    for entry in lexicon:
        headword = str(entry.get("headword") or "").strip()
        gloss = str(entry.get("short_gloss") or "").strip()
        if not headword or not gloss:
            continue
        ottoman = str(entry.get("ottoman_script") or "").strip()
        synonyms = [
            str(s).strip()
            for s in (entry.get("synonyms") or [])
            if str(s).strip() and str(s).strip() != headword
        ]
        parts = [f"- {headword}"]
        if ottoman:
            parts.append(f"({ottoman})")
        if synonyms:
            parts.append(f"[Eş/Çeviri: {', '.join(synonyms[:4])}]")
        parts.append(f": {gloss}")
        formatted_lines.append(" ".join(parts))

    blocks: list[dict[str, Any]] = []
    for idx in range(0, len(formatted_lines), entries_per_block):
        group = formatted_lines[idx : idx + entries_per_block]
        block_no = (idx // entries_per_block) + 1
        text = (
            "### Eser: Risale-i Nur Istılahat ve Çok Dilli Lügat "
            "| Dil: tr-ar-en | Asıl Dil: ar-tr | "
            f"Bölüm: Grup {block_no}\n"
            + "\n".join(group)
        )
        blocks.append(
            {
                "id": f"CPT-LEX-{block_no:04d}",
                "work_id": "WORK-LEXICON",
                "lang_code": "multi",
                "original_lang": "multi",
                "duplicate_cluster_id": f"LEX-{block_no:04d}",
                "text": text,
            }
        )
    return blocks


def _write_jsonl(path: Path, rows: list[dict[str, Any]], *, gzip_copy: bool = False) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8") as fh:
        for row in rows:
            fh.write(json.dumps(row, ensure_ascii=False) + "\n")
    if gzip_copy:
        gz_path = Path(f"{path}.gz")
        with gzip.open(gz_path, "wt", encoding="utf-8") as fh:
            for row in rows:
                fh.write(json.dumps(row, ensure_ascii=False) + "\n")


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for block in iter(lambda: fh.read(65536), b""):
            h.update(block)
    return h.hexdigest()


def build_cpt_corpus(
    bundle: dict[str, Any],
    *,
    out_dir: Path,
    holdout_work_id: str = "WORK-MUHAKEMAT",
    max_chars: int = 4500,
    overlap_chars: int = 200,
    val_ratio: float = 0.02,
    seed: int = 42,
    allow_dev_training: bool = False,
    write_gz: bool = False,
    entries_per_lexicon_block: int = 10,
) -> dict[str, Any]:
    works_by_id = {str(w["work_id"]): w for w in bundle.get("works", [])}
    editions_by_id = {str(e["edition_id"]): e for e in bundle.get("editions", [])}
    rights_by_ed = {str(r["edition_id"]): r for r in bundle.get("rights", [])}

    dropped_unlicensed = 0
    dropped_holdout = 0
    deduped_passages = 0
    seen_text_hashes: set[str] = set()
    rows_all: list[dict[str, Any]] = []

    for p in bundle.get("passages", []):
        work_id = str(p.get("work_id") or "")
        edition_id = str(p.get("edition_id") or "")
        if work_id == holdout_work_id:
            dropped_holdout += 1
            continue

        rights = rights_by_ed.get(edition_id, {})
        allowed = bool(rights.get("allow_model_training", False)) or allow_dev_training
        if not allowed:
            dropped_unlicensed += 1
            continue

        raw_text = str(p.get("original_text") or "").strip()
        if len(raw_text) < 20:
            continue

        text_hash = _norm_ws_hash(raw_text)
        if text_hash in seen_text_hashes:
            deduped_passages += 1
            continue
        seen_text_hashes.add(text_hash)

        work = works_by_id.get(work_id, {})
        edition = editions_by_id.get(edition_id, {})
        title = str(work.get("canonical_title") or work_id)
        lang_code = str(edition.get("lang_code") or "tr")
        orig_lang = str(work.get("original_lang") or "tr")
        chapter = str(p.get("chapter_path") or "Giriş").strip()
        cluster_id = str(p.get("duplicate_cluster_id") or p.get("passage_id") or text_hash[:12])
        pid = str(p.get("passage_id") or text_hash[:12])

        chunks = split_text_with_overlap(
            raw_text, max_chars=max_chars, overlap_chars=overlap_chars
        )
        for idx, chunk in enumerate(chunks, 1):
            suffix = f" (Parça {idx})" if len(chunks) > 1 else ""
            header = (
                f"### Eser: {title} | Dil: {lang_code} | Asıl Dil: {orig_lang} "
                f"| Bölüm: {chapter}{suffix}"
            )
            rows_all.append(
                {
                    "id": f"CPT-{pid}" if len(chunks) == 1 else f"CPT-{pid}-C{idx:03d}",
                    "work_id": work_id,
                    "lang_code": lang_code,
                    "original_lang": orig_lang,
                    "duplicate_cluster_id": f"{work_id}::{cluster_id}",
                    "text": f"{header}\n{chunk}",
                }
            )

    lexicon_blocks = _build_lexicon_blocks(
        list(bundle.get("lexicon", [])),
        entries_per_block=entries_per_lexicon_block,
    )
    rows_all.extend(lexicon_blocks)

    train_rows: list[dict[str, Any]] = []
    val_rows: list[dict[str, Any]] = []
    for row in rows_all:
        group_key = str(row["duplicate_cluster_id"])
        bucket = _deterministic_bucket(group_key, seed)
        target = val_rows if bucket < val_ratio else train_rows
        target.append(
            {
                "id": row["id"],
                "work_id": row["work_id"],
                "lang_code": row["lang_code"],
                "original_lang": row["original_lang"],
                "text": row["text"],
            }
        )

    out_dir.mkdir(parents=True, exist_ok=True)
    train_path = out_dir / "train_cpt.jsonl"
    val_path = out_dir / "val_cpt.jsonl"
    _write_jsonl(train_path, train_rows, gzip_copy=write_gz)
    _write_jsonl(val_path, val_rows, gzip_copy=write_gz)

    chars_by_lang: Counter[str] = Counter()
    rows_by_lang: Counter[str] = Counter()
    for r in rows_all:
        lc = str(r["lang_code"])
        rows_by_lang[lc] += 1
        chars_by_lang[lc] += len(r["text"])

    total_chars = sum(chars_by_lang.values())
    est_tokens = int(round(total_chars / 3.5))

    report = {
        "holdout_work_id": holdout_work_id,
        "allow_dev_training": allow_dev_training,
        "max_chars": max_chars,
        "overlap_chars": overlap_chars,
        "val_ratio": val_ratio,
        "total_rows": len(rows_all),
        "train_rows": len(train_rows),
        "val_rows": len(val_rows),
        "lexicon_blocks": len(lexicon_blocks),
        "dropped_unlicensed": dropped_unlicensed,
        "dropped_holdout": dropped_holdout,
        "deduped_passages": deduped_passages,
        "rows_by_lang": dict(sorted(rows_by_lang.items())),
        "chars_by_lang": dict(sorted(chars_by_lang.items())),
        "total_chars": total_chars,
        "estimated_tokens": est_tokens,
        "artifacts": {
            "train_cpt_sha256": _sha256_file(train_path),
            "val_cpt_sha256": _sha256_file(val_path),
        },
    }
    (out_dir / "cpt_report.json").write_text(
        json.dumps(report, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    return report


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Build deduplicated leak-free Stage-1 CPT JSONL corpus from bundle."
    )
    parser.add_argument("--bundle-json", required=True, type=Path)
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--holdout-work-id", default="WORK-MUHAKEMAT")
    parser.add_argument("--max-chars", type=int, default=4500)
    parser.add_argument("--overlap-chars", type=int, default=200)
    parser.add_argument("--val-ratio", type=float, default=0.02)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--allow-dev-training", action="store_true")
    parser.add_argument("--write-gz", action="store_true")
    args = parser.parse_args()

    bundle = load_json_maybe_gz(args.bundle_json)
    report = build_cpt_corpus(
        bundle,
        out_dir=args.out_dir,
        holdout_work_id=args.holdout_work_id,
        max_chars=args.max_chars,
        overlap_chars=args.overlap_chars,
        val_ratio=args.val_ratio,
        seed=args.seed,
        allow_dev_training=args.allow_dev_training,
        write_gz=args.write_gz,
    )
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
