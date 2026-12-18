#!/usr/bin/env python3
"""Bridge local multilingual corpus + ontology into leak-free Closed-World RAFT splits.

Reads `{corpus_dir}/tr/sections.jsonl`, `{corpus_dir}/ai_training/glossary.jsonl`,
`{corpus_dir}/ai_training/crosslingual_answer_sft_tr_ar_en.jsonl`, and an ontology JSON,
enforces strict citation & zero-outside-idea gates via `build_closed_world_dataset.py`
and `prepare_leak_free_splits.py`, and writes `corpus_pool.json`, `seed_examples.json`,
`train_raft.jsonl`, `val_raft.jsonl`, `test_raft.jsonl`, and `dataset_report.json`.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from collections import defaultdict
from pathlib import Path
from typing import Any

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

from build_closed_world_dataset import (  # noqa: E402
    build_training_examples,
    has_outside_idea_leak,
    normalize_tr,
    validate_target_output,
)
from prepare_leak_free_splits import prepare_leak_free_splits  # noqa: E402


def _upper_slug(slug: str) -> str:
    cleaned = re.sub(r"[^A-Z0-9]+", "-", (slug or "").upper()).strip("-")
    return cleaned or "BOOK-UNKNOWN"


def _load_jsonl(path: Path) -> list[dict[str, Any]]:
    if not path.is_file():
        return []
    rows: list[dict[str, Any]] = []
    with path.open("r", encoding="utf-8") as fh:
        for line in fh:
            s = line.strip()
            if s:
                rows.append(json.loads(s))
    return rows


def _write_jsonl(path: Path, rows: list[dict[str, Any]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8") as fh:
        for row in rows:
            fh.write(json.dumps(row, ensure_ascii=False) + "\n")


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def _match_theme_codes(
    text: str,
    themes: list[dict[str, Any]],
    *,
    limit: int = 2,
) -> list[str]:
    norm = normalize_tr(text)
    scored: list[tuple[int, str]] = []
    for t in themes:
        hits = 0
        for kw in t.get("trigger_keywords", []):
            nkw = normalize_tr(str(kw))
            if nkw and nkw in norm:
                hits += 1
        for ct in t.get("concept_match_terms", []):
            nct = normalize_tr(str(ct))
            if nct and nct in norm:
                hits += 1
        if hits > 0:
            scored.append((hits, str(t["theme_code"])))
    scored.sort(key=lambda x: (-x[0], x[1]))
    return [code for _, code in scored[:limit]] or ["hakiki_huzur_marifet"]


def build_corpus_pool(tr_sections: list[dict[str, Any]]) -> tuple[
    list[dict[str, Any]],
    dict[str, dict[str, Any]],
    dict[str, list[dict[str, Any]]],
]:
    by_book: dict[str, list[dict[str, Any]]] = defaultdict(list)
    for r in tr_sections:
        if r.get("is_fallback", False):
            continue
        txt = str(r.get("text") or "").strip()
        slug = str(r.get("book_slug") or r.get("book") or "").strip()
        if not txt or not slug:
            continue
        by_book[slug].append({**r, "text": txt})

    corpus_pool: list[dict[str, Any]] = []
    by_align_key: dict[str, dict[str, Any]] = {}
    by_section_id: dict[str, list[dict[str, Any]]] = defaultdict(list)

    for slug in sorted(by_book):
        rows = sorted(
            by_book[slug],
            key=lambda r: (
                str(r.get("unit") or ""),
                int(r.get("section_index") or 0),
                str(r.get("align_key") or ""),
                str(r.get("id") or ""),
            ),
        )
        slug_upper = _upper_slug(slug)
        work_id = f"WORK-{slug_upper}"
        for seq_no, r in enumerate(rows, 1):
            pid = f"TR-{slug_upper}-{seq_no:05d}"
            chapter_path = " / ".join(
                part
                for part in (
                    str(r.get("unit") or "").strip(),
                    str(r.get("section_title") or "").strip(),
                )
                if part
            ) or "Giriş"
            ak = str(r.get("align_key") or "").strip()
            sec_id = str(r.get("section_id") or "").strip()
            item = {
                "passage_id": pid,
                "work_id": work_id,
                "work_title": str(r.get("book_title") or slug),
                "chapter_path": chapter_path,
                "page_ref": sec_id or f"Bölüm {seq_no}",
                "original_text": r["text"],
                "duplicate_cluster_id": ak or pid,
                "align_key": ak,
                "section_id": sec_id,
            }
            corpus_pool.append(item)
            if ak and ak not in by_align_key:
                by_align_key[ak] = item
            if sec_id:
                by_section_id[sec_id].append(item)

    return corpus_pool, by_align_key, by_section_id


def prepare_corpus_training_inputs(
    *,
    corpus_dir: Path,
    ontology_json: Path | None,
    out_dir: Path,
    holdout_work_id: str = "WORK-MUHAKEMAT",
    arm: str = "E_raft_hard_negatives_and_abstention",
    allow_dev_training: bool = False,
    seed: int = 42,
) -> dict[str, Any]:
    tr_sections = _load_jsonl(corpus_dir / "tr" / "sections.jsonl")
    if not tr_sections:
        raise FileNotFoundError(f"Missing or empty {corpus_dir / 'tr' / 'sections.jsonl'}")

    themes: list[dict[str, Any]] = []
    if ontology_json and ontology_json.is_file():
        themes = json.loads(ontology_json.read_text("utf-8"))

    corpus_pool, by_align_key, by_section_id = build_corpus_pool(tr_sections)
    seed_examples: list[dict[str, Any]] = []

    # 1. Grounded glossary entries -> closed-world single-passage explanation examples
    glossary_rows = _load_jsonl(corpus_dir / "ai_training" / "glossary.jsonl")
    for idx, g in enumerate(glossary_rows):
        term = str(g.get("term") or "").strip()
        defn = str(g.get("definition_tr") or "").strip()
        sec_id = str(g.get("section_id") or "").strip()
        if not term or len(defn) < 12 or has_outside_idea_leak(defn):
            continue
        candidates = by_section_id.get(sec_id, [])
        if not candidates:
            continue
        passage = candidates[0]
        pid = passage["passage_id"]
        target = {
            "detected_theme_codes": _match_theme_codes(f"{term} {defn}", themes),
            "claims": [
                {
                    "claim_type": "passage_summary",
                    "text": defn,
                    "cited_passage_ids": [pid],
                    "contains_personal_verdict": False,
                }
            ],
            "abstain": False,
        }
        ok, _ = validate_target_output(target, {pid})
        if not ok:
            continue
        seed_examples.append(
            {
                "example_id": str(g.get("id") or f"GLOSS-{idx:04d}"),
                "work_id": passage["work_id"],
                "duplicate_cluster_id": passage["duplicate_cluster_id"],
                "category": "lexicon_and_translation",
                "allow_model_training": bool(allow_dev_training),
                "is_turkish_fallback": False,
                "expert_approved": bool(allow_dev_training),
                "user_text": f"Risale-i Nur bağlamında '{term}' kavramı neyi ifade eder?",
                "context_passages": [passage],
                "target_json": target,
            }
        )

    # 2. Grounded cross-lingual answer SFT (Turkish answers matched by align_key)
    sft_rows = _load_jsonl(
        corpus_dir / "ai_training" / "crosslingual_answer_sft_tr_ar_en.jsonl"
    )
    for idx, s in enumerate(sft_rows):
        meta = s.get("meta") or {}
        if meta.get("is_fallback", False) or meta.get("answer_lang") != "tr":
            continue
        ak = str(meta.get("align_key") or "").strip()
        passage = by_align_key.get(ak)
        if not passage:
            continue
        msgs = s.get("messages") or []
        user_msg = next((m.get("content", "") for m in msgs if m.get("role") == "user"), "")
        asst_msg = next((m.get("content", "") for m in msgs if m.get("role") == "assistant"), "")
        if not user_msg or len(str(asst_msg).strip()) < 15 or has_outside_idea_leak(str(asst_msg)):
            continue
        pid = passage["passage_id"]
        target = {
            "detected_theme_codes": _match_theme_codes(f"{user_msg} {asst_msg}", themes),
            "claims": [
                {
                    "claim_type": "situation_bridge",
                    "text": str(asst_msg).strip()[:600],
                    "cited_passage_ids": [pid],
                    "contains_personal_verdict": False,
                }
            ],
            "abstain": False,
        }
        ok, _ = validate_target_output(target, {pid})
        if not ok:
            continue
        seed_examples.append(
            {
                "example_id": f"XQA-{idx:05d}",
                "work_id": passage["work_id"],
                "duplicate_cluster_id": passage["duplicate_cluster_id"],
                "category": "single_passage_explanation",
                "allow_model_training": bool(allow_dev_training),
                "is_turkish_fallback": False,
                "expert_approved": bool(allow_dev_training),
                "user_text": str(user_msg).strip(),
                "context_passages": [passage],
                "target_json": target,
            }
        )

    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "corpus_pool.json").write_text(
        json.dumps(corpus_pool, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    (out_dir / "seed_examples.json").write_text(
        json.dumps(seed_examples, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )

    split_report = prepare_leak_free_splits(
        seed_examples, holdout_work_id=holdout_work_id, seed=seed
    )

    train_rows, train_stats = build_training_examples(
        split_report.train, corpus_pool=corpus_pool, arm=arm, seed=seed
    )
    val_rows, val_stats = build_training_examples(
        split_report.val, corpus_pool=corpus_pool, arm=arm, seed=seed + 1
    )
    test_rows, test_stats = build_training_examples(
        split_report.test, corpus_pool=corpus_pool, arm=arm, seed=seed + 2
    )

    train_path = out_dir / "train_raft.jsonl"
    val_path = out_dir / "val_raft.jsonl"
    test_path = out_dir / "test_raft.jsonl"
    _write_jsonl(train_path, train_rows)
    _write_jsonl(val_path, val_rows)
    _write_jsonl(test_path, test_rows)

    report = {
        "corpus_pool_passages": len(corpus_pool),
        "seed_examples": len(seed_examples),
        "holdout_work_id": holdout_work_id,
        "allow_dev_training": allow_dev_training,
        "arm": arm,
        "splits": {
            "train": {"seed_rows": len(split_report.train), "raft_rows": len(train_rows), "stats": train_stats.__dict__},
            "val": {"seed_rows": len(split_report.val), "raft_rows": len(val_rows), "stats": val_stats.__dict__},
            "test": {"seed_rows": len(split_report.test), "raft_rows": len(test_rows), "stats": test_stats.__dict__},
            "dropped_unlicensed": split_report.dropped_unlicensed,
            "dropped_fallback": split_report.dropped_fallback,
        },
        "artifacts": {
            "train_raft_sha256": _sha256_file(train_path),
            "val_raft_sha256": _sha256_file(val_path),
            "test_raft_sha256": _sha256_file(test_path),
        },
    }
    (out_dir / "dataset_report.json").write_text(
        json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    return report


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Build leak-free Closed-World RAFT splits from local corpus."
    )
    parser.add_argument("--corpus-dir", required=True, type=Path)
    parser.add_argument("--ontology-json", type=Path, default=None)
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--holdout-work-id", default="WORK-MUHAKEMAT")
    parser.add_argument("--arm", default="E_raft_hard_negatives_and_abstention")
    parser.add_argument("--allow-dev-training", action="store_true")
    parser.add_argument("--seed", type=int, default=42)
    args = parser.parse_args()

    report = prepare_corpus_training_inputs(
        corpus_dir=args.corpus_dir,
        ontology_json=args.ontology_json,
        out_dir=args.out_dir,
        holdout_work_id=args.holdout_work_id,
        arm=args.arm,
        allow_dev_training=args.allow_dev_training,
        seed=args.seed,
    )
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
