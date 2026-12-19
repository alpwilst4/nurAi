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
            # Verify generated draft aligns with build_closed_world_dataset contract
            self.assertIn("user_text", rows[0])
            self.assertIn("context_passages", rows[0])
            self.assertIn("detected_theme_codes", rows[0]["target_json"])
            self.assertIn("abstain", rows[0]["target_json"])

    def test_teacher_draft_generator_validates_stratifies_and_resumes_from_gz(self) -> None:
        import gzip
        from teacher_draft_generator import (  # type: ignore
            normalize_and_validate_teacher_draft,
            select_stratified_passages,
        )

        # Stratified selection balances across works
        pool = [
            {
                "passage_id": f"TR-W{w}-{i:03d}",
                "work_id": f"WORK-{w}",
                "work_title": f"Work {w}",
                "chapter_path": f"Ch {i}",
                "page_ref": f"s. {i}",
                "original_text": "İman ve tevekkül hakikati üzerine yeterince uzun örnek pasaj metni " * 2,
                "allow_model_training": True,
            }
            for w in range(3)
            for i in range(5)
        ]
        selected = select_stratified_passages(pool, limit=6, seed=42)
        self.assertEqual(len(selected), 6)
        works_picked = {p["work_id"] for p in selected}
        self.assertEqual(works_picked, {"WORK-0", "WORK-1", "WORK-2"})

        # Validation rejects outside-idea leaks and fabricated IDs
        bad_leak, reason_leak = normalize_and_validate_teacher_draft(
            {
                "user_text": "Stresli bir gün geçirdim, ne yapmalıyım?",
                "detected_theme_codes": ["hakiki_huzur_marifet"],
                "claims": [
                    {
                        "claim_type": "situation_bridge",
                        "text": "Her akşam nefes egzersizi ve meditasyon yapmalısın.",
                        "cited_passage_ids": [pool[0]["passage_id"]],
                        "contains_personal_verdict": False,
                    }
                ],
                "abstain": False,
            },
            passage=pool[0],
            model_id="Qwen/Qwen2.5-14B-Instruct",
        )
        self.assertIsNone(bad_leak)
        self.assertEqual(reason_leak, "outside_idea_leak")

        # Resumable JSONL CLI on .json.gz does not duplicate rows across runs
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            gz_path = tmp_path / "pool.json.gz"
            with gzip.open(gz_path, "wt", encoding="utf-8") as fh:
                json.dump(pool[:4], fh, ensure_ascii=False)
            out_jsonl = tmp_path / "drafts.jsonl"
            for _ in range(2):
                subprocess.check_output(
                    [
                        sys.executable,
                        str(ROOT / "scripts" / "teacher_draft_generator.py"),
                        "--corpus-json",
                        str(gz_path),
                        "--out-jsonl",
                        str(out_jsonl),
                        "--limit",
                        "4",
                        "--resume",
                        "--mock",
                    ],
                    text=True,
                )
            lines = [ln for ln in out_jsonl.read_text("utf-8").splitlines() if ln.strip()]
            self.assertEqual(len(lines), 4)

    def test_compute_corpus_embeddings_reads_gz_bundle_and_notebook_is_valid_python(self) -> None:
        import ast
        import gzip

        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            gz_bundle = tmp_path / "bundle.json.gz"
            with gzip.open(gz_bundle, "wt", encoding="utf-8") as fh:
                json.dump(
                    {
                        "rights": [{"edition_id": "ED-1", "allow_vector_index": True}],
                        "passages": [
                            {
                                "passage_id": "P-GZ-1",
                                "edition_id": "ED-1",
                                "chapter_path": "Sözler",
                                "original_text": "Sıkıştırılmış korpus vektör testi.",
                            }
                        ],
                    },
                    fh,
                    ensure_ascii=False,
                )
            out_emb = tmp_path / "emb.json"
            stdout = subprocess.check_output(
                [
                    sys.executable,
                    str(ROOT / "scripts" / "compute_corpus_embeddings.py"),
                    "--corpus-json",
                    str(gz_bundle),
                    "--out-json",
                    str(out_emb),
                    "--mock",
                ],
                text=True,
            )
            rep = json.loads(stdout)
            self.assertEqual(rep["passage_count"], 1)

        nb_path = ROOT / "notebooks" / "Risale_Nur_Colab_Ultra_QLoRA_RAFT.ipynb"
        nb = json.loads(nb_path.read_text("utf-8"))
        code_cells = [c for c in nb["cells"] if c.get("cell_type") == "code"]
        self.assertGreaterEqual(len(code_cells), 8)
        for cell in code_cells:
            ast.parse("".join(cell["source"]))

    def test_compute_corpus_embeddings_reuses_unchanged_vectors(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            v1_bundle = {
                "rights": [{"edition_id": "ED-1", "allow_vector_index": True}],
                "passages": [
                    {
                        "passage_id": "P-1",
                        "edition_id": "ED-1",
                        "chapter_path": "Sözler",
                        "original_text": "Değişmeyen pasaj metni.",
                    },
                    {
                        "passage_id": "P-2",
                        "edition_id": "ED-1",
                        "chapter_path": "Mektubat",
                        "original_text": "Eski kısa metin.",
                    },
                ],
            }
            v1_bundle_path = tmp_path / "v1_bundle.json"
            v1_emb_path = tmp_path / "v1_emb.json"
            v1_bundle_path.write_text(json.dumps(v1_bundle, ensure_ascii=False), "utf-8")

            subprocess.check_call(
                [
                    sys.executable,
                    str(ROOT / "scripts" / "compute_corpus_embeddings.py"),
                    "--corpus-json",
                    str(v1_bundle_path),
                    "--out-json",
                    str(v1_emb_path),
                    "--model-rev",
                    "test-rev-v1",
                    "--dim",
                    "32",
                    "--mock",
                ]
            )
            v1_emb = json.loads(v1_emb_path.read_text("utf-8"))
            # Put a sentinel vector on P-1 and P-2 so we can prove reuse vs re-encode.
            sentinel_p1 = "AQID" * 11
            sentinel_p2 = "BAUG" * 11
            v1_emb["vectors_b64"]["P-1"] = sentinel_p1
            v1_emb["vectors_b64"]["P-2"] = sentinel_p2
            v1_emb_path.write_text(json.dumps(v1_emb, ensure_ascii=False), "utf-8")

            v2_bundle = {
                "rights": [{"edition_id": "ED-1", "allow_vector_index": True}],
                "passages": [
                    {
                        "passage_id": "P-1",
                        "edition_id": "ED-1",
                        "chapter_path": "Sözler",
                        "original_text": "Değişmeyen pasaj metni.",
                    },
                    {
                        "passage_id": "P-2",
                        "edition_id": "ED-1",
                        "chapter_path": "Mektubat",
                        "original_text": "Güncellenmiş daha uzun metin.",
                    },
                    {
                        "passage_id": "P-3",
                        "edition_id": "ED-1",
                        "chapter_path": "Cevşen",
                        "original_text": "Yeni eklenen bâb.",
                    },
                ],
            }
            v2_bundle_path = tmp_path / "v2_bundle.json"
            v2_emb_path = tmp_path / "v2_emb.json"
            v2_bundle_path.write_text(json.dumps(v2_bundle, ensure_ascii=False), "utf-8")

            stdout = subprocess.check_output(
                [
                    sys.executable,
                    str(ROOT / "scripts" / "compute_corpus_embeddings.py"),
                    "--corpus-json",
                    str(v2_bundle_path),
                    "--out-json",
                    str(v2_emb_path),
                    "--reuse-bundle-json",
                    str(v1_bundle_path),
                    "--reuse-embeddings-json",
                    str(v1_emb_path),
                    "--model-rev",
                    "test-rev-v1",
                    "--dim",
                    "32",
                    "--mock",
                ],
                text=True,
            )
            rep = json.loads(stdout)
            self.assertEqual(rep["passage_count"], 3)
            self.assertEqual(rep["reused_count"], 1)
            self.assertEqual(rep["encoded_count"], 2)

            v2_emb = json.loads(v2_emb_path.read_text("utf-8"))
            self.assertEqual(v2_emb["vectors_b64"]["P-1"], sentinel_p1)
            self.assertNotEqual(v2_emb["vectors_b64"]["P-2"], sentinel_p2)
            self.assertIn("P-3", v2_emb["vectors_b64"])

    def test_teacher_v2b_prompt_parity_think_strip_and_chat_template_fallback(self) -> None:
        from build_closed_world_dataset import MAX_PASSAGE_CONTEXT_CHARS
        from teacher_draft_generator import (  # type: ignore
            _apply_chat_template_no_think,
            _build_teacher_user_prompt,
            _extract_json_block,
        )

        # 1. Teacher user prompt strictly respects MAX_PASSAGE_CONTEXT_CHARS (1100)
        long_p = {
            "passage_id": "TR-SOZLER-00010",
            "work_title": "Sözler",
            "chapter_path": "Onuncu Söz",
            "original_text": " ".join(["hakikat"] * 400),
        }
        prompt = _build_teacher_user_prompt(long_p)
        self.assertIn("HEDEF_TUR:", prompt)
        metin_body = prompt.split("METIN:\n", 1)[1]
        self.assertLessEqual(len(metin_body), MAX_PASSAGE_CONTEXT_CHARS)

        # 2. <think>...</think> blocks are stripped before JSON extraction
        with_think = '<think>reasoning...</think>\n```json\n{"abstain": false}\n```'
        self.assertEqual(_extract_json_block(with_think), '{"abstain": false}')

        # 3. _apply_chat_template_no_think passes enable_thinking=False when supported and falls back cleanly
        class _Qwen3Tok:
            def apply_chat_template(self, msgs, tokenize=False, add_generation_prompt=True, enable_thinking=True):
                return f"qwen3:thinking={enable_thinking}"

        class _LegacyTok:
            def apply_chat_template(self, msgs, tokenize=False, add_generation_prompt=True):
                return "legacy:ok"

        self.assertEqual(_apply_chat_template_no_think(_Qwen3Tok(), []), "qwen3:thinking=False")
        self.assertEqual(_apply_chat_template_no_think(_LegacyTok(), []), "legacy:ok")

    def test_export_mobile_model_convert_gguf_dry_run_plan(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            out = subprocess.check_output(
                [
                    sys.executable,
                    str(ROOT / "scripts" / "export_mobile_model.py"),
                    "convert-gguf",
                    "--merged-dir",
                    str(tmp_path / "merged_bf16"),
                    "--llama-cpp-dir",
                    str(tmp_path / "llama.cpp"),
                    "--out-gguf",
                    str(tmp_path / "qwen25-3b-risale-v2b-q4km.gguf"),
                    "--quant",
                    "Q4_K_M",
                    "--dry-run",
                ],
                text=True,
            )
            plan = json.loads(out)
            self.assertEqual(plan["mode"], "dry_run")
            self.assertEqual(plan["quant"], "Q4_K_M")
            self.assertIn("convert_hf_to_gguf.py", plan["convert_cmd"][1])
            self.assertIn("Q4_K_M", plan["quantize_cmd"])

    def test_build_cpt_corpus_dedups_chunks_excludes_holdout_and_includes_lexicon(self) -> None:
        from build_cpt_corpus import build_cpt_corpus  # type: ignore

        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            long_text = "\n\n".join(
                f"Paragraf {i}: Iman ve tevekkul hakikati her kalbe ferahlik ve sekinet verir."
                for i in range(40)
            )
            bundle = {
                "works": [
                    {
                        "work_id": "WORK-SOZLER",
                        "canonical_title": "Sözler",
                        "original_lang": "tr",
                    },
                    {
                        "work_id": "WORK-I-SARAT",
                        "canonical_title": "İşârâtü'l-İ'câz",
                        "original_lang": "ar",
                    },
                    {
                        "work_id": "WORK-MUHAKEMAT",
                        "canonical_title": "Muhakemat",
                        "original_lang": "tr",
                    },
                ],
                "editions": [
                    {"edition_id": "ED-TR-SOZLER", "lang_code": "tr"},
                    {"edition_id": "ED-AR-ISARAT", "lang_code": "ar"},
                    {"edition_id": "ED-TR-MUHAKEMAT", "lang_code": "tr"},
                ],
                "rights": [
                    {"edition_id": "ED-TR-SOZLER", "allow_model_training": False},
                    {"edition_id": "ED-AR-ISARAT", "allow_model_training": False},
                    {"edition_id": "ED-TR-MUHAKEMAT", "allow_model_training": False},
                ],
                "passages": [
                    {
                        "passage_id": "TR-SOZLER-00001",
                        "edition_id": "ED-TR-SOZLER",
                        "work_id": "WORK-SOZLER",
                        "chapter_path": "Birinci Söz",
                        "original_text": long_text,
                        "duplicate_cluster_id": "c1",
                    },
                    {
                        "passage_id": "TR-SOZLER-00002",
                        "edition_id": "ED-TR-SOZLER",
                        "work_id": "WORK-SOZLER",
                        "chapter_path": "Tekrar",
                        "original_text": long_text,
                        "duplicate_cluster_id": "c2",
                    },
                    {
                        "passage_id": "AR-ISARAT-00001",
                        "edition_id": "ED-AR-ISARAT",
                        "work_id": "WORK-I-SARAT",
                        "chapter_path": "الفاتحة",
                        "original_text": "الحمد لله رب العالمين الرحمن الرحيم بيان لإحاطة الرحمة الإلهية.",
                        "duplicate_cluster_id": "c3",
                    },
                    {
                        "passage_id": "TR-MUHAKEMAT-00001",
                        "edition_id": "ED-TR-MUHAKEMAT",
                        "work_id": "WORK-MUHAKEMAT",
                        "chapter_path": "Holdout",
                        "original_text": "Bu pasaj tamamen test holdout icindedir ve CPTye girmemelidir.",
                        "duplicate_cluster_id": "c4",
                    },
                ],
                "lexicon": [
                    {
                        "headword": "Tevekkül",
                        "ottoman_script": "توكل",
                        "short_gloss": "Sebeplere riayet edip neticeyi Allah'a bırakmak.",
                        "synonyms": ["Tevekkül", "Reliance on God", "توكل"],
                    }
                ],
            }
            rep = build_cpt_corpus(
                bundle,
                out_dir=tmp_path,
                holdout_work_id="WORK-MUHAKEMAT",
                max_chars=900,
                overlap_chars=80,
                val_ratio=0.25,
                allow_dev_training=True,
                write_gz=True,
            )
            self.assertEqual(rep["dropped_holdout"], 1)
            self.assertEqual(rep["deduped_passages"], 1)
            self.assertEqual(rep["lexicon_blocks"], 1)
            self.assertGreater(rep["rows_by_lang"]["tr"], 1)
            self.assertEqual(rep["rows_by_lang"]["ar"], 1)
            self.assertEqual(rep["rows_by_lang"]["multi"], 1)
            self.assertTrue((tmp_path / "train_cpt.jsonl.gz").is_file())
            self.assertTrue((tmp_path / "val_cpt.jsonl.gz").is_file())

    def test_train_cpt_qlora_dry_run_and_budget_forecast(self) -> None:
        import gzip

        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            train_gz = tmp_path / "train_cpt.jsonl.gz"
            val_gz = tmp_path / "val_cpt.jsonl.gz"
            with gzip.open(train_gz, "wt", encoding="utf-8") as fh:
                fh.write(json.dumps({"id": "1", "text": "Bismillah her hayrin basidir. " * 20}) + "\n")
            with gzip.open(val_gz, "wt", encoding="utf-8") as fh:
                fh.write(json.dumps({"id": "2", "text": "Iman hem nurdur hem kuvvettir. " * 10}) + "\n")

            out = subprocess.check_output(
                [
                    sys.executable,
                    str(ROOT / "scripts" / "train_cpt_qlora.py"),
                    "--train-jsonl",
                    str(train_gz),
                    "--val-jsonl",
                    str(val_gz),
                    "--output-dir",
                    str(tmp_path / "cpt_out"),
                    "--dry-run",
                ],
                text=True,
            )
            rep = json.loads(out)
            self.assertEqual(rep["mode"], "dry_run")
            self.assertEqual(rep["train_examples"], 1)
            self.assertEqual(rep["val_examples"], 1)
            self.assertTrue((tmp_path / "cpt_out" / "cpt_run_manifest.json").is_file())
            self.assertIn("estimated_colab_cu", rep["colab_budget_forecast"])

    def test_multilingual_raft_pipeline_supports_tr_ar_en_and_multiple_teacher_drafts(self) -> None:
        from build_closed_world_dataset import (  # type: ignore
            CLOSED_WORLD_SYSTEM_PROMPT,
            CLOSED_WORLD_SYSTEM_PROMPT_AR,
            CLOSED_WORLD_SYSTEM_PROMPT_EN,
            has_outside_idea_leak,
        )
        from prepare_corpus_training_inputs import prepare_corpus_training_inputs  # type: ignore

        self.assertTrue(has_outside_idea_leak("You should try mindfulness meditation daily."))
        self.assertTrue(has_outside_idea_leak("أنصحك بالعلاج النفسي اليومي."))

        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            bundle = {
                "works": [
                    {"work_id": "WORK-SOZLER", "canonical_title": "Sözler", "original_lang": "tr"},
                    {"work_id": "WORK-I-SARAT", "canonical_title": "İşârâtü'l-İ'câz", "original_lang": "ar"},
                ],
                "editions": [
                    {"edition_id": "ED-TR-SOZLER", "lang_code": "tr"},
                    {"edition_id": "ED-AR-ISARAT", "lang_code": "ar"},
                    {"edition_id": "ED-EN-SOZLER", "lang_code": "en"},
                ],
                "rights": [
                    {"edition_id": "ED-TR-SOZLER", "allow_model_training": True},
                    {"edition_id": "ED-AR-ISARAT", "allow_model_training": True},
                    {"edition_id": "ED-EN-SOZLER", "allow_model_training": True},
                ],
                "passages": [
                    {
                        "passage_id": "TR-SOZLER-00001",
                        "edition_id": "ED-TR-SOZLER",
                        "work_id": "WORK-SOZLER",
                        "chapter_path": "Birinci Söz",
                        "page_ref": "s.1",
                        "duplicate_cluster_id": "sozler::1",
                        "original_text": "Bismillah her hayrın başıdır ve tükenmez bir kuvvettir.",
                    },
                    {
                        "passage_id": "AR-ISARAT-00001",
                        "edition_id": "ED-AR-ISARAT",
                        "work_id": "WORK-I-SARAT",
                        "chapter_path": "الفاتحة",
                        "page_ref": "p.1",
                        "duplicate_cluster_id": "isarat::1",
                        "original_text": "الحمد لله رب العالمين الرحمن الرحيم بيان للرحمة.",
                    },
                    {
                        "passage_id": "EN-SOZLER-00001",
                        "edition_id": "ED-EN-SOZLER",
                        "work_id": "WORK-SOZLER",
                        "chapter_path": "First Word",
                        "page_ref": "p.1",
                        "duplicate_cluster_id": "sozler::1",
                        "original_text": "In the Name of God is the start of all good.",
                    },
                ],
            }
            bundle_path = tmp_path / "bundle.json"
            bundle_path.write_text(json.dumps(bundle, ensure_ascii=False), "utf-8")

            corpus_dir = tmp_path / "corpus"
            (corpus_dir / "ai_training").mkdir(parents=True)
            sft_rows = [
                {
                    "meta": {"align_key": "isarat::1", "answer_lang": "ar", "is_fallback": False},
                    "messages": [
                        {"role": "user", "content": "ماذا تعني الرحمة هنا؟"},
                        {"role": "assistant", "content": "تدل الفقرة على إحاطة الرحمة الإلهية بالموجودات."},
                    ],
                },
                {
                    "meta": {"align_key": "sozler::1", "answer_lang": "en", "is_fallback": False},
                    "messages": [
                        {"role": "user", "content": "What is the start of all good?"},
                        {"role": "assistant", "content": "The passage explains that beginning in the Name of God starts all good."},
                    ],
                },
            ]
            (corpus_dir / "ai_training" / "crosslingual_answer_sft_tr_ar_en.jsonl").write_text(
                "\n".join(json.dumps(r, ensure_ascii=False) for r in sft_rows) + "\n", "utf-8"
            )

            d1 = tmp_path / "drafts_tr.jsonl"
            d1.write_text(
                json.dumps(
                    {
                        "example_id": "DRAFT-TR-SOZLER-00001",
                        "passage_id": "TR-SOZLER-00001",
                        "lang_code": "tr",
                        "user_text": "Bismillah ile başlamak ne ifade ediyor?",
                        "target_json": {
                            "detected_theme_codes": ["tevekkul_teslimiyet"],
                            "claims": [
                                {
                                    "claim_type": "passage_summary",
                                    "text": "Pasaj, her hayrın başının Bismillah olduğunu ve tükenmez kuvvet verdiğini bildirir.",
                                    "cited_passage_ids": ["TR-SOZLER-00001"],
                                    "contains_personal_verdict": False,
                                }
                            ],
                            "abstain": False,
                        },
                    },
                    ensure_ascii=False,
                )
                + "\n",
                "utf-8",
            )

            out_dir = tmp_path / "out_v3"
            rep = prepare_corpus_training_inputs(
                corpus_dir=corpus_dir,
                from_bundle_json=bundle_path,
                out_dir=out_dir,
                teacher_drafts_jsonl=[d1],
                allow_dev_training=True,
                abstention_ratio=0.0,
                write_gz_pool=True,
            )
            self.assertEqual(rep["source_counts"]["crosslingual_sft"], 2)
            self.assertEqual(rep["source_counts"]["teacher_drafts"], 1)
            self.assertTrue((out_dir / "corpus_pool.json.gz").is_file())
            self.assertTrue((out_dir / "seed_examples.json.gz").is_file())

            all_raft = []
            for name in ("train_raft.jsonl", "val_raft.jsonl", "test_raft.jsonl"):
                raw = (out_dir / name).read_text("utf-8")
                all_raft.extend(json.loads(ln) for ln in raw.split("\n") if ln.strip())
            sys_prompts = {r["lang_code"]: r["messages"][0]["content"] for r in all_raft}
            self.assertEqual(sys_prompts.get("tr"), CLOSED_WORLD_SYSTEM_PROMPT)
            self.assertEqual(sys_prompts.get("ar"), CLOSED_WORLD_SYSTEM_PROMPT_AR)
            self.assertEqual(sys_prompts.get("en"), CLOSED_WORLD_SYSTEM_PROMPT_EN)

    def test_v3_colab_notebook_is_valid_python(self) -> None:
        import ast

        nb_path = ROOT / "notebooks" / "Risale_Nur_Colab_Ultra_CPT_RAFT_v3.ipynb"
        nb = json.loads(nb_path.read_text("utf-8"))
        code_cells = [c for c in nb["cells"] if c.get("cell_type") == "code"]
        self.assertGreaterEqual(len(code_cells), 11)
        for cell in code_cells:
            ast.parse("".join(cell["source"]))


if __name__ == "__main__":
    unittest.main()
