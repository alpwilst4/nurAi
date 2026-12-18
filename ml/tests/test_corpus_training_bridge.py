import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parents[2]
SCRIPTS_DIR = ROOT_DIR / "ml" / "scripts"
ONTOLOGY_PATH = ROOT_DIR / "services" / "corpus-packager" / "ontology" / "situation_themes_tr.json"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

from prepare_corpus_training_inputs import prepare_corpus_training_inputs  # noqa: E402


def _write_jsonl(path: Path, rows: list[dict]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8") as fh:
        for r in rows:
            fh.write(json.dumps(r, ensure_ascii=False) + "\n")


class CorpusTrainingBridgeTests(unittest.TestCase):
    def test_ontology_has_60_unique_themes_across_12_categories(self) -> None:
        themes = json.loads(ONTOLOGY_PATH.read_text("utf-8"))
        self.assertEqual(len(themes), 60)

        categories = {t["parent_category"] for t in themes}
        self.assertEqual(len(categories), 12)

        codes = [t["theme_code"] for t in themes]
        self.assertEqual(len(set(codes)), 60)

        valid_levels = {"standard", "sensitive_pastoral", "requires_medical_disclaimer"}
        for t in themes:
            self.assertIn(t["sensitivity_level"], valid_levels)
            self.assertGreaterEqual(len(t["trigger_keywords"]), 4)
            self.assertTrue(t["display_title_tr"].strip())
            self.assertTrue(t["risale_concepts_csv"].strip())

    def test_bridge_enforces_strict_licensing_by_default_and_builds_leak_free_raft_in_dev_mode(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            corpus_dir = tmp_path / "corpus"

            tr_rows = []
            glossary_rows = []
            for i in range(1, 13):
                slug = "holdout_kitap" if i > 10 else f"kitap_{(i % 3) + 1}"
                sec_id = f"{slug}/d{i:03d}"
                ak = f"{slug}::k{i:03d}"
                tr_rows.append(
                    {
                        "id": f"{ak}::tr",
                        "book_slug": slug,
                        "book_title": f"Test {slug}",
                        "unit": f"Bölüm {i}",
                        "section_index": i,
                        "section_title": "Tevekkül ve Sabır",
                        "align_key": ak,
                        "section_id": sec_id,
                        "lang": "tr",
                        "is_fallback": False,
                        "text": f"İman ve tevekkül ile sabır ve şükür hakikati açıklanır ({i}).",
                    }
                )
                glossary_rows.append(
                    {
                        "id": f"gloss::{i}",
                        "term": f"Tevekkül {i}",
                        "definition_tr": f"Sebeplere riayet edip neticeyi Rahmete bırakmaktır ({i}).",
                        "section_id": sec_id,
                    }
                )

            _write_jsonl(corpus_dir / "tr" / "sections.jsonl", tr_rows)
            _write_jsonl(corpus_dir / "ai_training" / "glossary.jsonl", glossary_rows)

            # 1. Default strict mode MUST drop unlicensed rows
            strict_out = tmp_path / "strict_out"
            strict_report = prepare_corpus_training_inputs(
                corpus_dir=corpus_dir,
                ontology_json=ONTOLOGY_PATH,
                out_dir=strict_out,
                holdout_work_id="WORK-HOLDOUT-KITAP",
                allow_dev_training=False,
            )
            self.assertEqual(strict_report["splits"]["dropped_unlicensed"], 12)
            self.assertEqual(strict_report["splits"]["train"]["raft_rows"], 0)

            # 2. Local dev mode builds leak-free splits with holdout isolated to test
            dev_out = tmp_path / "dev_out"
            dev_report = prepare_corpus_training_inputs(
                corpus_dir=corpus_dir,
                ontology_json=ONTOLOGY_PATH,
                out_dir=dev_out,
                holdout_work_id="WORK-HOLDOUT-KITAP",
                allow_dev_training=True,
                seed=42,
            )
            self.assertGreater(dev_report["splits"]["train"]["raft_rows"], 0)
            self.assertGreater(dev_report["splits"]["test"]["raft_rows"], 0)

            train_lines = [
                json.loads(line)
                for line in (dev_out / "train_raft.jsonl").read_text("utf-8").splitlines()
                if line.strip()
            ]
            val_lines = [
                json.loads(line)
                for line in (dev_out / "val_raft.jsonl").read_text("utf-8").splitlines()
                if line.strip()
            ]
            test_lines = [
                json.loads(line)
                for line in (dev_out / "test_raft.jsonl").read_text("utf-8").splitlines()
                if line.strip()
            ]
            self.assertTrue(all(r["work_id"] != "WORK-HOLDOUT-KITAP" for r in train_lines))
            self.assertTrue(all(r["work_id"] != "WORK-HOLDOUT-KITAP" for r in val_lines))
            self.assertTrue(any(r["work_id"] == "WORK-HOLDOUT-KITAP" for r in test_lines))

            # 3. Verify compatibility with train_qlora_raft.py --dry-run
            cmd = [
                sys.executable,
                str(SCRIPTS_DIR / "train_qlora_raft.py"),
                "--config",
                str(ROOT_DIR / "ml" / "configs" / "qlora_raft_2b.json"),
                "--train-jsonl",
                str(dev_out / "train_raft.jsonl"),
                "--val-jsonl",
                str(dev_out / "val_raft.jsonl"),
                "--output-dir",
                str(tmp_path / "trainer_out"),
                "--base-model",
                "google/gemma-4-e2b-it",
                "--dry-run",
            ]
            res = subprocess.run(cmd, capture_output=True, text=True, check=True)
            self.assertIn('"mode": "dry_run"', res.stdout)
            manifest = json.loads(res.stdout)
            self.assertIn("eval_steps", manifest)
            self.assertIn("estimated_total_steps", manifest)

    def test_python_and_dart_closed_world_system_prompts_match_exact_schema_contract(
        self,
    ) -> None:
        import re
        from build_closed_world_dataset import CLOSED_WORLD_SYSTEM_PROMPT

        dart_path = (
            ROOT_DIR
            / "packages"
            / "guidance_data"
            / "lib"
            / "src"
            / "local_llm_grounded_responder.dart"
        )
        dart_src = dart_path.read_text("utf-8")
        m = re.search(
            r"static const String closedWorldSystemPrompt\s*=\s*(.*?);\s*$",
            dart_src,
            re.DOTALL | re.MULTILINE,
        )
        self.assertIsNotNone(m, "closedWorldSystemPrompt not found in Dart responder")
        assert m is not None
        dart_prompt = "".join(re.findall(r"'([^']*)'", m.group(1)))
        self.assertEqual(dart_prompt, CLOSED_WORLD_SYSTEM_PROMPT)

        for required_key in (
            "detected_theme_codes",
            "claims",
            "claim_type",
            "cited_passage_ids",
            "contains_personal_verdict",
            "abstain",
        ):
            self.assertIn(required_key, CLOSED_WORLD_SYSTEM_PROMPT)

        from build_closed_world_dataset import (
            MAX_PASSAGE_CONTEXT_CHARS,
            format_user_prompt,
            truncate_passage_excerpt,
        )

        self.assertIn(
            f"static const int maxPassageContextChars = {MAX_PASSAGE_CONTEXT_CHARS};",
            dart_src,
        )
        long_text = " ".join(["tevekkul"] * 300)
        excerpt = truncate_passage_excerpt(long_text)
        self.assertLessEqual(len(excerpt), MAX_PASSAGE_CONTEXT_CHARS)
        self.assertTrue(excerpt.endswith("..."))
        prompt = format_user_prompt(
            "Zorluk yasiyorum",
            [
                {
                    "passage_id": "TR-SOZLER-00001",
                    "work_title": "Sozler",
                    "chapter_path": "Birinci Soz",
                    "page_ref": "s. 1",
                    "original_text": long_text,
                }
            ],
        )
        self.assertLess(len(prompt), MAX_PASSAGE_CONTEXT_CHARS + 200)

    def test_bridge_ingests_terminology_and_merges_teacher_drafts_from_gz_pool(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            corpus_dir = tmp_path / "corpus"

            tr_rows = []
            term_rows = []
            for i in range(1, 9):
                slug = "muhakemat" if i > 6 else f"sozler_{i % 2}"
                ak = f"{slug}::a{i:03d}"
                tr_rows.append(
                    {
                        "id": f"{ak}::tr",
                        "book_slug": slug,
                        "book_title": f"Kitap {slug}",
                        "unit": f"Makam {i}",
                        "section_index": i,
                        "section_title": "İttihad ve Tevekkül",
                        "align_key": ak,
                        "section_id": f"{slug}/s{i:03d}",
                        "lang": "tr",
                        "is_fallback": False,
                        "text": f"İttihad ve sabır ile iman hakikatine dair izah pasajı ({i}).",
                    }
                )
                term_rows.append(
                    {
                        "term_tr": f"ittihad-{i}",
                        "term_ar": "اتحاد",
                        "term_en": "unity",
                        "source_align_keys": [ak],
                    }
                )

            _write_jsonl(corpus_dir / "tr" / "sections.jsonl", tr_rows)
            _write_jsonl(
                corpus_dir / "ai_training" / "terminology_alignment_tr_ar_en.jsonl",
                term_rows,
            )

            base_out = tmp_path / "base_out"
            base_report = prepare_corpus_training_inputs(
                corpus_dir=corpus_dir,
                ontology_json=ONTOLOGY_PATH,
                out_dir=base_out,
                holdout_work_id="WORK-MUHAKEMAT",
                allow_dev_training=True,
                write_gz_pool=True,
            )
            self.assertEqual(base_report["source_counts"]["terminology_alignment"], 8)
            self.assertTrue((base_out / "corpus_pool.json.gz").is_file())
            self.assertTrue((base_out / "seed_examples.json.gz").is_file())

            # Create 1 valid unapproved teacher draft + 1 invalid (hallucinated ID) draft
            pool = json.loads((base_out / "corpus_pool.json").read_text("utf-8"))
            target_p = next(p for p in pool if p["work_id"] != "WORK-MUHAKEMAT")
            drafts_path = tmp_path / "teacher_drafts.jsonl"
            _write_jsonl(
                drafts_path,
                [
                    {
                        "example_id": f"DRAFT-{target_p['passage_id']}",
                        "passage_id": target_p["passage_id"],
                        "category": "single_passage_explanation",
                        "user_text": "Zor bir dönemden geçerken bu pasaj hangi hakikati vurgular?",
                        "context_passages": [target_p],
                        "target_json": {
                            "detected_theme_codes": ["hakiki_huzur_marifet"],
                            "claims": [
                                {
                                    "claim_type": "situation_bridge",
                                    "text": "Verilen pasaj iman ve sabır perspektifini merkeze alır.",
                                    "cited_passage_ids": [target_p["passage_id"]],
                                    "contains_personal_verdict": False,
                                }
                            ],
                            "abstain": False,
                        },
                        "allow_model_training": True,
                        "is_turkish_fallback": False,
                        "expert_approved": False,
                    },
                    {
                        "example_id": "DRAFT-BAD",
                        "passage_id": target_p["passage_id"],
                        "user_text": "Bu pasajda ne anlatılıyor?",
                        "context_passages": [target_p],
                        "target_json": {
                            "detected_theme_codes": ["hakiki_huzur_marifet"],
                            "claims": [
                                {
                                    "claim_type": "passage_summary",
                                    "text": "Uydurma pasaj atfı içeren geçersiz kayıt.",
                                    "cited_passage_ids": ["TR-FAKE-99999"],
                                    "contains_personal_verdict": False,
                                }
                            ],
                            "abstain": False,
                        },
                        "allow_model_training": True,
                        "is_turkish_fallback": False,
                        "expert_approved": False,
                    },
                ],
            )

            # Strict mode from gz pool keeps unapproved teacher draft blocked
            strict_merge_out = tmp_path / "strict_merge"
            strict_merge = prepare_corpus_training_inputs(
                from_pool_json=base_out / "corpus_pool.json.gz",
                seed_examples_json=base_out / "seed_examples.json.gz",
                teacher_drafts_jsonl=drafts_path,
                ontology_json=ONTOLOGY_PATH,
                out_dir=strict_merge_out,
                holdout_work_id="WORK-MUHAKEMAT",
                allow_dev_training=False,
            )
            self.assertEqual(strict_merge["source_counts"]["teacher_drafts"], 1)
            self.assertEqual(strict_merge["source_counts"]["teacher_drafts_dropped"], 1)
            self.assertEqual(strict_merge["source_counts"]["dev_unreviewed_teacher_drafts"], 0)
            self.assertGreaterEqual(
                strict_merge["splits"]["train"]["stats"]["dropped_unapproved"]
                + strict_merge["splits"]["val"]["stats"]["dropped_unapproved"]
                + strict_merge["splits"]["test"]["stats"]["dropped_unapproved"],
                1,
            )

            # Dev mode accepts valid draft and tracks dev_unreviewed_teacher_drafts
            dev_merge_out = tmp_path / "dev_merge"
            dev_merge = prepare_corpus_training_inputs(
                from_pool_json=base_out / "corpus_pool.json.gz",
                seed_examples_json=base_out / "seed_examples.json.gz",
                teacher_drafts_jsonl=drafts_path,
                ontology_json=ONTOLOGY_PATH,
                out_dir=dev_merge_out,
                holdout_work_id="WORK-MUHAKEMAT",
                allow_dev_training=True,
            )
            self.assertEqual(dev_merge["source_counts"]["teacher_drafts"], 1)
            self.assertEqual(dev_merge["source_counts"]["dev_unreviewed_teacher_drafts"], 1)
            self.assertGreater(dev_merge["splits"]["train"]["raft_rows"], 0)


if __name__ == "__main__":
    unittest.main()
