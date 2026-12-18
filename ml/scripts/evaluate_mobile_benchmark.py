"""Mobile on-device LLM acceptance gate evaluator (PDF Section 09.1).

Recommended pass thresholds:
- Warm P95 first visible text <= 4.0 seconds
- Median decode throughput >= 6.0 tokens/sec
- 20-minute thermal speed drop <= 30%
- Zero OOM crashes across >= 100 app/background transitions
Failing devices automatically stay in `tier3GbLibraryOnly` (Verified Source + Card Mode).
"""

from __future__ import annotations

from dataclasses import dataclass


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
