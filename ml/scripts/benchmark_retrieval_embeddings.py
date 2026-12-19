#!/usr/bin/env python3
"""Benchmark SQLite FTS5 BM25 baseline vs. hybrid FTS5 + 256-dim INT8 vector retrieval.

Mirrors `packages/corpus_data/lib/src/sqlite_corpus_repository.dart` and enforces the
promotion gate from `services/ai-eval-service/src/domain/metrics.ts`:
  - Candidate hybrid nDCG@10 - FTS5 baseline nDCG@10 >= +0.05
  - Zero regression on exact-quote queries (`exact_quote_regression <= 0`)
"""

from __future__ import annotations

import argparse
import base64
import json
import math
import re
import sqlite3
import struct
import time
from pathlib import Path
from typing import Any, Sequence

from compute_corpus_embeddings import (
    _deterministic_mock_vector,
    quantize_float_vector_int8,
)

_ARABIC_DIACRITICS_RE = re.compile(r"[\u0640\u064B-\u065F\u0670]")
_APOSTROPHES_RE = re.compile(r"[’‘'`´]")
_NON_ALNUM_RE = re.compile(r"[^a-z0-9\u0600-\u06FF\s]")
_WHITESPACE_RE = re.compile(r"\s+")


def normalize_for_search(raw: str) -> str:
    """Deterministic Turkish/Ottoman/Arabic search normalizer matching Dart & TS."""
    s = _ARABIC_DIACRITICS_RE.sub("", raw)
    s = s.replace("İ", "i").replace("I", "i").replace("ı", "i").lower()
    for src, dst in (
        ("ç", "c"),
        ("ğ", "g"),
        ("ö", "o"),
        ("ş", "s"),
        ("ü", "u"),
        ("â", "a"),
        ("î", "i"),
        ("û", "u"),
    ):
        s = s.replace(src, dst)
    s = _APOSTROPHES_RE.sub("", s)
    s = _NON_ALNUM_RE.sub(" ", s)
    return _WHITESPACE_RE.sub(" ", s).strip()


TURKISH_STOPWORDS = frozenset(
    {
        "ve", "veya", "ile", "icin", "ama", "fakat", "lakin", "cunku", "gibi", "kadar",
        "daha", "cok", "az", "bu", "su", "bir", "de", "da", "ki", "mi", "mu", "ne",
        "nedir", "nasil", "neden", "nicin", "ben", "sen", "biz", "siz", "bana", "beni",
        "benim", "sana", "seni", "kendi", "kendimi", "kendini", "her", "hic", "tum",
        "butun", "olarak", "olan", "olur", "degil", "var", "yok", "yuzunden",
        "karsisinda", "icinde", "uzerinde", "hakkinda", "baglaminda", "konusunda",
        "pasaj", "pasajda", "metin", "metinde", "metinlerinde", "risale", "risalei",
        "nur", "gore", "son", "uzun", "suredir", "devam", "eden", "artik", "hissediyorum",
        "istiyorum", "misin", "musun", "midir", "mudur", "sozu", "ifade", "eder",
        "anlatilir", "aciklaniyor", "izah", "edilir", "birlikte", "onerir", "karsilastirir",
        "kimse", "yildir", "etti", "geceleri", "icim", "icimdeki",
    }
)

_TURKISH_IRREGULAR_STEM_PREFIXES: tuple[tuple[str, str], ...] = (
    ("sabr", "sabir"),
    ("sukr", "sukur"),
    ("zikr", "zikir"),
    ("fikr", "fikir"),
    ("omr", "omur"),
    ("kabr", "kabir"),
    ("nefs", "nefis"),
    ("rizk", "rizik"),
    ("vakt", "vakit"),
    ("akl", "akil"),
    ("kalb", "kalp"),
    ("hukm", "hukum"),
    ("zulm", "zulum"),
    ("ilm", "ilim"),
    ("hastalig", "hastalik"),
    ("kirginlig", "kirginlik"),
    ("haksizlig", "haksizlik"),
    ("yalnizlig", "yalnizlik"),
    ("umutsuzlug", "umutsuzluk"),
)

_TURKISH_SUFFIXES: tuple[str, ...] = (
    "larindan", "lerinden", "larini", "lerini", "larina", "lerine",
    "lardan", "lerden", "larda", "lerde", "larim", "lerim", "lari", "leri",
    "indan", "inden", "undan", "unden", "imiz", "umuz", "iniz", "unuz",
    "lar", "ler", "dan", "den", "tan", "ten", "yim", "yum", "im", "um",
    "in", "un", "da", "de", "ta", "te", "ya", "ye", "yi", "yu",
    "i", "u", "a", "e",
)


def expand_turkish_stems(token: str) -> list[str]:
    """Produces normalized token plus deterministic Turkish root/stem variants."""
    variants: list[str] = [token]
    for prefix, root in _TURKISH_IRREGULAR_STEM_PREFIXES:
        if token.startswith(prefix) and root not in variants:
            variants.append(root)
    for suf in _TURKISH_SUFFIXES:
        if token.endswith(suf) and len(token) - len(suf) >= 4:
            stem = token[: -len(suf)]
            if stem not in variants:
                variants.append(stem)
            if stem.endswith("g") and len(stem) >= 4:
                hardened = stem[:-1] + "k"
                if hardened not in variants:
                    variants.append(hardened)
            break
    return variants


def tokenize_query(
    raw: str, max_tokens: int = 24, *, strip_stopwords: bool = True
) -> list[str]:
    norm = normalize_for_search(raw)
    if not norm:
        return []
    all_tokens = [tok for tok in norm.split(" ") if len(tok) >= 2]
    filtered = (
        [tok for tok in all_tokens if tok not in TURKISH_STOPWORDS]
        if strip_stopwords
        else all_tokens
    )
    chosen = filtered if filtered else all_tokens
    seen: dict[str, None] = {}
    for tok in chosen:
        for variant in expand_turkish_stems(tok):
            if len(variant) >= 2 and variant not in seen:
                seen[variant] = None
                if len(seen) >= max_tokens:
                    return list(seen.keys())
    return list(seen.keys())


def matches_normalized_keyword(
    norm_text: str, stemmed_tokens: set[str], norm_kw: str
) -> bool:
    """Word-boundary + Turkish-stem keyword matcher preventing mid-word false hits
    (e.g. 'kin' inside 'sikintisi', 'ecel' inside 'geceleri', 'ene' inside 'seneca',
    or 'birlik' inside stopword 'birlikte')."""
    kw = norm_kw.strip()
    if not kw:
        return False
    if " " in kw:
        return bool(re.search(rf"(?<![a-z0-9]){re.escape(kw)}", norm_text))
    if kw in stemmed_tokens:
        return True
    if len(kw) <= 3:
        return False
    return any(tok.startswith(kw) for tok in stemmed_tokens)


def expand_tokens_with_lexicon(
    conn: sqlite3.Connection, tokens: Sequence[str]
) -> list[str]:
    if not tokens:
        return []
    expanded: dict[str, None] = {t: None for t in tokens}
    placeholders = ",".join("?" for _ in tokens)
    rows = conn.execute(
        f"""
        SELECT DISTINCT l.normalized_headword
        FROM lexicon_synonyms s
        JOIN lexicon_entries l ON l.entry_id = s.entry_id
        WHERE s.synonym_normalized IN ({placeholders})
        """,
        list(tokens),
    ).fetchall()
    for (hw,) in rows:
        if isinstance(hw, str) and len(hw) >= 2:
            expanded.setdefault(hw, None)
    return list(expanded.keys())


def compute_hashed_trigram_int8(normalized_text: str) -> list[int]:
    """256-dim FNV-1a hashed character-trigram INT8 vector matching TS/Dart."""
    accum = [0.0] * 256
    padded = f" {normalized_text} "
    if len(padded) >= 3:
        for i in range(len(padded) - 2):
            h = 0x811C9DC5
            for j in range(3):
                h ^= ord(padded[i + j]) & 0xFFFF
                h = (h * 0x01000193) & 0xFFFFFFFF
            bucket = h & 0xFF
            sign = 1.0 if ((h >> 8) & 1) == 0 else -1.0
            accum[bucket] += sign

    norm = math.sqrt(sum(v * v for v in accum))
    if norm == 0.0:
        return [0] * 256
    return [max(-127, min(127, int(round((v / norm) * 127.0)))) for v in accum]


def int8_cosine_similarity(a: Sequence[int], b: Sequence[int]) -> float:
    if len(a) != len(b) or not a:
        return 0.0
    dot = 0
    norm_a = 0
    norm_b = 0
    for va, vb in zip(a, b):
        dot += va * vb
        norm_a += va * va
        norm_b += vb * vb
    if norm_a == 0 or norm_b == 0:
        return 0.0
    return dot / (math.sqrt(norm_a) * math.sqrt(norm_b))


def decode_int8_blob(blob: bytes) -> list[int]:
    return list(struct.unpack(f"{len(blob)}b", blob))


def search_fts5(
    conn: sqlite3.Connection,
    query: str,
    limit: int = 30,
    lang_code: str | None = None,
) -> list[str]:
    base_tokens = tokenize_query(query)
    expanded = expand_tokens_with_lexicon(conn, base_tokens)
    if not expanded:
        return []
    fts_expr = " OR ".join(f'"{t}"*' for t in expanded)
    sql = """
        SELECT p.passage_id
        FROM passages_fts f
        JOIN passages p ON p.passage_id = f.passage_id
        JOIN editions e ON e.edition_id = p.edition_id
        JOIN rights_matrix r ON r.edition_id = e.edition_id
        WHERE passages_fts MATCH ?
          AND r.allow_display = 1
          AND r.allow_fts_index = 1
    """
    params: list[Any] = [fts_expr]
    if lang_code:
        sql += " AND e.lang_code = ?"
        params.append(lang_code)
    sql += " ORDER BY bm25(passages_fts) ASC LIMIT ?"
    params.append(limit)
    rows = conn.execute(sql, params).fetchall()
    return [str(r[0]) for r in rows]


def search_hybrid_rrf(
    conn: sqlite3.Connection,
    *,
    query: str,
    query_vec: Sequence[int],
    embedding_model_rev: str,
    dimensions: int = 256,
    limit: int = 10,
    lang_code: str | None = None,
) -> tuple[list[str], float]:
    rrf_k = 60.0
    scores: dict[str, float] = {}

    fts_ids = search_fts5(conn, query, limit=30, lang_code=lang_code)
    for rank, pid in enumerate(fts_ids):
        scores[pid] = scores.get(pid, 0.0) + (25.0 / (rrf_k + rank + 1))

    t0 = time.perf_counter()
    vec_sql = """
        SELECT p.passage_id, v.vector_blob
        FROM passage_vectors_meta v
        JOIN passages p ON p.passage_id = v.passage_id
        JOIN editions e ON e.edition_id = p.edition_id
        JOIN rights_matrix r ON r.edition_id = e.edition_id
        WHERE v.embedding_model_rev = ?
          AND v.dimensions = ?
          AND r.allow_display = 1
          AND r.allow_vector_index = 1
    """
    vec_params: list[Any] = [embedding_model_rev, dimensions]
    if lang_code:
        vec_sql += " AND e.lang_code = ?"
        vec_params.append(lang_code)
    vec_rows = conn.execute(vec_sql, vec_params).fetchall()

    vec_scored: list[tuple[str, float]] = []
    for pid, blob in vec_rows:
        int8_vec = decode_int8_blob(bytes(blob))
        sim = int8_cosine_similarity(query_vec, int8_vec)
        if sim > 0.05:
            vec_scored.append((str(pid), sim))
    vec_scored.sort(key=lambda item: item[1], reverse=True)
    scan_ms = (time.perf_counter() - t0) * 1000.0

    for rank, (pid, _) in enumerate(vec_scored[:30]):
        scores[pid] = scores.get(pid, 0.0) + (20.0 / (rrf_k + rank + 1))

    ranked = sorted(scores.items(), key=lambda item: item[1], reverse=True)
    return [pid for pid, _ in ranked[:limit]], scan_ms


def compute_recall_at_k(
    retrieved: Sequence[str], relevant: set[str], k: int = 10
) -> float:
    if not relevant:
        return 1.0
    hits = sum(1 for pid in retrieved[:k] if pid in relevant)
    return hits / len(relevant)


def compute_ndcg_at_k(
    retrieved: Sequence[str], relevant: set[str], k: int = 10
) -> float:
    if not relevant:
        return 1.0
    dcg = 0.0
    for idx, pid in enumerate(retrieved[:k]):
        if pid in relevant:
            dcg += 1.0 / math.log2(idx + 2)
    ideal_hits = min(k, len(relevant))
    idcg = sum(1.0 / math.log2(idx + 2) for idx in range(ideal_hits))
    return 0.0 if idcg == 0.0 else dcg / idcg


def evaluate_embedding_promotion_gate(
    *,
    baseline_fts_ndcg10: float,
    candidate_hybrid_ndcg10: float,
    exact_quote_regression: float,
    min_ndcg_gain: float = 0.05,
) -> dict[str, Any]:
    delta = candidate_hybrid_ndcg10 - baseline_fts_ndcg10
    reasons: list[str] = []
    if delta < min_ndcg_gain:
        reasons.append(f"ndcg_gain_below_threshold:{delta:.4f}<{min_ndcg_gain:.4f}")
    if exact_quote_regression > 0.0:
        reasons.append(f"exact_quote_regression:{exact_quote_regression:.4f}>0")
    promote = len(reasons) == 0
    return {
        "decision": (
            "PROMOTE_NEURAL_EMBEDDINGS" if promote else "KEEP_FTS5_BASELINE"
        ),
        "ndcg_delta": round(delta, 4),
        "exact_quote_regression": round(exact_quote_regression, 4),
        "blocking_reasons": reasons,
    }


def load_queries_from_seed_examples(path: Path) -> list[dict[str, Any]]:
    raw = json.loads(path.read_text(encoding="utf-8"))
    queries: list[dict[str, Any]] = []
    for row in raw:
        passages = row.get("context_passages") or []
        rel_ids = [str(p["passage_id"]) for p in passages if "passage_id" in p]
        if not rel_ids:
            continue
        queries.append(
            {
                "query_id": str(row.get("example_id", f"Q-{len(queries)}")),
                "query": str(row.get("user_text", "")),
                "relevant_passage_ids": rel_ids,
                "is_exact_quote": False,
            }
        )
    return queries


def _percentile(values: list[float], pct: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = min(len(ordered) - 1, max(0, int(math.ceil((pct / 100.0) * len(ordered))) - 1))
    return round(ordered[idx], 3)


def build_query_vectors(
    queries: Sequence[dict[str, Any]],
    *,
    embedder: str,
    dim: int = 256,
    model_name: str = "intfloat/multilingual-e5-small",
    query_prefix: str = "query: ",
    query_embeddings_json: Path | None = None,
) -> dict[str, list[int]]:
    if embedder == "hashed-trigram":
        return {
            str(q["query_id"]): compute_hashed_trigram_int8(
                normalize_for_search(str(q["query"]))
            )
            for q in queries
        }
    if embedder == "mock":
        return {
            str(q["query_id"]): decode_int8_blob(
                quantize_float_vector_int8(
                    _deterministic_mock_vector(f"{query_prefix}{q['query']}", dim),
                    target_dim=dim,
                )
            )
            for q in queries
        }
    if embedder == "precomputed":
        if not query_embeddings_json:
            raise ValueError("--query-embeddings-json is required for --embedder precomputed")
        payload = json.loads(query_embeddings_json.read_text(encoding="utf-8"))
        vectors_map = payload.get("vectors_b64", payload)
        out: dict[str, list[int]] = {}
        for q in queries:
            qid = str(q["query_id"])
            if qid not in vectors_map:
                raise KeyError(f"Missing precomputed vector for query_id={qid}")
            out[qid] = decode_int8_blob(base64.b64decode(vectors_map[qid]))
        return out
    if embedder == "sentence-transformers":
        try:
            from sentence_transformers import SentenceTransformer  # type: ignore
        except ImportError as exc:
            raise SystemExit(
                "sentence-transformers is required for --embedder sentence-transformers."
            ) from exc
        encoder = SentenceTransformer(model_name)
        texts = [f"{query_prefix}{q['query']}".strip() for q in queries]
        encoded = encoder.encode(
            texts,
            batch_size=32,
            normalize_embeddings=False,
            show_progress_bar=False,
        )
        return {
            str(q["query_id"]): decode_int8_blob(
                quantize_float_vector_int8(list(map(float, row)), target_dim=dim)
            )
            for q, row in zip(queries, encoded)
        }
    raise ValueError(f"Unsupported embedder: {embedder}")


def run_retrieval_benchmark(
    *,
    db_path: Path,
    queries: Sequence[dict[str, Any]],
    query_vectors: dict[str, list[int]],
    embedding_model_rev: str,
    dimensions: int = 256,
    k: int = 10,
    min_ndcg_gain: float = 0.05,
    lang_code: str | None = None,
) -> dict[str, Any]:
    if not queries:
        raise ValueError("Benchmark requires at least one query")

    uri = f"{db_path.resolve().as_uri()}?mode=ro"
    conn = sqlite3.connect(uri, uri=True)
    try:
        fts_recalls: list[float] = []
        fts_ndcgs: list[float] = []
        hyb_recalls: list[float] = []
        hyb_ndcgs: list[float] = []
        exact_fts_recalls: list[float] = []
        exact_hyb_recalls: list[float] = []
        scan_latencies_ms: list[float] = []

        for q in queries:
            qid = str(q["query_id"])
            qtext = str(q["query"])
            rel = {str(x) for x in q.get("relevant_passage_ids", [])}
            is_exact = bool(q.get("is_exact_quote", False))

            fts_top = search_fts5(conn, qtext, limit=k, lang_code=lang_code)
            hyb_top, scan_ms = search_hybrid_rrf(
                conn,
                query=qtext,
                query_vec=query_vectors[qid],
                embedding_model_rev=embedding_model_rev,
                dimensions=dimensions,
                limit=k,
                lang_code=lang_code,
            )

            fts_r = compute_recall_at_k(fts_top, rel, k=k)
            fts_n = compute_ndcg_at_k(fts_top, rel, k=k)
            hyb_r = compute_recall_at_k(hyb_top, rel, k=k)
            hyb_n = compute_ndcg_at_k(hyb_top, rel, k=k)

            fts_recalls.append(fts_r)
            fts_ndcgs.append(fts_n)
            hyb_recalls.append(hyb_r)
            hyb_ndcgs.append(hyb_n)
            scan_latencies_ms.append(scan_ms)

            if is_exact:
                exact_fts_recalls.append(fts_r)
                exact_hyb_recalls.append(hyb_r)
    finally:
        conn.close()

    n = len(queries)
    base_recall = sum(fts_recalls) / n
    base_ndcg = sum(fts_ndcgs) / n
    cand_recall = sum(hyb_recalls) / n
    cand_ndcg = sum(hyb_ndcgs) / n

    exact_reg = 0.0
    if exact_fts_recalls:
        exact_base = sum(exact_fts_recalls) / len(exact_fts_recalls)
        exact_cand = sum(exact_hyb_recalls) / len(exact_hyb_recalls)
        exact_reg = max(0.0, exact_base - exact_cand)

    gate = evaluate_embedding_promotion_gate(
        baseline_fts_ndcg10=base_ndcg,
        candidate_hybrid_ndcg10=cand_ndcg,
        exact_quote_regression=exact_reg,
        min_ndcg_gain=min_ndcg_gain,
    )

    return {
        "query_count": n,
        "exact_quote_query_count": len(exact_fts_recalls),
        "lang_code": lang_code,
        "embedding_model_rev": embedding_model_rev,
        "dimensions": dimensions,
        "baseline_fts5": {
            "recall_at_10": round(base_recall, 4),
            "ndcg_at_10": round(base_ndcg, 4),
        },
        "candidate_hybrid": {
            "recall_at_10": round(cand_recall, 4),
            "ndcg_at_10": round(cand_ndcg, 4),
            "vector_scan_p50_ms": _percentile(scan_latencies_ms, 50.0),
            "vector_scan_p95_ms": _percentile(scan_latencies_ms, 95.0),
        },
        "gate": gate,
    }


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Benchmark FTS5 baseline vs. hybrid FTS5 + INT8 vector retrieval."
    )
    parser.add_argument("--db", required=True, type=Path)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--queries-json", type=Path)
    group.add_argument("--from-seed-examples", type=Path)
    parser.add_argument("--embedding-model-rev", default="hashed-trigram-int8-v1")
    parser.add_argument("--dimensions", type=int, default=256)
    parser.add_argument(
        "--embedder",
        choices=["hashed-trigram", "precomputed", "sentence-transformers", "mock"],
        default="hashed-trigram",
    )
    parser.add_argument("--model-name", default="intfloat/multilingual-e5-small")
    parser.add_argument("--query-prefix", default="query: ")
    parser.add_argument("--query-embeddings-json", type=Path, default=None)
    parser.add_argument("--min-ndcg-gain", type=float, default=0.05)
    parser.add_argument("--lang-code", type=str, default=None)
    parser.add_argument("--out-json", type=Path, default=None)
    args = parser.parse_args()

    queries = (
        json.loads(args.queries_json.read_text(encoding="utf-8"))
        if args.queries_json
        else load_queries_from_seed_examples(args.from_seed_examples)
    )

    query_vectors = build_query_vectors(
        queries,
        embedder=args.embedder,
        dim=args.dimensions,
        model_name=args.model_name,
        query_prefix=args.query_prefix,
        query_embeddings_json=args.query_embeddings_json,
    )

    report = run_retrieval_benchmark(
        db_path=args.db,
        queries=queries,
        query_vectors=query_vectors,
        embedding_model_rev=args.embedding_model_rev,
        dimensions=args.dimensions,
        min_ndcg_gain=args.min_ndcg_gain,
        lang_code=args.lang_code,
    )

    rendered = json.dumps(report, indent=2, ensure_ascii=False)
    if args.out_json:
        args.out_json.parent.mkdir(parents=True, exist_ok=True)
        args.out_json.write_text(rendered + "\n", encoding="utf-8")
    print(rendered)


if __name__ == "__main__":
    main()
