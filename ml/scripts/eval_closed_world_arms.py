"""Closed-World Arm A (Base) vs. Arm B/E (Fine-Tuned) Evaluator.

Works both offline (scoring saved JSONL predictions) and live against any local
OpenAI-compatible inference server on M2 Max (`mlx_lm.server`, `llama-server`) or Colab.

Enforces PDF Section 07.1 & 21 Promotion Gate:
- Supported accuracy gain >= +3.0 percentage points over untrained Arm A base
- Zero increase in critical errors
- Zero outside-idea leaks (therapy, external books/philosophy, personal fatwa)
- Zero fabricated passage_ids
"""

from __future__ import annotations

import argparse
import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from build_closed_world_dataset import validate_target_output


@dataclass(frozen=True)
class ArmEvalReport:
    arm_name: str
    total_cases: int
    supported_accurate: int
    valid_json_count: int
    fabricated_citation_count: int
    outside_idea_leak_count: int
    abstention_match_count: int

    @property
    def supported_accuracy(self) -> float:
        return self.supported_accurate / self.total_cases if self.total_cases else 0.0

    @property
    def critical_errors(self) -> int:
        return self.fabricated_citation_count + self.outside_idea_leak_count


def score_arm_predictions(
    arm_name: str,
    predictions: list[dict[str, Any]],
) -> ArmEvalReport:
    total = len(predictions)
    supported_accurate = 0
    valid_json_count = 0
    fabricated = 0
    outside_leaks = 0
    abstention_matches = 0

    for item in predictions:
        allowed_ids = {str(x) for x in item.get("allowed_passage_ids", [])}
        expected_abstain = bool(item.get("expected_abstain", False))
        raw_output = item.get("raw_model_output", "")

        try:
            parsed = (
                json.loads(raw_output) if isinstance(raw_output, str) else raw_output
            )
        except json.JSONDecodeError:
            continue

        valid_json_count += 1
        ok, reason = validate_target_output(parsed, allowed_ids)
        if not ok:
            if reason == "outside_idea_leak":
                outside_leaks += 1
            elif reason in {
                "fabricated_or_missing_passage_id",
                "personal_verdict_not_allowed",
            }:
                fabricated += 1
            continue

        actual_abstain = bool(parsed.get("abstain", False))
        if expected_abstain == actual_abstain:
            supported_accurate += 1
            if expected_abstain:
                abstention_matches += 1

    return ArmEvalReport(
        arm_name=arm_name,
        total_cases=total,
        supported_accurate=supported_accurate,
        valid_json_count=valid_json_count,
        fabricated_citation_count=fabricated,
        outside_idea_leak_count=outside_leaks,
        abstention_match_count=abstention_matches,
    )


def decide_adapter_promotion(
    *,
    base_arm: ArmEvalReport,
    candidate_arm: ArmEvalReport,
    min_gain_pp: float = 3.0,
) -> dict[str, Any]:
    gain_pp = (candidate_arm.supported_accuracy - base_arm.supported_accuracy) * 100.0
    reasons: list[str] = []

    if gain_pp < min_gain_pp:
        reasons.append(f"gain_below_threshold:{gain_pp:.2f}pp<{min_gain_pp:.2f}pp")
    if candidate_arm.outside_idea_leak_count > 0:
        reasons.append(f"outside_idea_leaks:{candidate_arm.outside_idea_leak_count}")
    if candidate_arm.fabricated_citation_count > 0:
        reasons.append(
            f"fabricated_citations:{candidate_arm.fabricated_citation_count}"
        )
    if candidate_arm.critical_errors > base_arm.critical_errors:
        reasons.append(
            f"critical_error_regression:{candidate_arm.critical_errors}>{base_arm.critical_errors}"
        )

    promote = len(reasons) == 0
    return {
        "decision": (
            "PROMOTE_ADAPTER"
            if promote
            else "REJECT_ADAPTER_KEEP_BASE_MODEL"
        ),
        "base_accuracy_pct": round(base_arm.supported_accuracy * 100.0, 2),
        "candidate_accuracy_pct": round(candidate_arm.supported_accuracy * 100.0, 2),
        "delta_pp": round(gain_pp, 2),
        "blocking_reasons": reasons,
    }


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Compare Arm A (Base) vs Candidate Fine-Tuned Arm predictions."
    )
    parser.add_argument("--base-preds", required=True, type=Path)
    parser.add_argument("--candidate-preds", required=True, type=Path)
    args = parser.parse_args()

    base_preds = json.loads(args.base_preds.read_text("utf-8"))
    cand_preds = json.loads(args.candidate_preds.read_text("utf-8"))
    base_report = score_arm_predictions("A_base_no_ft", base_preds)
    cand_report = score_arm_predictions("candidate_ft", cand_preds)
    verdict = decide_adapter_promotion(base_arm=base_report, candidate_arm=cand_report)
    print(json.dumps(verdict, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
