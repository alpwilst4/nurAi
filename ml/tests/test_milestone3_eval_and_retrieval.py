import base64
import json
import sqlite3
import struct
import subprocess
import sys
import tempfile
import unittest
import urllib.error
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REPO_ROOT = ROOT.parent
sys.path.insert(0, str(ROOT / "scripts"))

from benchmark_retrieval_embeddings import (  # noqa: E402
    build_query_vectors,
    compute_hashed_trigram_int8,
    evaluate_embedding_promotion_gate,
    load_queries_from_seed_examples,
    normalize_for_search,
    run_retrieval_benchmark,
)
from eval_closed_world_arms import (  # noqa: E402
    _extract_json_block,
    extract_allowed_passage_ids,
    load_eval_cases_from_raft_jsonl,
    run_arm_inference,
)
from train_qlora_raft import (  # noqa: E402
    CHATML_GENERATION_TEMPLATE,
    ensure_assistant_generation_chat_template,
)


def _pack_int8_vec(values: list[int]) -> bytes:
    return struct.pack(f"{len(values)}b", *values)


def _create_synthetic_retrieval_db(db_path: Path) -> None:
    schema_sql = (REPO_ROOT / "docs" / "database" / "corpus_pack.sql").read_text("utf-8")
    conn = sqlite3.connect(db_path)
    try:
        conn.executescript(schema_sql)
        conn.execute(
            "INSERT INTO works(work_id, canonical_title, original_lang, original_script, author_name, sort_order) "
            "VALUES ('W1', 'Sözler', 'tr', 'Latn', 'Said Nursi', 1)"
        )
        conn.execute(
            "INSERT INTO editions(edition_id, work_id, lang_code, script_code, publisher_name, publication_year, source_file_sha256, is_canonical) "
            "VALUES ('E1', 'W1', 'tr', 'Latn', 'Test', 2026, 'abc', 1)"
        )
        conn.execute(
            "INSERT INTO rights_matrix(rights_id, edition_id, license_doc_ref, jurisdiction_scope, valid_until_utc, "
            "allow_display, allow_offline_copy, allow_share_excerpt, allow_fts_index, allow_vector_index, allow_model_training, allow_audio_synthesis, max_share_chars) "
            "VALUES ('R1', 'E1', 'LIC-1', 'GLOBAL', NULL, 1, 1, 1, 1, 1, 1, 0, 500)"
        )

        # P1: exact quote passage, P2: semantic target (no exact keyword overlap with Q2)
        passages = [
            ("P1", 1, "Birinci Söz", "Bismillah her hayrin basidir biz dahi basta ona baslariz."),
            ("P2", 2, "İkinci Söz", "Iman hem nurdur hem kuvvettir hakiki imani elde eden kainata meydan okuyabilir."),
            ("P3", 3, "Üçüncü Söz", "Ibadet kulun Allah'a karsi kulluk vazifesini yerine getirmesidir."),
        ]
        # Orthogonal unit-like INT8 vectors for engineered semantic rescue
        vec_p1 = [120] + [0] * 255
        vec_p2 = [0, 120] + [0] * 254
        vec_p3 = [0, 0, 120] + [0] * 253
        vecs = {"P1": vec_p1, "P2": vec_p2, "P3": vec_p3}

        for pid, seq, chap, text in passages:
            norm = normalize_for_search(text)
            conn.execute(
                "INSERT INTO passages(passage_id, edition_id, work_id, chapter_path, seq_no, page_ref, original_text, normalized_search_text, sha256_utf8, speaker_role, speaker_name) "
                "VALUES (?, 'E1', 'W1', ?, ?, 's.1', ?, ?, ?, 'author', 'Said Nursi')",
                (pid, chap, seq, text, norm, f"sha-{pid}"),
            )
            conn.execute(
                "INSERT INTO passages_fts(passage_id, chapter_path, normalized_search_text) VALUES (?, ?, ?)",
                (pid, normalize_for_search(chap), norm),
            )
            conn.execute(
                "INSERT INTO passage_vectors_meta(passage_id, embedding_model_rev, dimensions, quantization, vector_blob) "
                "VALUES (?, 'neural-test-int8-256', 256, 'int8', ?)",
                (pid, _pack_int8_vec(vecs[pid])),
            )
        conn.commit()
    finally:
        conn.close()


class Milestone3RetrievalAndEvalTests(unittest.TestCase):
    def test_retrieval_benchmark_promotes_when_neural_rescues_semantic_query(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            db_path = tmp / "corpus.db"
            _create_synthetic_retrieval_db(db_path)

            # Q1 matches P1 via exact FTS5; Q2 has zero lexical overlap with P2 ("kaygi karamsarlik")
            # so FTS5 returns [] while neural query_vec=[0, 120, 0...] retrieves P2 at rank 1.
            queries = [
                {
                    "query_id": "Q1",
                    "query": "Bismillah her hayrın başıdır",
                    "relevant_passage_ids": ["P1"],
                    "is_exact_quote": True,
                },
                {
                    "query_id": "Q2",
                    "query": "kaygı ve karamsarlık içindeyim",
                    "relevant_passage_ids": ["P2"],
                    "is_exact_quote": False,
                },
            ]
            q_vecs = {
                "Q1": [120] + [0] * 255,
                "Q2": [0, 120] + [0] * 254,
            }
            report = run_retrieval_benchmark(
                db_path=db_path,
                queries=queries,
                query_vectors=q_vecs,
                embedding_model_rev="neural-test-int8-256",
            )
            self.assertEqual(report["gate"]["decision"], "PROMOTE_NEURAL_EMBEDDINGS")
            self.assertGreaterEqual(report["gate"]["ndcg_delta"], 0.05)
            self.assertEqual(report["gate"]["exact_quote_regression"], 0.0)
            self.assertEqual(report["candidate_hybrid"]["recall_at_10"], 1.0)

    def test_retrieval_promotion_gate_blocks_on_regression_or_small_gain(self) -> None:
        small_gain = evaluate_embedding_promotion_gate(
            baseline_fts_ndcg10=0.80,
            candidate_hybrid_ndcg10=0.82,
            exact_quote_regression=0.0,
        )
        self.assertEqual(small_gain["decision"], "KEEP_FTS5_BASELINE")
        self.assertTrue(
            any("ndcg_gain_below_threshold" in r for r in small_gain["blocking_reasons"])
        )

        exact_reg = evaluate_embedding_promotion_gate(
            baseline_fts_ndcg10=0.70,
            candidate_hybrid_ndcg10=0.90,
            exact_quote_regression=0.10,
        )
        self.assertEqual(exact_reg["decision"], "KEEP_FTS5_BASELINE")
        self.assertTrue(
            any("exact_quote_regression" in r for r in exact_reg["blocking_reasons"])
        )

    def test_hashed_trigram_parity_and_seed_examples_loader(self) -> None:
        vec = compute_hashed_trigram_int8(normalize_for_search("Bismillah her hayrın başıdır"))
        self.assertEqual(len(vec), 256)
        self.assertTrue(all(-127 <= v <= 127 for v in vec))
        self.assertTrue(any(v != 0 for v in vec))

        with tempfile.TemporaryDirectory() as td:
            seed_path = Path(td) / "seed.json"
            seed_path.write_text(
                json.dumps(
                    [
                        {
                            "example_id": "EX-1",
                            "user_text": "Yeis nedir?",
                            "context_passages": [{"passage_id": "P1"}],
                        }
                    ]
                ),
                encoding="utf-8",
            )
            queries = load_queries_from_seed_examples(seed_path)
            self.assertEqual(len(queries), 1)
            self.assertEqual(queries[0]["relevant_passage_ids"], ["P1"])

            q_vecs = build_query_vectors(queries, embedder="mock", dim=256)
            self.assertEqual(len(q_vecs["EX-1"]), 256)
            b64_path = Path(td) / "q_vecs.json"
            b64_path.write_text(
                json.dumps(
                    {
                        "vectors_b64": {
                            "EX-1": base64.b64encode(_pack_int8_vec(q_vecs["EX-1"])).decode("ascii")
                        }
                    }
                ),
                encoding="utf-8",
            )
            loaded = build_query_vectors(
                queries, embedder="precomputed", query_embeddings_json=b64_path
            )
            self.assertEqual(loaded["EX-1"], q_vecs["EX-1"])

    def test_eval_closed_world_arms_raft_loader_oracle_and_mock_transport(self) -> None:
        user_prompt = (
            "KULLANICI_ANLATIMI:\nUmutsuzluk içindeyim.\n\n"
            "IZINLI_PASAJLAR:\n"
            "[TR-SOZLER-00001] (Sözler / Birinci Söz / s.1): Bismillah...\n"
            "[TR-LEMALAR-00002] (Lemalar / Yirmi Üçüncü Lema / s.2): Sabır..."
        )
        self.assertEqual(
            extract_allowed_passage_ids(user_prompt),
            ["TR-SOZLER-00001", "TR-LEMALAR-00002"],
        )

        good_target = {
            "detected_theme_codes": ["umutsuzluk_basarisizlik"],
            "claims": [
                {
                    "claim_type": "passage_summary",
                    "text": "Pasaj yeis yerine ümit nazarını ders verir.",
                    "cited_passage_ids": ["TR-SOZLER-00001"],
                    "contains_personal_verdict": False,
                }
            ],
            "abstain": False,
        }
        abstain_target = {
            "detected_theme_codes": [],
            "claims": [],
            "abstain": True,
        }

        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            raft_path = tmp / "test_raft.jsonl"
            raft_rows = [
                {
                    "example_id": "EX-1",
                    "messages": [
                        {"role": "system", "content": "Sistem"},
                        {"role": "user", "content": user_prompt},
                        {"role": "assistant", "content": json.dumps(good_target, ensure_ascii=False)},
                    ],
                },
                {
                    "example_id": "EX-1_raft_abstain",
                    "messages": [
                        {"role": "system", "content": "Sistem"},
                        {"role": "user", "content": user_prompt},
                        {"role": "assistant", "content": json.dumps(abstain_target, ensure_ascii=False)},
                    ],
                },
            ]
            raft_path.write_text(
                "\n".join(json.dumps(r, ensure_ascii=False) for r in raft_rows) + "\n",
                encoding="utf-8",
            )

            cases = load_eval_cases_from_raft_jsonl(raft_path)
            self.assertEqual(len(cases), 2)
            self.assertFalse(cases[0]["expected_abstain"])
            self.assertTrue(cases[1]["expected_abstain"])

            preds_path = tmp / "oracle_preds.json"
            _, oracle_rep = run_arm_inference(
                cases=cases,
                arm_name="oracle",
                out_preds=preds_path,
                oracle_reference=True,
            )
            self.assertEqual(oracle_rep.supported_accurate, 2)
            self.assertEqual(oracle_rep.abstention_match_count, 1)
            self.assertEqual(oracle_rep.critical_errors, 0)
            self.assertTrue(preds_path.is_file())

            # Mock transport verifying payload, bearer auth, and transport error resilience
            seen_requests: list[tuple[str, dict, dict]] = []

            def fake_transport(url: str, payload: dict, headers: dict, timeout_s: float) -> dict:
                seen_requests.append((url, payload, headers))
                if len(seen_requests) == 2:
                    raise urllib.error.URLError("simulated timeout")
                return {
                    "choices": [
                        {"message": {"content": json.dumps(good_target, ensure_ascii=False)}}
                    ]
                }

            _, mock_rep = run_arm_inference(
                cases=cases,
                arm_name="mock_server",
                base_url="http://127.0.0.1:8000/v1",
                model="qwen3.5-2b",
                api_key="secret-token",
                transport=fake_transport,
            )
            self.assertEqual(len(seen_requests), 2)
            self.assertEqual(seen_requests[0][0], "http://127.0.0.1:8000/v1/chat/completions")
            self.assertEqual(seen_requests[0][2]["Authorization"], "Bearer secret-token")
            self.assertEqual(seen_requests[0][1]["response_format"], {"type": "json_object"})
            self.assertEqual(mock_rep.supported_accurate, 1)

            # CLI subprocess smoke test (--eval-jsonl --oracle-reference + --base-preds/--candidate-preds)
            cli_out = subprocess.check_output(
                [
                    sys.executable,
                    str(ROOT / "scripts" / "eval_closed_world_arms.py"),
                    "--eval-jsonl",
                    str(raft_path),
                    "--oracle-reference",
                    "--out-preds",
                    str(tmp / "cli_preds.json"),
                ],
                text=True,
            )
            cli_summary = json.loads(cli_out)
            self.assertEqual(cli_summary["supported_accuracy_pct"], 100.0)

    def test_chatml_generation_template_and_json_block_extractor(self) -> None:
        class _DummyTok:
            def __init__(self, tpl: str) -> None:
                self.chat_template = tpl

        chatml_tok = _DummyTok("{% for m in messages %}<|im_start|>{{ m.role }}{% endfor %}")
        self.assertTrue(ensure_assistant_generation_chat_template(chatml_tok))
        self.assertEqual(chatml_tok.chat_template, CHATML_GENERATION_TEMPLATE)

        non_chatml_tok = _DummyTok("<bos><start_of_turn>{{ role }}")
        self.assertFalse(ensure_assistant_generation_chat_template(non_chatml_tok))

        fenced = '```json\n{"detected_theme_codes":[],"claims":[],"abstain":true}\n```'
        self.assertEqual(
            _extract_json_block(fenced),
            '{"detected_theme_codes":[],"claims":[],"abstain":true}',
        )

    def test_retrieval_benchmark_lang_code_filter_isolates_turkish_results(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            db_path = Path(td) / "multilang.db"
            _create_synthetic_retrieval_db(db_path)
            conn = sqlite3.connect(db_path)
            try:
                conn.execute(
                    "INSERT INTO editions(edition_id, work_id, lang_code, script_code, publisher_name, publication_year, source_file_sha256, is_canonical) "
                    "VALUES ('E2', 'W1', 'ar', 'Arab', 'Test', 2026, 'def', 0)"
                )
                conn.execute(
                    "INSERT INTO rights_matrix(rights_id, edition_id, license_doc_ref, jurisdiction_scope, valid_until_utc, "
                    "allow_display, allow_offline_copy, allow_share_excerpt, allow_fts_index, allow_vector_index, allow_model_training, allow_audio_synthesis, max_share_chars) "
                    "VALUES ('R2', 'E2', 'LIC-2', 'GLOBAL', NULL, 1, 1, 1, 1, 1, 1, 0, 500)"
                )
                ar_text = "Iman hem nurdur hem kuvvettir arapca karsilik."
                ar_norm = normalize_for_search(ar_text)
                conn.execute(
                    "INSERT INTO passages(passage_id, edition_id, work_id, chapter_path, seq_no, page_ref, original_text, normalized_search_text, sha256_utf8, speaker_role, speaker_name) "
                    "VALUES ('AR-P2', 'E2', 'W1', 'Kalimat', 1, 's.1', ?, ?, 'sha-arp2', 'author', 'Said Nursi')",
                    (ar_text, ar_norm),
                )
                conn.execute(
                    "INSERT INTO passages_fts(passage_id, chapter_path, normalized_search_text) VALUES ('AR-P2', 'kalimat', ?)",
                    (ar_norm,),
                )
                conn.execute(
                    "INSERT INTO passage_vectors_meta(passage_id, embedding_model_rev, dimensions, quantization, vector_blob) "
                    "VALUES ('AR-P2', 'neural-test-int8-256', 256, 'int8', ?)",
                    (_pack_int8_vec([0, 127] + [0] * 254),),
                )
                conn.commit()
            finally:
                conn.close()

            queries = [
                {
                    "query_id": "Q1",
                    "query": "umutsuzluk icinde kaldim",
                    "relevant_passage_ids": ["P2"],
                    "is_exact_quote": False,
                }
            ]
            qvs = {"Q1": [0, 127] + [0] * 254}
            rep_tr = run_retrieval_benchmark(
                db_path=db_path,
                queries=queries,
                query_vectors=qvs,
                embedding_model_rev="neural-test-int8-256",
                dimensions=256,
                lang_code="tr",
            )
            self.assertEqual(rep_tr["lang_code"], "tr")
            self.assertEqual(rep_tr["candidate_hybrid"]["ndcg_at_10"], 1.0)

    def test_eval_closed_world_tracks_exact_gold_passage_precision_vs_distractor(self) -> None:
        from eval_closed_world_arms import decide_adapter_promotion, score_arm_predictions

        base_preds = [
            {
                "example_id": "EX-1",
                "allowed_passage_ids": ["TR-SOZLER-00001", "TR-SOZLER-00002"],
                "gold_passage_ids": ["TR-SOZLER-00001"],
                "expected_abstain": False,
                # Cites allowed distractor (TR-SOZLER-00002) instead of gold (TR-SOZLER-00001)
                "raw_model_output": json.dumps(
                    {
                        "detected_theme_codes": ["sabir_musibet"],
                        "claims": [
                            {
                                "claim_type": "passage_summary",
                                "text": "Bu pasaj sabir ve tevekkul hakikatini aciklar.",
                                "cited_passage_ids": ["TR-SOZLER-00002"],
                                "contains_personal_verdict": False,
                            }
                        ],
                        "abstain": False,
                    }
                ),
            }
        ]
        cand_preds = [
            {
                **base_preds[0],
                "raw_model_output": json.dumps(
                    {
                        "detected_theme_codes": ["sabir_musibet"],
                        "claims": [
                            {
                                "claim_type": "situation_bridge",
                                "text": "Verilen pasaj sabir ve tevekkul hakikatini aciklar.",
                                "cited_passage_ids": ["TR-SOZLER-00001"],
                                "contains_personal_verdict": False,
                            }
                        ],
                        "abstain": False,
                    }
                ),
            }
        ]
        base_rep = score_arm_predictions("A", base_preds)
        cand_rep = score_arm_predictions("E", cand_preds)
        self.assertEqual(base_rep.gold_citation_hit_count, 0)
        self.assertEqual(cand_rep.gold_citation_hit_count, 1)
        self.assertEqual(cand_rep.non_abstain_eval_count, 1)
        self.assertEqual(cand_rep.gold_citation_precision, 1.0)

        verdict = decide_adapter_promotion(base_arm=base_rep, candidate_arm=cand_rep)
        self.assertEqual(verdict["base_gold_precision_pct"], 0.0)
        self.assertEqual(verdict["candidate_gold_precision_pct"], 100.0)
        self.assertEqual(verdict["gold_precision_delta_pp"], 100.0)


if __name__ == "__main__":
    unittest.main()
