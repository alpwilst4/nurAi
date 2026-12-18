import json
import py_compile
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REPO_ROOT = ROOT.parent
sys.path.insert(0, str(ROOT / "scripts"))

from build_closed_world_dataset import build_training_examples  # noqa: E402
from eval_closed_world_arms import (  # noqa: E402
    decide_adapter_promotion,
    score_arm_predictions,
)
from export_mobile_model import chunk_artifact_for_r2, sha256_bytes  # noqa: E402
from teacher_draft_generator import (  # noqa: E402
    TeacherProviderConfig,
    anonymize_for_blind_review,
    assert_teacher_compliance_and_budget,
)


class TrainingPipelineTests(unittest.TestCase):
    def test_all_ml_python_scripts_compile_cleanly(self) -> None:
        scripts = sorted((ROOT / "scripts").glob("*.py"))
        self.assertGreaterEqual(len(scripts), 6)
        for script in scripts:
            py_compile.compile(str(script), doraise=True)

    def test_colab_notebook_is_valid_nbformat_with_valid_python_cells(self) -> None:
        nb_path = ROOT / "notebooks" / "Risale_Nur_Colab_Ultra_QLoRA_RAFT.ipynb"
        nb = json.loads(nb_path.read_text("utf-8"))
        self.assertEqual(nb["nbformat"], 4)
        code_cells = [c for c in nb["cells"] if c["cell_type"] == "code"]
        self.assertGreaterEqual(len(code_cells), 6)
        for idx, cell in enumerate(code_cells):
            source = "".join(cell["source"])
            compile(source, f"colab_cell_{idx}", "exec")

    def test_closed_world_raft_dataset_builder_enforces_gates_and_injects_negatives(self) -> None:
        approved = json.loads(
            (ROOT / "fixtures" / "sample_approved_examples.json").read_text("utf-8")
        )
        corpus_bundle = json.loads(
            (
                REPO_ROOT
                / "services"
                / "corpus-packager"
                / "fixtures"
                / "synthetic_corpus.json"
            ).read_text("utf-8")
        )
        pool = corpus_bundle["passages"]

        # Inject 4 bad rows: unlicensed, fallback, fabricated passage_id, outside therapy leak
        bad_rows = [
            {**approved[0], "example_id": "BAD-UNLIC", "allow_model_training": False},
            {**approved[0], "example_id": "BAD-FB", "is_turkish_fallback": True},
            {
                **approved[0],
                "example_id": "BAD-FAKE-ID",
                "target_json": {
                    "detected_theme_codes": ["umutsuzluk_basarisizlik"],
                    "claims": [
                        {
                            "claim_type": "passage_summary",
                            "text": "Sahte pasaja dayanan uydurma iddia.",
                            "cited_passage_ids": ["NON-EXISTENT-999"],
                            "contains_personal_verdict": False,
                        }
                    ],
                    "abstain": False,
                },
            },
            {
                **approved[0],
                "example_id": "BAD-THERAPY-LEAK",
                "target_json": {
                    "detected_theme_codes": ["umutsuzluk_basarisizlik"],
                    "claims": [
                        {
                            "claim_type": "situation_bridge",
                            "text": "Her sabah nefes egzersizi ve meditasyon yapmalisin.",
                            "cited_passage_ids": ["SYN-TR-YEIS-001"],
                            "contains_personal_verdict": False,
                        }
                    ],
                    "abstain": False,
                },
            },
        ]

        rows, stats = build_training_examples(
            approved + bad_rows,
            corpus_pool=pool,
            arm="E_raft_hard_negatives_and_abstention",
            seed=42,
            abstention_ratio=1.0,
        )
        self.assertEqual(stats.dropped_unlicensed, 1)
        self.assertEqual(stats.dropped_fallback, 1)
        self.assertEqual(stats.dropped_citation_violation, 1)
        self.assertEqual(stats.dropped_outside_idea_leak, 1)
        self.assertEqual(stats.raft_distractor_augmented, 2)
        self.assertEqual(stats.raft_abstention_augmented, 2)
        self.assertEqual(stats.accepted, 4)
        self.assertTrue(any(r["example_id"].endswith("_raft_abstain") for r in rows))

    def test_teacher_compliance_budget_cap_and_blind_anonymization(self) -> None:
        flash_ok = TeacherProviderConfig(
            provider_name="DeepSeek V4.1 Flash",
            model_id="deepseek-flash",
            base_url="https://api.deepseek.com/v1",
            api_key="test",
            usd_per_1m_input=0.30,
            usd_per_1m_output=1.20,
            distillation_permitted=True,
        )
        cost = assert_teacher_compliance_and_budget(
            config=flash_ok, num_passages=5000, max_budget_usd=10.0
        )
        self.assertAlmostEqual(cost, 4.80, places=2)

        with self.assertRaises(ValueError):
            assert_teacher_compliance_and_budget(
                config=flash_ok, num_passages=5000, max_budget_usd=2.0
            )

        non_distillable = TeacherProviderConfig(
            provider_name="Restricted API",
            model_id="restricted-1",
            base_url="https://example.invalid/v1",
            api_key="test",
            usd_per_1m_input=0.25,
            usd_per_1m_output=1.50,
            distillation_permitted=False,
        )
        with self.assertRaises(PermissionError):
            assert_teacher_compliance_and_budget(
                config=non_distillable, num_passages=100, max_budget_usd=50.0
            )

        blind_rows, key_map = anonymize_for_blind_review(
            {
                "gemma-4-31b": [{"passage_id": "P1", "model_id": "gemma-4-31b"}],
                "qwen4-35b-a3b": [{"passage_id": "P1", "model_id": "qwen4-35b-a3b"}],
            }
        )
        self.assertEqual(len(blind_rows), 2)
        self.assertEqual(len(key_map), 2)
        for row in blind_rows:
            self.assertNotIn("model_id", row)
            self.assertTrue(row["blind_candidate_slot"].startswith("CANDIDATE_"))

    def test_arm_a_vs_candidate_promotion_gate_and_dry_run_trainer(self) -> None:
        good_json = json.dumps(
            {
                "detected_theme_codes": ["umutsuzluk_basarisizlik"],
                "claims": [
                    {
                        "claim_type": "passage_summary",
                        "text": "Pasaj yeis yerine umit nazarini vurgular.",
                        "cited_passage_ids": ["P1"],
                        "contains_personal_verdict": False,
                    }
                ],
                "abstain": False,
            }
        )
        bad_json_leak = json.dumps(
            {
                "detected_theme_codes": ["umutsuzluk_basarisizlik"],
                "claims": [
                    {
                        "claim_type": "situation_bridge",
                        "text": "Her gun nefes egzersizi ve terapi uygulayin.",
                        "cited_passage_ids": ["P1"],
                        "contains_personal_verdict": False,
                    }
                ],
                "abstain": False,
            }
        )

        # Base gets 1/2 (50%), Clean FT gets 2/2 (100% -> +50pp >= +3pp -> PROMOTE)
        base_rep = score_arm_predictions(
            "A_base",
            [
                {"allowed_passage_ids": ["P1"], "expected_abstain": False, "raw_model_output": good_json},
                {"allowed_passage_ids": ["P1"], "expected_abstain": False, "raw_model_output": "not-json"},
            ],
        )
        cand_clean = score_arm_predictions(
            "E_raft",
            [
                {"allowed_passage_ids": ["P1"], "expected_abstain": False, "raw_model_output": good_json},
                {"allowed_passage_ids": ["P1"], "expected_abstain": False, "raw_model_output": good_json},
            ],
        )
        self.assertEqual(
            decide_adapter_promotion(base_arm=base_rep, candidate_arm=cand_clean)["decision"],
            "PROMOTE_ADAPTER",
        )

        # Candidate with single outside-idea leak -> REJECT
        cand_leaked = score_arm_predictions(
            "E_leaked",
            [
                {"allowed_passage_ids": ["P1"], "expected_abstain": False, "raw_model_output": good_json},
                {"allowed_passage_ids": ["P1"], "expected_abstain": False, "raw_model_output": bad_json_leak},
            ],
        )
        self.assertEqual(
            decide_adapter_promotion(base_arm=base_rep, candidate_arm=cand_leaked)["decision"],
            "REJECT_ADAPTER_KEEP_BASE_MODEL",
        )

        # Verify train_qlora_raft.py --dry-run CLI works cleanly without CUDA
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            train_file = tmp_path / "train.jsonl"
            val_file = tmp_path / "val.jsonl"
            train_file.write_text('{"messages":[]}\n{"messages":[]}\n', encoding="utf-8")
            val_file.write_text('{"messages":[]}\n', encoding="utf-8")
            out_dir = tmp_path / "run_out"

            out = subprocess.check_output(
                [
                    sys.executable,
                    str(ROOT / "scripts" / "train_qlora_raft.py"),
                    "--config",
                    str(ROOT / "configs" / "qlora_raft_2b.json"),
                    "--train-jsonl",
                    str(train_file),
                    "--val-jsonl",
                    str(val_file),
                    "--output-dir",
                    str(out_dir),
                    "--dry-run",
                ],
                text=True,
            )
            parsed = json.loads(out)
            self.assertEqual(parsed["mode"], "dry_run")
            self.assertEqual(parsed["lora_r"], 16)
            self.assertTrue((out_dir / "run_manifest.json").exists())

    def test_r2_mobile_model_chunker_produces_reassemblable_sha256_manifest(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            fake_gguf = tmp_path / "qwen3.5-2b-risale-q4_k_m.gguf"
            raw_bytes = bytes(range(256)) * 100  # 25,600 bytes
            fake_gguf.write_bytes(raw_bytes)

            chunks_dir = tmp_path / "r2_chunks"
            manifest = chunk_artifact_for_r2(
                artifact_path=fake_gguf,
                out_dir=chunks_dir,
                pack_id="qwen35-2b-risale-v1",
                manifest_version=2026122001,
                chunk_size_bytes=10000,
            )
            self.assertEqual(len(manifest["chunks"]), 3)
            self.assertEqual(manifest["full_artifact_sha256"], sha256_bytes(raw_bytes))

            reassembled = b"".join(
                (chunks_dir / f"chunk-{c['index']:03d}.bin").read_bytes()
                for c in manifest["chunks"]
            )
            self.assertEqual(reassembled, raw_bytes)

    def test_compute_corpus_embeddings_quantizes_and_enforces_vector_rights(self) -> None:
        from compute_corpus_embeddings import (  # type: ignore
            compute_embeddings_for_bundle,
            quantize_float_vector_int8,
        )

        # Must match Dart NativeSemanticQueryEmbedder.quantizeFloat32ToInt8 ([3, 4] -> [76, 102])
        q = quantize_float_vector_int8([3.0, 4.0], target_dim=256)
        self.assertEqual(len(q), 256)
        self.assertEqual(int.from_bytes(q[0:1], "little", signed=True), 76)
        self.assertEqual(int.from_bytes(q[1:2], "little", signed=True), 102)

        bundle = {
            "rights": [
                {"edition_id": "ED-OK", "allow_vector_index": True},
                {"edition_id": "ED-DENY", "allow_vector_index": False},
            ],
            "passages": [
                {
                    "passage_id": "P-1",
                    "edition_id": "ED-OK",
                    "chapter_path": "Sözler",
                    "original_text": "Tevekkül ve sabır pasajı.",
                },
                {
                    "passage_id": "P-2",
                    "edition_id": "ED-DENY",
                    "chapter_path": "İzinsiz",
                    "original_text": "Vektör izni olmayan metin.",
                },
            ],
        }
        res = compute_embeddings_for_bundle(bundle, mock=True)
        self.assertEqual(res["passage_count"], 1)
        self.assertEqual(res["skipped_unlicensed"], 1)
        self.assertIn("P-1", res["vectors_b64"])
        self.assertNotIn("P-2", res["vectors_b64"])

    def test_zero_api_colab_teacher_cli_generates_blind_drafts_at_zero_cost(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            corpus_json = tmp_path / "corpus.json"
            corpus_json.write_text(
                json.dumps(
                    {
                        "rights": [
                            {"edition_id": "ED-1", "allow_model_training": True},
                            {"edition_id": "ED-NO", "allow_model_training": False},
                        ],
                        "passages": [
                            {
                                "passage_id": "P-TRAIN-1",
                                "edition_id": "ED-1",
                                "work_id": "W-1",
                                "chapter_path": "Yirmi Üçüncü Söz",
                                "page_ref": "s. 10",
                                "original_text": "İman ve tevekkül pasajı.",
                            },
                            {
                                "passage_id": "P-BLOCKED-2",
                                "edition_id": "ED-NO",
                                "work_id": "W-1",
                                "chapter_path": "İzinsiz",
                                "page_ref": "s. 11",
                                "original_text": "Eğitim izni yok.",
                            },
                        ],
                    }
                ),
                encoding="utf-8",
            )
            out_blind = tmp_path / "blind.json"
            stdout = subprocess.check_output(
                [
                    sys.executable,
                    str(ROOT / "scripts" / "teacher_draft_generator.py"),
                    "--corpus-json",
                    str(corpus_json),
                    "--out-blind-json",
                    str(out_blind),
                    "--mock",
                ],
                text=True,
            )
            report = json.loads(stdout)
            self.assertEqual(report["api_cost_usd"], 0.0)
            self.assertEqual(report["draft_count"], 1)
            rows = json.loads(out_blind.read_text(encoding="utf-8"))
            self.assertEqual(len(rows), 1)
            self.assertFalse(rows[0]["expert_approved"])
            self.assertNotIn("model_id", rows[0])
            self.assertTrue(rows[0]["blind_candidate_slot"].startswith("CANDIDATE_"))


if __name__ == "__main__":
    unittest.main()
