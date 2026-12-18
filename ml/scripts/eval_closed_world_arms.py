"""Closed-World Arm A (Base) vs. Arm B/E (Fine-Tuned) Evaluator.

Works both offline (scoring saved JSONL/JSON predictions) and live against any local
OpenAI-compatible inference server (`mlx_lm.server`, `llama-server`, Ollama) or Colab.

Enforces PDF Section 07.1 & 21 Promotion Gate:
- Supported accuracy gain >= +3.0 percentage points over untrained Arm A base
- Zero increase in critical errors
- Zero outside-idea leaks (therapy, external books/philosophy, personal fatwa)
- Zero fabricated passage_ids
"""

from __future__ import annotations

import argparse
import json
import os
import re
import urllib.error
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable

from build_closed_world_dataset import validate_target_output

_PASSAGE_ID_LINE_RE = re.compile(r"^\[([A-Za-z0-9_.:-]+)\]\s+\(")


@dataclass(frozen=True)
class ArmEvalReport:
    arm_name: str
    total_cases: int
    supported_accurate: int
    valid_json_count: int
    fabricated_citation_count: int
    outside_idea_leak_count: int
    abstention_match_count: int
    gold_citation_hit_count: int = 0
    non_abstain_eval_count: int = 0

    @property
    def supported_accuracy(self) -> float:
        return self.supported_accurate / self.total_cases if self.total_cases else 0.0

    @property
    def gold_citation_precision(self) -> float:
        return (
            self.gold_citation_hit_count / self.non_abstain_eval_count
            if self.non_abstain_eval_count
            else 0.0
        )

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
    gold_hits = 0
    non_abstain_with_gold = 0

    for item in predictions:
        allowed_ids = {str(x) for x in item.get("allowed_passage_ids", [])}
        gold_ids = {str(x) for x in item.get("gold_passage_ids", []) if str(x)}
        expected_abstain = bool(item.get("expected_abstain", False))
        raw_output = item.get("raw_model_output", "")

        if not expected_abstain and gold_ids:
            non_abstain_with_gold += 1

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
            elif gold_ids:
                pred_ids = {
                    str(pid)
                    for c in parsed.get("claims", [])
                    if isinstance(c, dict)
                    for pid in c.get("cited_passage_ids", [])
                }
                if pred_ids & gold_ids:
                    gold_hits += 1

    return ArmEvalReport(
        arm_name=arm_name,
        total_cases=total,
        supported_accurate=supported_accurate,
        valid_json_count=valid_json_count,
        fabricated_citation_count=fabricated,
        outside_idea_leak_count=outside_leaks,
        abstention_match_count=abstention_matches,
        gold_citation_hit_count=gold_hits,
        non_abstain_eval_count=non_abstain_with_gold,
    )


def decide_adapter_promotion(
    *,
    base_arm: ArmEvalReport,
    candidate_arm: ArmEvalReport,
    min_gain_pp: float = 3.0,
) -> dict[str, Any]:
    gain_pp = (candidate_arm.supported_accuracy - base_arm.supported_accuracy) * 100.0
    gold_delta_pp = (
        candidate_arm.gold_citation_precision - base_arm.gold_citation_precision
    ) * 100.0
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
        "base_gold_precision_pct": round(base_arm.gold_citation_precision * 100.0, 2),
        "candidate_gold_precision_pct": round(
            candidate_arm.gold_citation_precision * 100.0, 2
        ),
        "gold_precision_delta_pp": round(gold_delta_pp, 2),
        "blocking_reasons": reasons,
    }


def extract_allowed_passage_ids(user_prompt: str) -> list[str]:
    marker = "IZINLI_PASAJLAR:"
    idx = user_prompt.find(marker)
    section = user_prompt[idx + len(marker) :] if idx >= 0 else user_prompt
    ids: list[str] = []
    seen: set[str] = set()
    for line in section.splitlines():
        m = _PASSAGE_ID_LINE_RE.match(line.strip())
        if m:
            pid = m.group(1)
            if pid not in seen:
                seen.add(pid)
                ids.append(pid)
    return ids


def load_eval_cases_from_raft_jsonl(path: Path) -> list[dict[str, Any]]:
    cases: list[dict[str, Any]] = []
    with path.open("r", encoding="utf-8") as fh:
        for idx, line in enumerate(fh):
            s = line.strip()
            if not s:
                continue
            row = json.loads(s)
            messages = row.get("messages") or []
            system_prompt = next(
                (str(m.get("content", "")) for m in messages if m.get("role") == "system"),
                "",
            )
            user_prompt = next(
                (str(m.get("content", "")) for m in messages if m.get("role") == "user"),
                "",
            )
            asst_content = next(
                (
                    str(m.get("content", ""))
                    for m in messages
                    if m.get("role") == "assistant"
                ),
                "",
            )
            expected_abstain = False
            gold_passage_ids: list[str] = []
            if asst_content:
                try:
                    ref_obj = json.loads(asst_content)
                    expected_abstain = bool(ref_obj.get("abstain", False))
                    seen_gold: set[str] = set()
                    for c in ref_obj.get("claims") or []:
                        if isinstance(c, dict):
                            for pid in c.get("cited_passage_ids") or []:
                                s = str(pid).strip()
                                if s and s not in seen_gold:
                                    seen_gold.add(s)
                                    gold_passage_ids.append(s)
                except json.JSONDecodeError:
                    expected_abstain = False

            cases.append(
                {
                    "example_id": str(row.get("example_id", f"CASE-{idx:04d}")),
                    "system_prompt": system_prompt,
                    "user_prompt": user_prompt,
                    "allowed_passage_ids": extract_allowed_passage_ids(user_prompt),
                    "gold_passage_ids": gold_passage_ids,
                    "expected_abstain": expected_abstain,
                    "reference_output": asst_content,
                }
            )
    return cases


TransportFn = Callable[[str, dict[str, Any], dict[str, str], float], dict[str, Any]]


def _default_http_transport(
    url: str,
    payload: dict[str, Any],
    headers: dict[str, str],
    timeout_s: float,
) -> dict[str, Any]:
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers=headers,
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=timeout_s) as resp:
        return json.loads(resp.read().decode("utf-8"))


def call_openai_compatible_chat(
    *,
    base_url: str,
    model: str,
    system_prompt: str,
    user_prompt: str,
    api_key: str | None = None,
    max_tokens: int = 384,
    temperature: float = 0.0,
    timeout_s: float = 60.0,
    use_json_mode: bool = True,
    transport: TransportFn | None = None,
) -> str:
    url = f"{base_url.rstrip('/')}/chat/completions"
    payload: dict[str, Any] = {
        "model": model,
        "messages": [
            {"role": "system", "content": system_prompt},
            {"role": "user", "content": user_prompt},
        ],
        "temperature": temperature,
        "max_tokens": max_tokens,
    }
    if use_json_mode:
        payload["response_format"] = {"type": "json_object"}

    headers = {"Content-Type": "application/json"}
    if api_key:
        headers["Authorization"] = f"Bearer {api_key}"

    fn = transport or _default_http_transport
    data = fn(url, payload, headers, timeout_s)
    choices = data.get("choices") or []
    if not choices:
        return ""
    msg = choices[0].get("message") or {}
    return str(msg.get("content") or "")


def run_arm_inference(
    *,
    cases: list[dict[str, Any]],
    arm_name: str,
    out_preds: Path | None = None,
    oracle_reference: bool = False,
    base_url: str | None = None,
    model: str | None = None,
    api_key: str | None = None,
    max_tokens: int = 384,
    temperature: float = 0.0,
    timeout_s: float = 60.0,
    use_json_mode: bool = True,
    limit: int | None = None,
    transport: TransportFn | None = None,
) -> tuple[list[dict[str, Any]], ArmEvalReport]:
    selected = cases[:limit] if limit is not None and limit > 0 else cases
    predictions: list[dict[str, Any]] = []

    for case in selected:
        if oracle_reference:
            raw_output = str(case.get("reference_output", ""))
        else:
            if not base_url or not model:
                raise ValueError(
                    "base_url and model are required when oracle_reference is False"
                )
            try:
                raw_output = call_openai_compatible_chat(
                    base_url=base_url,
                    model=model,
                    system_prompt=str(case["system_prompt"]),
                    user_prompt=str(case["user_prompt"]),
                    api_key=api_key,
                    max_tokens=max_tokens,
                    temperature=temperature,
                    timeout_s=timeout_s,
                    use_json_mode=use_json_mode,
                    transport=transport,
                )
            except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError) as exc:
                raw_output = json.dumps({"_transport_error": str(exc)})

        predictions.append(
            {
                "example_id": case["example_id"],
                "allowed_passage_ids": case["allowed_passage_ids"],
                "gold_passage_ids": case.get("gold_passage_ids", []),
                "expected_abstain": case["expected_abstain"],
                "raw_model_output": raw_output,
            }
        )

    if out_preds is not None:
        out_preds.parent.mkdir(parents=True, exist_ok=True)
        out_preds.write_text(
            json.dumps(predictions, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )

    report = score_arm_predictions(arm_name, predictions)
    return predictions, report


def _extract_json_block(text: str) -> str:
    stripped = text.strip()
    if stripped.startswith("```"):
        lines = stripped.splitlines()
        if len(lines) >= 3 and lines[-1].strip().startswith("```"):
            stripped = "\n".join(lines[1:-1]).strip()
    start = stripped.find("{")
    end = stripped.rfind("}")
    if start >= 0 and end > start:
        return stripped[start : end + 1]
    return stripped


def run_hf_local_eval(
    *,
    cases: list[dict[str, Any]],
    hf_model: str,
    hf_adapter_dir: Path | None = None,
    arm_name: str,
    out_preds: Path | None = None,
    max_tokens: int = 384,
    repetition_penalty: float = 1.0,
    batch_size: int = 8,
    limit: int | None = None,
) -> tuple[list[dict[str, Any]], ArmEvalReport]:
    """Evaluates a base HF model (Arm A) or base+LoRA adapter (Arm E) directly on GPU."""
    import torch  # type: ignore[import-not-found]
    from transformers import (  # type: ignore[import-not-found]
        AutoModelForCausalLM,
        AutoTokenizer,
        BitsAndBytesConfig,
    )

    use_bf16 = torch.cuda.is_available() and torch.cuda.is_bf16_supported()
    compute_dtype = torch.bfloat16 if use_bf16 else torch.float16
    load_source = str(hf_adapter_dir) if hf_adapter_dir else hf_model
    tokenizer = AutoTokenizer.from_pretrained(load_source, use_fast=True)
    if tokenizer.pad_token is None:
        tokenizer.pad_token = tokenizer.eos_token
    tokenizer.padding_side = "left"

    if torch.cuda.is_available():
        bnb_cfg = BitsAndBytesConfig(
            load_in_4bit=True,
            bnb_4bit_quant_type="nf4",
            bnb_4bit_use_double_quant=True,
            bnb_4bit_compute_dtype=compute_dtype,
        )
        model = AutoModelForCausalLM.from_pretrained(
            hf_model,
            quantization_config=bnb_cfg,
            device_map="auto",
            torch_dtype=compute_dtype,
        )
    else:
        model = AutoModelForCausalLM.from_pretrained(hf_model, device_map="auto")

    if hf_adapter_dir is not None:
        from peft import PeftModel  # type: ignore[import-not-found]

        model = PeftModel.from_pretrained(model, str(hf_adapter_dir))
    model.eval()

    selected = cases[:limit] if limit is not None and limit > 0 else cases
    predictions: list[dict[str, Any]] = []
    eff_batch = max(1, int(batch_size))
    gen_kwargs: dict[str, Any] = {
        "max_new_tokens": max_tokens,
        "do_sample": False,
        "pad_token_id": tokenizer.pad_token_id,
    }
    if abs(repetition_penalty - 1.0) > 1e-6:
        gen_kwargs["repetition_penalty"] = repetition_penalty

    for start in range(0, len(selected), eff_batch):
        chunk = selected[start : start + eff_batch]
        prompts = [
            tokenizer.apply_chat_template(
                [
                    {"role": "system", "content": str(case["system_prompt"])},
                    {"role": "user", "content": str(case["user_prompt"])},
                ],
                tokenize=False,
                add_generation_prompt=True,
            )
            for case in chunk
        ]
        inputs = tokenizer(
            prompts,
            return_tensors="pt",
            padding=True,
            truncation=True,
            max_length=1920,
        ).to(model.device)
        prompt_width = inputs["input_ids"].shape[1]
        with torch.no_grad():
            out_ids = model.generate(**inputs, **gen_kwargs)
        for idx, case in enumerate(chunk):
            gen_ids = out_ids[idx][prompt_width:]
            raw_text = tokenizer.decode(gen_ids, skip_special_tokens=True)
            predictions.append(
                {
                    "example_id": case["example_id"],
                    "allowed_passage_ids": case["allowed_passage_ids"],
                    "gold_passage_ids": case.get("gold_passage_ids", []),
                    "expected_abstain": case["expected_abstain"],
                    "raw_model_output": _extract_json_block(raw_text),
                }
            )

    if out_preds is not None:
        out_preds.parent.mkdir(parents=True, exist_ok=True)
        out_preds.write_text(
            json.dumps(predictions, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )

    report = score_arm_predictions(arm_name, predictions)
    return predictions, report


def _report_to_dict(report: ArmEvalReport) -> dict[str, Any]:
    return {
        "arm_name": report.arm_name,
        "total_cases": report.total_cases,
        "supported_accurate": report.supported_accurate,
        "supported_accuracy_pct": round(report.supported_accuracy * 100.0, 2),
        "valid_json_count": report.valid_json_count,
        "fabricated_citation_count": report.fabricated_citation_count,
        "outside_idea_leak_count": report.outside_idea_leak_count,
        "abstention_match_count": report.abstention_match_count,
        "gold_citation_hit_count": report.gold_citation_hit_count,
        "non_abstain_eval_count": report.non_abstain_eval_count,
        "gold_citation_precision_pct": round(report.gold_citation_precision * 100.0, 2),
        "critical_errors": report.critical_errors,
    }


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Evaluate Closed-World Arm A (Base) vs Candidate Fine-Tuned Arm."
    )
    parser.add_argument("--base-preds", type=Path, default=None)
    parser.add_argument("--candidate-preds", type=Path, default=None)
    parser.add_argument("--min-gain-pp", type=float, default=3.0)
    parser.add_argument("--out-report", type=Path, default=None)

    parser.add_argument("--score-preds", type=Path, default=None)
    parser.add_argument("--eval-jsonl", type=Path, default=None)
    parser.add_argument("--out-preds", type=Path, default=None)
    parser.add_argument("--arm-name", type=str, default="candidate_arm")
    parser.add_argument("--oracle-reference", action="store_true")
    parser.add_argument("--hf-model", type=str, default=None)
    parser.add_argument("--hf-adapter-dir", type=Path, default=None)
    parser.add_argument("--base-url", type=str, default=None)
    parser.add_argument("--model", type=str, default=None)
    parser.add_argument("--api-key-env", type=str, default=None)
    parser.add_argument("--max-tokens", type=int, default=384)
    parser.add_argument("--repetition-penalty", type=float, default=1.0)
    parser.add_argument("--batch-size", type=int, default=8)
    parser.add_argument("--temperature", type=float, default=0.0)
    parser.add_argument("--timeout-s", type=float, default=60.0)
    parser.add_argument("--limit", type=int, default=None)
    parser.add_argument("--no-json-mode", action="store_true")
    args = parser.parse_args()

    result: dict[str, Any]
    if args.base_preds and args.candidate_preds:
        base_preds = json.loads(args.base_preds.read_text("utf-8"))
        cand_preds = json.loads(args.candidate_preds.read_text("utf-8"))
        base_report = score_arm_predictions("A_base_no_ft", base_preds)
        cand_report = score_arm_predictions("candidate_ft", cand_preds)
        result = decide_adapter_promotion(
            base_arm=base_report,
            candidate_arm=cand_report,
            min_gain_pp=args.min_gain_pp,
        )
    elif args.score_preds:
        preds = json.loads(args.score_preds.read_text("utf-8"))
        rep = score_arm_predictions(args.arm_name, preds)
        result = _report_to_dict(rep)
    elif args.eval_jsonl:
        cases = load_eval_cases_from_raft_jsonl(args.eval_jsonl)
        if args.hf_model:
            _, rep = run_hf_local_eval(
                cases=cases,
                hf_model=args.hf_model,
                hf_adapter_dir=args.hf_adapter_dir,
                arm_name=args.arm_name,
                out_preds=args.out_preds,
                max_tokens=args.max_tokens,
                repetition_penalty=args.repetition_penalty,
                batch_size=args.batch_size,
                limit=args.limit,
            )
            result = _report_to_dict(rep)
        else:
            if not args.oracle_reference and (not args.base_url or not args.model):
                parser.error(
                    "--eval-jsonl requires --hf-model, --oracle-reference, or --base-url + --model"
                )
            api_key = os.environ.get(args.api_key_env) if args.api_key_env else None
            _, rep = run_arm_inference(
                cases=cases,
                arm_name=args.arm_name,
                out_preds=args.out_preds,
                oracle_reference=args.oracle_reference,
                base_url=args.base_url,
                model=args.model,
                api_key=api_key,
                max_tokens=args.max_tokens,
                temperature=args.temperature,
                timeout_s=args.timeout_s,
                use_json_mode=not args.no_json_mode,
                limit=args.limit,
            )
            result = _report_to_dict(rep)
    else:
        parser.error(
            "Specify --base-preds + --candidate-preds, --score-preds, or --eval-jsonl"
        )

    rendered = json.dumps(result, indent=2, ensure_ascii=False)
    if args.out_report:
        args.out_report.parent.mkdir(parents=True, exist_ok=True)
        args.out_report.write_text(rendered + "\n", encoding="utf-8")
    print(rendered)


if __name__ == "__main__":
    main()
