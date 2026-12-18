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


if __name__ == "__main__":
    unittest.main()
