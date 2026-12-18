"""Teacher draft generator & blind expert evaluation packager (PDF Section 04 & B5).

Supports:
1. Local Apache-2.0 teachers on M2 Max / Linux via OpenAI-compatible server:
   - Priority 1: Gemma 4 31B / 26B A4B
   - Priority 2: Qwen4-35B-A3B
2. Distillation-permitted API teacher:
   - Priority 3: DeepSeek V4.1 Flash / V4 Pro (§4.2 distillation clause) with HARD USD budget cap.

Enforces:
- ONLY authorized, anonymized corpus passages (zero personal user text)
- Blind candidate anonymization (`candidate_slot = A / B / C`) so two human domain experts
  review and score without seeing model names (PDF Section 04 & B5).
"""

from __future__ import annotations

import hashlib
import json
import urllib.request
from dataclasses import dataclass
from typing import Any


TEACHER_DRAFT_SYSTEM_PROMPT = (
    "Bir Risale-i Nur egitim veri taslak ureticisisin. Sana verilen tek bir izinli pasajdan "
    "gunluk modern Turkceyle yasanmis bir olay sorusu (or. umutsuzluk, gecim kaygisi, kirginlik), "
    "yalnizca verilen passage_id'ye dayanan kisa kapali-dunya iddialari ve yakin ama yanlis bir "
    "celdirici uret. Kulliyat disindan terapi, psikoloji, fetva veya baska kitap ekleme. "
    "Sadece JSON dondur."
)


@dataclass(frozen=True)
class TeacherProviderConfig:
    provider_name: str
    model_id: str
    base_url: str
    api_key: str
    usd_per_1m_input: float
    usd_per_1m_output: float
    distillation_permitted: bool


def estimate_batch_cost_usd(
    *,
    num_passages: int,
    avg_input_tokens: int,
    avg_output_tokens: int,
    config: TeacherProviderConfig,
) -> float:
    total_in = num_passages * avg_input_tokens
    total_out = num_passages * avg_output_tokens
    return (
        (total_in / 1_000_000.0) * config.usd_per_1m_input
        + (total_out / 1_000_000.0) * config.usd_per_1m_output
    )


def assert_teacher_compliance_and_budget(
    *,
    config: TeacherProviderConfig,
    num_passages: int,
    max_budget_usd: float,
    avg_input_tokens: int = 2000,
    avg_output_tokens: int = 300,
) -> float:
    if not config.distillation_permitted:
        raise PermissionError(
            f"Teacher provider '{config.provider_name}' is NOT cleared for student distillation "
            "(PDF Section 04.1)."
        )
    estimated = estimate_batch_cost_usd(
        num_passages=num_passages,
        avg_input_tokens=avg_input_tokens,
        avg_output_tokens=avg_output_tokens,
        config=config,
    )
    if estimated > max_budget_usd:
        raise ValueError(
            f"Estimated teacher batch cost ${estimated:.2f} exceeds hard cap ${max_budget_usd:.2f}"
        )
    return estimated


def anonymize_for_blind_review(
    drafts_by_model: dict[str, list[dict[str, Any]]],
    *,
    salt: str = "nurai-blind-2026",
) -> tuple[list[dict[str, Any]], dict[str, str]]:
    """Strips model identities and assigns opaque blind slot codes for dual-expert scoring."""
    blind_rows: list[dict[str, Any]] = []
    key_map: dict[str, str] = {}

    for idx, (model_id, drafts) in enumerate(sorted(drafts_by_model.items())):
        slot_hash = hashlib.sha256(f"{salt}:{model_id}".encode("utf-8")).hexdigest()[:8]
        blind_slot = f"CANDIDATE_{chr(65 + (idx % 26))}_{slot_hash}"
        key_map[blind_slot] = model_id

        for draft in drafts:
            sanitized = {
                k: v for k, v in draft.items() if k not in {"model_id", "provider_name"}
            }
            sanitized["blind_candidate_slot"] = blind_slot
            sanitized["reviewer_1_score"] = None
            sanitized["reviewer_2_score"] = None
            sanitized["expert_approved"] = False
            blind_rows.append(sanitized)

    return blind_rows, key_map


def call_openai_compatible_teacher(
    *,
    config: TeacherProviderConfig,
    passage: dict[str, Any],
    timeout_sec: int = 60,
) -> dict[str, Any]:
    """Calls local MLX/llama.cpp/Ollama server or DeepSeek API for a single licensed passage."""
    if not passage.get("allow_model_training", False):
        raise PermissionError(
            f"Passage {passage.get('passage_id')} does not have allow_model_training=True"
        )

    payload = {
        "model": config.model_id,
        "temperature": 0.2,
        "response_format": {"type": "json_object"},
        "messages": [
            {"role": "system", "content": TEACHER_DRAFT_SYSTEM_PROMPT},
            {
                "role": "user",
                "content": (
                    f"PASAJ_ID: {passage['passage_id']}\n"
                    f"ESER: {passage.get('work_title', '')} / {passage.get('chapter_path', '')}\n"
                    f"METIN:\n{passage['original_text']}"
                ),
            },
        ],
    }

    req = urllib.request.Request(
        url=f"{config.base_url.rstrip('/')}/chat/completions",
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            "Authorization": f"Bearer {config.api_key}",
        },
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=timeout_sec) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    content = data["choices"][0]["message"]["content"]
    return json.loads(content)


def build_zero_api_colab_teacher_config(
    model_id: str = "google/gemma-4-26b-a4b-it",
) -> TeacherProviderConfig:
    """Returns a $0 API open-source teacher config executed directly on Colab Ultra GPU."""
    return TeacherProviderConfig(
        provider_name="colab_ultra_local_hf",
        model_id=model_id,
        base_url="local://transformers-4bit",
        api_key="",
        usd_per_1m_input=0.0,
        usd_per_1m_output=0.0,
        distillation_permitted=True,
    )


def generate_drafts_local_hf(
    *,
    passages: list[dict[str, Any]],
    model_id: str = "google/gemma-4-26b-a4b-it",
    max_new_tokens: int = 384,
    mock: bool = False,
) -> list[dict[str, Any]]:
    """Generates closed-world SFT/RAFT teacher drafts directly on Colab Ultra GPU ($0 API).

    Every generated row is tagged `expert_approved=False` until dual domain experts verify it.
    """
    eligible = [p for p in passages if p.get("allow_model_training", False)]
    if not eligible:
        return []

    if mock:
        drafts: list[dict[str, Any]] = []
        for p in eligible:
            pid = p["passage_id"]
            drafts.append(
                {
                    "example_id": f"DRAFT-{pid}",
                    "work_id": p.get("work_id", "WORK-UNKNOWN"),
                    "passage_id": pid,
                    "user_narrative": f"Bu pasajda gecen {p.get('chapter_path', 'konu')} ile ilgili zorluk yasiyorum.",
                    "theme_codes": ["GENERAL_CONCEPT"],
                    "gold_passages": [
                        {
                            "passage_id": pid,
                            "work_title": p.get("work_title", ""),
                            "chapter_path": p.get("chapter_path", ""),
                            "page_ref": p.get("page_ref", ""),
                            "original_text": p["original_text"],
                        }
                    ],
                    "target_json": {
                        "status": "ok",
                        "theme_codes": ["GENERAL_CONCEPT"],
                        "claims": [
                            {
                                "text": f"Verilen {pid} pasaji bu konuda yalnizca kulliyat perspektifini aktarir.",
                                "cited_passage_ids": [pid],
                            }
                        ],
                        "boundary_notice": "Yalnizca Risale-i Nur metnine dayanir; kisisel fetva veya tibbi tavsiye icermez.",
                    },
                    "allow_model_training": True,
                    "is_turkish_fallback": False,
                    "expert_approved": False,
                    "model_id": model_id,
                    "provider_name": "colab_ultra_local_hf",
                }
            )
        return drafts

    try:
        import torch  # type: ignore
        from transformers import AutoModelForCausalLM, AutoTokenizer, BitsAndBytesConfig  # type: ignore
    except ImportError as exc:
        raise SystemExit(
            "Local Colab GPU teacher requires `torch`, `transformers`, and `bitsandbytes`. "
            "Run inside Colab Ultra GPU or pass --mock for dry-run."
        ) from exc

    bnb = BitsAndBytesConfig(
        load_in_4bit=True,
        bnb_4bit_quant_type="nf4",
        bnb_4bit_use_double_quant=True,
        bnb_4bit_compute_dtype=torch.bfloat16,
    )
    tokenizer = AutoTokenizer.from_pretrained(model_id)
    model = AutoModelForCausalLM.from_pretrained(
        model_id,
        quantization_config=bnb,
        device_map="auto",
    )

    drafts = []
    for p in eligible:
        messages = [
            {"role": "system", "content": TEACHER_DRAFT_SYSTEM_PROMPT},
            {
                "role": "user",
                "content": (
                    f"PASAJ_ID: {p['passage_id']}\n"
                    f"ESER: {p.get('work_title', '')} / {p.get('chapter_path', '')}\n"
                    f"METIN:\n{p['original_text']}"
                ),
            },
        ]
        prompt = tokenizer.apply_chat_template(
            messages, tokenize=False, add_generation_prompt=True
        )
        inputs = tokenizer(prompt, return_tensors="pt").to(model.device)
        with torch.no_grad():
            outputs = model.generate(
                **inputs,
                max_new_tokens=max_new_tokens,
                do_sample=False,
            )
        generated = tokenizer.decode(
            outputs[0][inputs["input_ids"].shape[1] :], skip_special_tokens=True
        ).strip()
        try:
            parsed = json.loads(generated)
        except json.JSONDecodeError:
            parsed = {"raw_output": generated, "parse_error": True}

        drafts.append(
            {
                "example_id": f"DRAFT-{p['passage_id']}",
                "work_id": p.get("work_id", "WORK-UNKNOWN"),
                "passage_id": p["passage_id"],
                "draft_payload": parsed,
                "allow_model_training": True,
                "is_turkish_fallback": False,
                "expert_approved": False,
                "model_id": model_id,
                "provider_name": "colab_ultra_local_hf",
            }
        )
    return drafts


def main() -> None:
    import argparse
    from pathlib import Path

    parser = argparse.ArgumentParser(
        description="$0 API local Colab Ultra teacher draft generator (with blind expert review output)."
    )
    parser.add_argument("--corpus-json", required=True)
    parser.add_argument("--out-blind-json", required=True)
    parser.add_argument("--model-id", default="google/gemma-4-26b-a4b-it")
    parser.add_argument("--limit", type=int, default=50)
    parser.add_argument("--mock", action="store_true")
    args = parser.parse_args()

    raw = json.loads(Path(args.corpus_json).read_text(encoding="utf-8"))
    rights_by_ed = {
        r["edition_id"]: r for r in (raw.get("rights", []) if isinstance(raw, dict) else [])
    }
    passages_raw = raw["passages"] if isinstance(raw, dict) else raw
    enriched: list[dict[str, Any]] = []
    for p in passages_raw[: args.limit]:
        ed_rights = rights_by_ed.get(p.get("edition_id", ""), {})
        enriched.append(
            {
                **p,
                "allow_model_training": bool(
                    p.get("allow_model_training", ed_rights.get("allow_model_training", False))
                ),
            }
        )

    cfg = build_zero_api_colab_teacher_config(args.model_id)
    assert_teacher_compliance_and_budget(
        config=cfg, num_passages=len(enriched), max_budget_usd=0.0
    )
    drafts = generate_drafts_local_hf(
        passages=enriched, model_id=args.model_id, mock=args.mock
    )
    blind_rows, _ = anonymize_for_blind_review({args.model_id: drafts})
    out_path = Path(args.out_blind_json)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(
        json.dumps(blind_rows, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    print(
        json.dumps(
            {
                "status": "ok",
                "backend": "colab_ultra_local_hf",
                "api_cost_usd": 0.0,
                "draft_count": len(blind_rows),
                "out_blind_json": str(out_path),
            },
            indent=2,
        )
    )


if __name__ == "__main__":
    main()
