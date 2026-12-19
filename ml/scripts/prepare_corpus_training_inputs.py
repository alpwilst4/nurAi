#!/usr/bin/env python3
"""Bridge local multilingual corpus + ontology + teacher drafts into leak-free Closed-World RAFT splits.

Reads `{corpus_dir}/tr/sections.jsonl`, `{corpus_dir}/ai_training/glossary.jsonl`,
`{corpus_dir}/ai_training/terminology_alignment_tr_ar_en.jsonl`,
`{corpus_dir}/ai_training/crosslingual_answer_sft_tr_ar_en.jsonl`, optional `--teacher-drafts-jsonl`,
and an ontology JSON (or pre-exported `--from-pool-json` / `--seed-examples-json` `.json`/`.json.gz`
on Colab), enforces strict citation & zero-outside-idea gates via `build_closed_world_dataset.py`
and `prepare_leak_free_splits.py`, and writes `corpus_pool.json`, `seed_examples.json`,
`train_raft.jsonl`, `val_raft.jsonl`, `test_raft.jsonl`, and `dataset_report.json`.
"""

from __future__ import annotations

import argparse
import gzip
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


def _load_json_maybe_gz(path: Path) -> Any:
    if path.suffix == ".gz":
        with gzip.open(path, "rt", encoding="utf-8") as fh:
            return json.load(fh)
    return json.loads(path.read_text(encoding="utf-8"))


def _load_jsonl(path: Path) -> list[dict[str, Any]]:
    if not path.is_file():
        return []
    if path.suffix == ".json":
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, list) else []
    rows: list[dict[str, Any]] = []
    with path.open("r", encoding="utf-8") as fh:
        raw = fh.read()
    for line in raw.split("\n"):
        s = line.strip()
        if s:
            rows.append(json.loads(s))
    return rows


def build_corpus_pool_from_bundle(
    bundle: dict[str, Any],
) -> tuple[
    list[dict[str, Any]],
    dict[str, dict[str, Any]],
    dict[tuple[str, str], dict[str, Any]],
    dict[str, list[dict[str, Any]]],
]:
    works_by_id = {str(w["work_id"]): w for w in bundle.get("works", [])}
    editions_by_id = {str(e["edition_id"]): e for e in bundle.get("editions", [])}

    corpus_pool: list[dict[str, Any]] = []
    by_align_key_tr: dict[str, dict[str, Any]] = {}
    by_lang_align_key: dict[tuple[str, str], dict[str, Any]] = {}
    by_section_id_tr: dict[str, list[dict[str, Any]]] = defaultdict(list)

    for p in bundle.get("passages", []):
        work_id = str(p.get("work_id") or "WORK-UNKNOWN")
        edition_id = str(p.get("edition_id") or "")
        work = works_by_id.get(work_id, {})
        edition = editions_by_id.get(edition_id, {})
        lang_code = str(edition.get("lang_code") or "tr").strip().lower()
        orig_lang = str(work.get("original_lang") or "tr").strip().lower()
        pid = str(p["passage_id"])
        ak = str(p.get("duplicate_cluster_id") or "").strip()
        sec_id = str(p.get("page_ref") or "").strip()
        item = {
            "passage_id": pid,
            "work_id": work_id,
            "lang_code": lang_code,
            "original_lang": orig_lang,
            "work_title": str(work.get("canonical_title") or work_id),
            "chapter_path": str(p.get("chapter_path") or "Giriş"),
            "page_ref": sec_id or f"Bölüm {p.get('seq_no', 1)}",
            "original_text": str(p.get("original_text") or ""),
            "duplicate_cluster_id": ak or pid,
            "align_key": ak,
            "section_id": sec_id,
        }
        corpus_pool.append(item)
        if ak:
            pair_key = (lang_code, ak)
            if pair_key not in by_lang_align_key:
                by_lang_align_key[pair_key] = item
            if lang_code == "tr" and ak not in by_align_key_tr:
                by_align_key_tr[ak] = item
        if lang_code == "tr" and sec_id:
            by_section_id_tr[sec_id].append(item)

    return corpus_pool, by_align_key_tr, by_lang_align_key, by_section_id_tr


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


def _load_and_merge_teacher_drafts(
    teacher_drafts_jsonl: Path,
    *,
    by_passage_id: dict[str, dict[str, Any]],
    allow_dev_training: bool,
) -> tuple[list[dict[str, Any]], int, int]:
    """Loads teacher drafts, anchors passages to authoritative corpus_pool, and validates strictly."""
    accepted: list[dict[str, Any]] = []
    dropped = 0
    dev_unreviewed = 0

    for idx, row in enumerate(_load_jsonl(teacher_drafts_jsonl)):
        raw_ctx = row.get("context_passages") or []
        if not raw_ctx and row.get("passage_id"):
            raw_ctx = [{"passage_id": row["passage_id"]}]

        resolved_ctx: list[dict[str, Any]] = []
        for p in raw_ctx:
            pid = str(p.get("passage_id") or "").strip()
            auth = by_passage_id.get(pid)
            if auth is None:
                resolved_ctx = []
                break
            resolved_ctx.append(auth)

        if not resolved_ctx:
            dropped += 1
            continue

        user_text = str(row.get("user_text") or "").strip()
        target_json = row.get("target_json") or {}
        allowed_ids = {str(p["passage_id"]) for p in resolved_ctx}
        ok, _ = validate_target_output(target_json, allowed_ids)
        if not ok or len(user_text) < 12 or has_outside_idea_leak(user_text):
            dropped += 1
            continue

        already_approved = bool(row.get("expert_approved", False))
        effective_approved = already_approved or bool(allow_dev_training)
        if allow_dev_training and not already_approved:
            dev_unreviewed += 1

        primary = resolved_ctx[0]
        accepted.append(
            {
                "example_id": str(row.get("example_id") or f"TDR-{idx:05d}"),
                "work_id": primary["work_id"],
                "lang_code": str(row.get("lang_code") or primary.get("lang_code") or "tr"),
                "duplicate_cluster_id": primary["duplicate_cluster_id"],
                "category": str(row.get("category") or "single_passage_explanation"),
                "allow_model_training": bool(
                    row.get("allow_model_training", False) or allow_dev_training
                ),
                "is_turkish_fallback": bool(row.get("is_turkish_fallback", False)),
                "expert_approved": effective_approved,
                "user_text": user_text,
                "context_passages": resolved_ctx,
                "target_json": target_json,
            }
        )

    return accepted, dropped, dev_unreviewed


def prepare_corpus_training_inputs(
    *,
    corpus_dir: Path | None = None,
    ontology_json: Path | None = None,
    out_dir: Path,
    holdout_work_id: str = "WORK-MUHAKEMAT",
    arm: str = "E_raft_hard_negatives_and_abstention",
    allow_dev_training: bool = False,
    seed: int = 42,
    abstention_ratio: float = 0.22,
    teacher_drafts_jsonl: Path | list[Path] | None = None,
    from_pool_json: Path | None = None,
    from_bundle_json: Path | None = None,
    seed_examples_json: Path | None = None,
    write_gz_pool: bool = False,
) -> dict[str, Any]:
    themes: list[dict[str, Any]] = []
    if ontology_json and ontology_json.is_file():
        themes = json.loads(ontology_json.read_text("utf-8"))

    seed_examples: list[dict[str, Any]] = []
    source_counts: dict[str, int] = {
        "glossary": 0,
        "terminology_alignment": 0,
        "crosslingual_sft": 0,
        "preloaded_seed": 0,
        "teacher_drafts": 0,
        "teacher_drafts_dropped": 0,
        "dev_unreviewed_teacher_drafts": 0,
    }

    by_align_key: dict[str, dict[str, Any]] = {}
    by_lang_align_key: dict[tuple[str, str], dict[str, Any]] = {}
    by_section_id: dict[str, list[dict[str, Any]]] = defaultdict(list)

    if from_pool_json is not None:
        raw_pool = _load_json_maybe_gz(from_pool_json)
        corpus_pool = raw_pool["passages"] if isinstance(raw_pool, dict) else raw_pool
        if not corpus_pool:
            raise FileNotFoundError(f"Empty pool in {from_pool_json}")
        if seed_examples_json is not None and seed_examples_json.is_file():
            loaded_seeds = _load_json_maybe_gz(seed_examples_json)
            for row in loaded_seeds:
                if allow_dev_training:
                    row = {
                        **row,
                        "allow_model_training": True,
                        "expert_approved": True,
                    }
                seed_examples.append(row)
            source_counts["preloaded_seed"] = len(loaded_seeds)
    elif from_bundle_json is not None:
        bundle = _load_json_maybe_gz(from_bundle_json)
        (
            corpus_pool,
            by_align_key,
            by_lang_align_key,
            by_section_id,
        ) = build_corpus_pool_from_bundle(bundle)
        if not corpus_pool:
            raise FileNotFoundError(f"Empty passages in {from_bundle_json}")
    else:
        if corpus_dir is None:
            raise ValueError("Provide --corpus-dir, --from-bundle-json, or --from-pool-json")
        tr_sections = _load_jsonl(corpus_dir / "tr" / "sections.jsonl")
        if not tr_sections:
            raise FileNotFoundError(
                f"Missing or empty {corpus_dir / 'tr' / 'sections.jsonl'}"
            )
        corpus_pool, by_align_key, by_section_id = build_corpus_pool(tr_sections)
        for ak, item in by_align_key.items():
            by_lang_align_key[("tr", ak)] = item

    if from_pool_json is None and corpus_dir is not None:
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
                        "claim_type": "lexical_gloss",
                        "text": defn[:280],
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
            source_counts["glossary"] += 1

        # 2. Grounded multilingual terminology alignment (TR / AR / EN) -> lexical_gloss
        term_rows = _load_jsonl(
            corpus_dir / "ai_training" / "terminology_alignment_tr_ar_en.jsonl"
        )
        for idx, t in enumerate(term_rows):
            term_tr = str(t.get("term_tr") or "").strip()
            term_ar = str(t.get("term_ar") or "").strip()
            term_en = str(t.get("term_en") or "").strip()
            if not term_tr or (not term_ar and not term_en):
                continue

            align_keys: list[str] = [
                str(k).strip() for k in (t.get("source_align_keys") or []) if str(k).strip()
            ]
            for ue in t.get("usage_examples") or []:
                ak_u = str(ue.get("align_key") or "").strip()
                if ak_u and ak_u not in align_keys:
                    align_keys.append(ak_u)

            passage = next(
                (by_align_key[ak] for ak in align_keys if ak in by_align_key),
                None,
            )
            if passage is None:
                continue

            parts = [f"'{term_tr}' ıstılahı verilen pasaj bağlamında"]
            if term_ar:
                parts.append(f"Arapça '{term_ar}'")
            if term_en:
                parts.append(f"İngilizce '{term_en}'")
            claim_text = " ".join(parts) + " karşılıklarıyla kullanılır."
            if has_outside_idea_leak(claim_text):
                continue

            pid = passage["passage_id"]
            target = {
                "detected_theme_codes": _match_theme_codes(
                    f"{term_tr} {passage['chapter_path']} {passage['original_text'][:200]}",
                    themes,
                ),
                "claims": [
                    {
                        "claim_type": "lexical_gloss",
                        "text": claim_text[:280],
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
                    "example_id": f"TERM-{idx:04d}",
                    "work_id": passage["work_id"],
                    "duplicate_cluster_id": passage["duplicate_cluster_id"],
                    "category": "lexicon_and_translation",
                    "allow_model_training": bool(allow_dev_training),
                    "is_turkish_fallback": False,
                    "expert_approved": bool(allow_dev_training),
                    "user_text": (
                        f"Bu pasajda geçen '{term_tr}' kavramının Arapça ve İngilizce karşılığı nedir?"
                    ),
                    "context_passages": [passage],
                    "target_json": target,
                }
            )
            source_counts["terminology_alignment"] += 1

        # 3. Grounded cross-lingual answer SFT (TR, AR, EN matched by (answer_lang, align_key))
        sft_rows = _load_jsonl(
            corpus_dir / "ai_training" / "crosslingual_answer_sft_tr_ar_en.jsonl"
        )
        for idx, s in enumerate(sft_rows):
            meta = s.get("meta") or {}
            ans_lang = str(meta.get("answer_lang") or "tr").strip().lower()
            if meta.get("is_fallback", False) or ans_lang not in {"tr", "ar", "en"}:
                continue
            ak = str(meta.get("align_key") or "").strip()
            passage = by_lang_align_key.get((ans_lang, ak))
            if not passage:
                continue
            msgs = s.get("messages") or []
            user_msg = next((m.get("content", "") for m in msgs if m.get("role") == "user"), "")
            asst_msg = next(
                (m.get("content", "") for m in msgs if m.get("role") == "assistant"), ""
            )
            if (
                not user_msg
                or len(str(asst_msg).strip()) < 15
                or has_outside_idea_leak(str(asst_msg))
            ):
                continue
            pid = passage["passage_id"]
            target = {
                "detected_theme_codes": _match_theme_codes(
                    f"{user_msg} {asst_msg}", themes
                ),
                "claims": [
                    {
                        "claim_type": "situation_bridge",
                        "text": str(asst_msg).strip()[:280],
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
                    "example_id": f"XQA-{ans_lang.upper()}-{idx:05d}",
                    "work_id": passage["work_id"],
                    "lang_code": ans_lang,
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
            source_counts["crosslingual_sft"] += 1

    # 4. Optional validated teacher drafts (repeatable; anchored to authoritative corpus_pool)
    td_paths: list[Path] = []
    if isinstance(teacher_drafts_jsonl, list):
        td_paths = [p for p in teacher_drafts_jsonl if p is not None and p.is_file()]
    elif teacher_drafts_jsonl is not None and teacher_drafts_jsonl.is_file():
        td_paths = [teacher_drafts_jsonl]

    if td_paths:
        by_passage_id = {str(p["passage_id"]): p for p in corpus_pool}
        seen_ids = {str(r["example_id"]) for r in seed_examples}
        for td_path in td_paths:
            td_rows, td_dropped, td_dev = _load_and_merge_teacher_drafts(
                td_path,
                by_passage_id=by_passage_id,
                allow_dev_training=allow_dev_training,
            )
            for r in td_rows:
                if r["example_id"] not in seen_ids:
                    seed_examples.append(r)
                    seen_ids.add(r["example_id"])
                    source_counts["teacher_drafts"] += 1
            source_counts["teacher_drafts_dropped"] += td_dropped
            source_counts["dev_unreviewed_teacher_drafts"] += td_dev

    out_dir.mkdir(parents=True, exist_ok=True)
    if from_pool_json is None:
        (out_dir / "corpus_pool.json").write_text(
            json.dumps(corpus_pool, ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
        (out_dir / "seed_examples.json").write_text(
            json.dumps(seed_examples, ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
        if write_gz_pool:
            with gzip.open(out_dir / "corpus_pool.json.gz", "wt", encoding="utf-8") as fh:
                json.dump(corpus_pool, fh, ensure_ascii=False)
            with gzip.open(out_dir / "seed_examples.json.gz", "wt", encoding="utf-8") as fh:
                json.dump(seed_examples, fh, ensure_ascii=False)

    split_report = prepare_leak_free_splits(
        seed_examples, holdout_work_id=holdout_work_id, seed=seed
    )

    train_rows, train_stats = build_training_examples(
        split_report.train,
        corpus_pool=corpus_pool,
        arm=arm,
        seed=seed,
        abstention_ratio=abstention_ratio,
    )
    val_rows, val_stats = build_training_examples(
        split_report.val,
        corpus_pool=corpus_pool,
        arm=arm,
        seed=seed + 1,
        abstention_ratio=abstention_ratio,
    )
    test_rows, test_stats = build_training_examples(
        split_report.test,
        corpus_pool=corpus_pool,
        arm=arm,
        seed=seed + 2,
        abstention_ratio=abstention_ratio,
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
        "source_counts": source_counts,
        "holdout_work_id": holdout_work_id,
        "allow_dev_training": allow_dev_training,
        "arm": arm,
        "splits": {
            "train": {
                "seed_rows": len(split_report.train),
                "raft_rows": len(train_rows),
                "stats": train_stats.__dict__,
            },
            "val": {
                "seed_rows": len(split_report.val),
                "raft_rows": len(val_rows),
                "stats": val_stats.__dict__,
            },
            "test": {
                "seed_rows": len(split_report.test),
                "raft_rows": len(test_rows),
                "stats": test_stats.__dict__,
            },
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
        description="Build leak-free Closed-World RAFT splits from local corpus or exported pool."
    )
    parser.add_argument("--corpus-dir", type=Path, default=None)
    parser.add_argument("--from-pool-json", type=Path, default=None)
    parser.add_argument("--from-bundle-json", type=Path, default=None)
    parser.add_argument("--seed-examples-json", type=Path, default=None)
    parser.add_argument(
        "--teacher-drafts-jsonl",
        type=Path,
        action="append",
        default=[],
        help="Repeatable path to validated teacher drafts JSONL",
    )
    parser.add_argument("--ontology-json", type=Path, default=None)
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--holdout-work-id", default="WORK-MUHAKEMAT")
    parser.add_argument("--arm", default="E_raft_hard_negatives_and_abstention")
    parser.add_argument("--allow-dev-training", action="store_true")
    parser.add_argument("--write-gz-pool", action="store_true")
    parser.add_argument("--abstention-ratio", type=float, default=0.22)
    parser.add_argument("--seed", type=int, default=42)
    args = parser.parse_args()

    if args.corpus_dir is None and args.from_pool_json is None and args.from_bundle_json is None:
        parser.error("Provide --corpus-dir, --from-bundle-json, or --from-pool-json")

    report = prepare_corpus_training_inputs(
        corpus_dir=args.corpus_dir,
        ontology_json=args.ontology_json,
        out_dir=args.out_dir,
        holdout_work_id=args.holdout_work_id,
        arm=args.arm,
        allow_dev_training=args.allow_dev_training,
        seed=args.seed,
        abstention_ratio=args.abstention_ratio,
        teacher_drafts_jsonl=args.teacher_drafts_jsonl or None,
        from_pool_json=args.from_pool_json,
        from_bundle_json=args.from_bundle_json,
        seed_examples_json=args.seed_examples_json,
        write_gz_pool=args.write_gz_pool,
    )
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
