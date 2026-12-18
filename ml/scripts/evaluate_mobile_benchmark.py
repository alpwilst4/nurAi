"""Mobile on-device LLM acceptance gate evaluator (PDF Section 09.1).

Recommended pass thresholds:
- Warm P95 first visible text <= 4.0 seconds
- Median decode throughput >= 6.0 tokens/sec
- 20-minute thermal speed drop <= 30%
- Zero OOM crashes across >= 100 app/background transitions
Failing devices automatically stay in `tier3GbLibraryOnly` (Verified Source + Card Mode).
"""

from __future__ import annotations

import argparse
import json
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any


@dataclass(frozen=True)
class DeviceBenchmarkMetrics:
    device_name: str
    ram_gb: int
    model_name: str
    warm_p95_ttft_sec: float
    median_decode_tok_per_sec: float
    thermal_drop_20min_pct: float
    transitions_tested: int
    oom_crash_count: int


@dataclass(frozen=True)
class DeviceTierDecision:
    passed: bool
    assigned_tier: str
    failed_checks: list[str]


def evaluate_device_benchmark(m: DeviceBenchmarkMetrics) -> DeviceTierDecision:
    failed: list[str] = []

    if m.warm_p95_ttft_sec > 4.0:
        failed.append(f"warm_p95_ttft_sec={m.warm_p95_ttft_sec:.2f}>4.0")
    if m.median_decode_tok_per_sec < 6.0:
        failed.append(
            f"median_decode_tok_per_sec={m.median_decode_tok_per_sec:.2f}<6.0"
        )
    if m.thermal_drop_20min_pct > 30.0:
        failed.append(f"thermal_drop_20min_pct={m.thermal_drop_20min_pct:.1f}>30.0")
    if m.transitions_tested < 100:
        failed.append(f"insufficient_transitions={m.transitions_tested}<100")
    if m.oom_crash_count > 0:
        failed.append(f"oom_crash_count={m.oom_crash_count}>0")

    if failed:
        fallback = (
            "tier4GbSemanticOptional" if m.ram_gb >= 4 else "tier3GbLibraryOnly"
        )
        return DeviceTierDecision(
            passed=False,
            assigned_tier=fallback,
            failed_checks=failed,
        )

    if m.ram_gb >= 12:
        tier = "tier12GbExtendedLlm"
    elif m.ram_gb >= 8:
        tier = "tier8GbStandardLlm"
    else:
        tier = "tier6GbCompactLlm"

    return DeviceTierDecision(passed=True, assigned_tier=tier, failed_checks=[])


def _metrics_from_dict(item: dict[str, Any]) -> DeviceBenchmarkMetrics:
    return DeviceBenchmarkMetrics(
        device_name=str(item["device_name"]),
        ram_gb=int(item["ram_gb"]),
        model_name=str(item["model_name"]),
        warm_p95_ttft_sec=float(item["warm_p95_ttft_sec"]),
        median_decode_tok_per_sec=float(item["median_decode_tok_per_sec"]),
        thermal_drop_20min_pct=float(item["thermal_drop_20min_pct"]),
        transitions_tested=int(item["transitions_tested"]),
        oom_crash_count=int(item["oom_crash_count"]),
    )


def evaluate_benchmark_payload(raw: dict[str, Any] | list[dict[str, Any]]) -> dict[str, Any]:
    entries = raw if isinstance(raw, list) else [raw]
    if not entries:
        raise ValueError("Benchmark payload must contain at least one device record")

    results: list[dict[str, Any]] = []
    all_passed = True
    for item in entries:
        metrics = _metrics_from_dict(item)
        decision = evaluate_device_benchmark(metrics)
        if not decision.passed:
            all_passed = False
        results.append(
            {
                "device_name": metrics.device_name,
                "ram_gb": metrics.ram_gb,
                "model_name": metrics.model_name,
                "passed": decision.passed,
                "assigned_tier": decision.assigned_tier,
                "failed_checks": decision.failed_checks,
            }
        )

    return {
        "all_passed": all_passed,
        "device_count": len(results),
        "results": results,
    }


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Evaluate on-device LLM benchmark JSON against mobile acceptance gates."
    )
    parser.add_argument("--input-json", required=True, type=Path)
    parser.add_argument("--out-json", type=Path, default=None)
    parser.add_argument("--fail-on-reject", action="store_true")
    args = parser.parse_args()

    raw = json.loads(args.input_json.read_text(encoding="utf-8"))
    report = evaluate_benchmark_payload(raw)
    rendered = json.dumps(report, indent=2, ensure_ascii=False)
    if args.out_json:
        args.out_json.parent.mkdir(parents=True, exist_ok=True)
        args.out_json.write_text(rendered + "\n", encoding="utf-8")
    print(rendered)
    if args.fail_on_reject and not report["all_passed"]:
        sys.exit(1)


if __name__ == "__main__":
    main()
