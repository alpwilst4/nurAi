import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))

from evaluate_mobile_benchmark import (  # noqa: E402
    DeviceBenchmarkMetrics,
    evaluate_device_benchmark,
)
from prepare_leak_free_splits import prepare_leak_free_splits  # noqa: E402


class MlPipelineTests(unittest.TestCase):
    def test_qlora_config_is_valid_json_with_zero_outside_idea_gate(self) -> None:
        cfg = json.loads((ROOT / "configs" / "qlora_raft_2b.json").read_text("utf-8"))
        self.assertEqual(cfg["training_recipe"]["lora_r"], 16)
        self.assertEqual(cfg["promotion_gate"]["max_outside_idea_leaks"], 0)
        self.assertEqual(cfg["promotion_gate"]["max_fabricated_citations"], 0)

    def test_leak_free_splitter_filters_fallbacks_and_keeps_clusters_isolated(self) -> None:
        rows = [
            # Holdout book passage + duplicate in another work -> BOTH must land in test
            {
                "passage_id": "P-HOLD-1",
                "work_id": "WORK-HOLDOUT",
                "duplicate_cluster_id": "CL-SHARED",
                "allow_model_training": True,
                "is_turkish_fallback": False,
            },
            {
                "passage_id": "P-OTHER-DUP",
                "work_id": "WORK-SOZLER",
                "duplicate_cluster_id": "CL-SHARED",
                "allow_model_training": True,
                "is_turkish_fallback": False,
            },
            # Unlicensed row -> dropped
            {
                "passage_id": "P-UNLIC",
                "work_id": "WORK-SOZLER",
                "allow_model_training": False,
                "is_turkish_fallback": False,
            },
            # Turkish fallback row in translation set -> dropped
            {
                "passage_id": "P-FALLBACK",
                "work_id": "WORK-SOZLER",
                "allow_model_training": True,
                "is_turkish_fallback": True,
            },
        ]
        for idx in range(20):
            rows.append(
                {
                    "passage_id": f"P-REG-{idx}",
                    "work_id": "WORK-SOZLER",
                    "duplicate_cluster_id": f"CL-{idx}",
                    "allow_model_training": True,
                    "is_turkish_fallback": False,
                }
            )

        report = prepare_leak_free_splits(rows, holdout_work_id="WORK-HOLDOUT", seed=42)
        self.assertEqual(report.dropped_unlicensed, 1)
        self.assertEqual(report.dropped_fallback, 1)

        test_ids = {r["passage_id"] for r in report.test}
        self.assertIn("P-HOLD-1", test_ids)
        self.assertIn("P-OTHER-DUP", test_ids)

        # Ensure zero cluster overlap across train/val/test
        train_cl = {r["duplicate_cluster_id"] for r in report.train}
        val_cl = {r["duplicate_cluster_id"] for r in report.val}
        test_cl = {r["duplicate_cluster_id"] for r in report.test}
        self.assertFalse(train_cl & val_cl)
        self.assertFalse(train_cl & test_cl)
        self.assertFalse(val_cl & test_cl)

    def test_mobile_benchmark_gate_assigns_tier_or_falls_back_on_oom(self) -> None:
        passing = evaluate_device_benchmark(
            DeviceBenchmarkMetrics(
                device_name="Pixel 10 Pro XL",
                ram_gb=12,
                model_name="Gemma 4 E2B-it",
                warm_p95_ttft_sec=1.07,
                median_decode_tok_per_sec=19.78,
                thermal_drop_20min_pct=14.0,
                transitions_tested=120,
                oom_crash_count=0,
            )
        )
        self.assertTrue(passing.passed)
        self.assertEqual(passing.assigned_tier, "tier12GbExtendedLlm")

        failing = evaluate_device_benchmark(
            DeviceBenchmarkMetrics(
                device_name="Budget 6GB Phone",
                ram_gb=6,
                model_name="Qwen3.5-2B",
                warm_p95_ttft_sec=5.4,
                median_decode_tok_per_sec=4.2,
                thermal_drop_20min_pct=38.0,
                transitions_tested=100,
                oom_crash_count=1,
            )
        )
        self.assertFalse(failing.passed)
        self.assertEqual(failing.assigned_tier, "tier4GbSemanticOptional")
        self.assertGreaterEqual(len(failing.failed_checks), 3)

    def test_mobile_benchmark_cli_evaluates_json_and_respects_fail_on_reject(self) -> None:
        script = str(ROOT / "scripts" / "evaluate_mobile_benchmark.py")
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            pass_json = tmp / "pass.json"
            pass_json.write_text(
                json.dumps(
                    {
                        "device_name": "iPhone 16 Pro",
                        "ram_gb": 8,
                        "model_name": "qwen3.5-2b-q4_k_m",
                        "warm_p95_ttft_sec": 1.4,
                        "median_decode_tok_per_sec": 18.2,
                        "thermal_drop_20min_pct": 12.0,
                        "transitions_tested": 100,
                        "oom_crash_count": 0,
                    }
                ),
                encoding="utf-8",
            )
            out = subprocess.check_output(
                [sys.executable, script, "--input-json", str(pass_json), "--fail-on-reject"],
                text=True,
            )
            parsed = json.loads(out)
            self.assertTrue(parsed["all_passed"])
            self.assertEqual(parsed["results"][0]["assigned_tier"], "tier8GbStandardLlm")

            fail_json = tmp / "fail.json"
            fail_json.write_text(
                json.dumps(
                    {
                        "device_name": "LowRAM",
                        "ram_gb": 4,
                        "model_name": "qwen3.5-2b-q4_k_m",
                        "warm_p95_ttft_sec": 6.2,
                        "median_decode_tok_per_sec": 3.5,
                        "thermal_drop_20min_pct": 40.0,
                        "transitions_tested": 100,
                        "oom_crash_count": 1,
                    }
                ),
                encoding="utf-8",
            )
            proc = subprocess.run(
                [sys.executable, script, "--input-json", str(fail_json), "--fail-on-reject"],
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc.returncode, 1)
            fail_parsed = json.loads(proc.stdout)
            self.assertFalse(fail_parsed["all_passed"])
            self.assertEqual(fail_parsed["results"][0]["assigned_tier"], "tier4GbSemanticOptional")


if __name__ == "__main__":
    unittest.main()
