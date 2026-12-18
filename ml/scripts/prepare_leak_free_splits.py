"""Leak-free group dataset splitter for Risale-i Nur AI QLoRA/RAFT experiments.

Enforces three strict rules from the technical feasibility study:
1. Drops any record lacking explicit `allow_model_training == True` or flagged as
   a Turkish fallback row (`is_turkish_fallback == True`, preventing the 28.25% leak).
2. Holds out one entire canonical work (`holdout_work_id`) exclusively for test.
3. Keeps all passages sharing a `duplicate_cluster_id` (e.g., Asa-yi Musa & Sualar
   duplicates or parallel translations) inside the SAME split so zero leakage occurs.
"""

from __future__ import annotations

import hashlib
from dataclasses import dataclass
from typing import Any


@dataclass(frozen=True)
class SplitReport:
    train: list[dict[str, Any]]
    val: list[dict[str, Any]]
    test: list[dict[str, Any]]
    dropped_unlicensed: int
    dropped_fallback: int


def _deterministic_bucket(group_key: str, seed: int) -> float:
    digest = hashlib.sha256(f"{seed}:{group_key}".encode("utf-8")).digest()
    val = int.from_bytes(digest[:8], "big")
    return val / float(1 << 64)


def prepare_leak_free_splits(
    records: list[dict[str, Any]],
    *,
    holdout_work_id: str,
    seed: int = 42,
) -> SplitReport:
    train: list[dict[str, Any]] = []
    val: list[dict[str, Any]] = []
    test: list[dict[str, Any]] = []
    dropped_unlicensed = 0
    dropped_fallback = 0

    # First identify every cluster touched by the holdout book so duplicates also go to test.
    holdout_clusters: set[str] = set()
    for row in records:
        if row.get("work_id") == holdout_work_id:
            cluster = str(row.get("duplicate_cluster_id") or row.get("passage_id"))
            holdout_clusters.add(cluster)

    for row in records:
        if not row.get("allow_model_training", False):
            dropped_unlicensed += 1
            continue
        if row.get("is_turkish_fallback", False):
            dropped_fallback += 1
            continue

        cluster = str(row.get("duplicate_cluster_id") or row.get("passage_id"))
        if row.get("work_id") == holdout_work_id or cluster in holdout_clusters:
            test.append(row)
            continue

        bucket = _deterministic_bucket(cluster, seed)
        if bucket < 0.80:
            train.append(row)
        elif bucket < 0.90:
            val.append(row)
        else:
            test.append(row)

    return SplitReport(
        train=train,
        val=val,
        test=test,
        dropped_unlicensed=dropped_unlicensed,
        dropped_fallback=dropped_fallback,
    )
