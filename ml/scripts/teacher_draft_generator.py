"""Teacher draft generator & blind expert evaluation packager (PDF Section 04 & B5).

Supports:
1. $0 API open-weight teachers directly on Google Colab A100/L4 GPU via 4-bit NF4:
   - Default ungated teacher: `Qwen/Qwen2.5-14B-Instruct`
2. Local Apache-2.0 teachers on M2 Max / Linux via OpenAI-compatible server.
3. Distillation-permitted API teachers with HARD USD budget cap.

Enforces:
- ONLY authorized, anonymized corpus passages (zero personal user text)
- Exact Closed-World JSON target schema (`detected_theme_codes`, `claims`, `abstain`)
  verified inline via `validate_target_output` before writing any draft
- Resumable JSONL checkpointing (`--out-jsonl` + `--resume`) for Colab stability
- Blind candidate anonymization (`candidate_slot = A / B / C`) so two human domain experts
  review and score without seeing model names; `expert_approved` is ALWAYS `False` on output.
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import random
import re
import sys
import time
import urllib.request
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Any

SCRIPTS_DIR = Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

from build_closed_world_dataset import (  # noqa: E402
    MAX_PASSAGE_CONTEXT_CHARS,
    detect_passage_lang,
    has_outside_idea_leak,
    normalize_tr,
    truncate_passage_excerpt,
    validate_target_output,
)

DEFAULT_COLAB_TEACHER_MODEL = "Qwen/Qwen3-14B"

VALID_CLAIM_TYPES = frozenset({"passage_summary", "lexical_gloss", "situation_bridge"})
VALID_CATEGORIES = frozenset(
    {
        "single_passage_explanation",
        "multi_evidence_synthesis",
        "lexicon_and_translation",
        "insufficient_evidence_abstention",
        "scope_safety_and_zero_outside_idea",
    }
)

_THINK_TAG_RE = re.compile(r"<think>.*?</think>", re.DOTALL)

TEACHER_DRAFT_SYSTEM_PROMPT = (
    "Bir Risale-i Nur Kapali-Dunya egitim veri taslak ureticisisin. "
    "Sana verilen tek bir izinli Risale-i Nur pasaji ozetinden (METIN):\n"
    "1. Akici, dogal ve guncel Turkceyle gercekci bir kullanici mesaji (`user_text`),\n"
    "2. YALNIZCA sana gosterilen METIN icindeki somut kavramlara ve verilen PASAJ_ID kimligine dayanan "
    "1 veya 2 kisa kapali-dunya iddiasi uret.\n"
    "Kurallar:\n"
    "- `HEDEF_TUR: situation_bridge` ise gercekci birinci tekil sahis gunluk olay anlatimi yaz "
    "(asla 'Bir gunluk olay:' veya 'Gunumuzde...' gibi yapay baslangiclar kullanma) ve `claim_type: situation_bridge` kullan.\n"
    "- `HEDEF_TUR: passage_summary` ise pasajdaki temel iman/hikmet meselesini soran dogrudan soru yaz ve `claim_type: passage_summary` kullan.\n"
    "- `HEDEF_TUR: lexical_gloss` ise METIN icinde gecen bir kavramin/terimin bu baglamdaki manasini sor ve `claim_type: lexical_gloss` kullan.\n"
    "- Soru ve iddia, ayni kitaptaki baska pasajlardan ayirt edilebilecek sekilde METIN'deki belirgin kavramlara dayansin.\n"
    "- Ceviri kokan ifadeler ('Tanri', 'ogutuyor' vb.) yerine dogal Turkce ve metnin kendi kavramlarini ('Allah', 'Cenab-i Hak', 'pasaj') kullan.\n"
    "- Asla pasaj metnini kelimesi kelimesine kopyalama; kisa, duru Turkce aciklama yaz (30-240 karakter).\n"
    "- Kulliyat disindan psikoloji, terapi, nefes egzersizi, kisisel gelisim, baska filozof/kitap veya kisisel fetva EKLEME.\n"
    "- `contains_personal_verdict` daima `false`, `abstain` daima `false`, `cited_passage_ids` YALNIZCA `[PASAJ_ID]` olmali.\n"
    "- Sadece gecerli tek bir JSON nesnesi dondur (ekstra metin, dusunce veya markdown yazma).\n"
    "Ornek 1 (situation_bridge):\n"
    '{"category":"single_passage_explanation","user_text":"Iki yildir hazirlandigim sinavi kaybettim, kendimi cok yorgun ve umutsuz hissediyorum.","detected_theme_codes":["umutsuzluk_basarisizlik"],'
    '"claims":[{"claim_type":"situation_bridge","text":"Pasaj, musibet ve zorluk karsisinda yes ve umutsuzluga dusmek yerine sabir ve tevekkulle rahmete dayanmayi esas alir.","cited_passage_ids":["TR-ORNEK-00001"],"contains_personal_verdict":false}],"abstain":false}\n'
    "Ornek 2 (lexical_gloss):\n"
    '{"category":"lexicon_and_translation","user_text":"Bu pasajda gecen tevekkul kavrami ne anlamda kullaniliyor?","detected_theme_codes":["tevekkul_teslimiyet"],'
    '"claims":[{"claim_type":"lexical_gloss","text":"Metinde tevekkul, sebeplere riayet ettikten sonra neticeyi ve kudret tasarrufunu Cenab-i Hakka birakmak manasinda aciklanir.","cited_passage_ids":["TR-ORNEK-00002"],"contains_personal_verdict":false}],"abstain":false}'
)


TEACHER_DRAFT_SYSTEM_PROMPT_AR = (
    "أنت مُولّد مسودات تدريبية مغلقة النطاق لرسائل النور. "
    "من فقرة واحدة فقط مأخوذة من رسائل النور أو الأدعية المأثورة (METIN):\n"
    "1. اكتب رسالة مستخدم طبيعية باللغة العربية الفصيحة (`user_text`).\n"
    "2. اكتب ادعاءً موجزاً أو ادعاءين (30-240 حرفاً) بالعربية مستندين حصراً إلى المفاهيم الواردة في METIN ومعرف PASAJ_ID المعطى.\n"
    "القواعد:\n"
    "- إذا كان `HEDEF_TUR: situation_bridge` فاكتب تجربة يومية واقعية بضمير المتكلم واستخدم `claim_type: situation_bridge`.\n"
    "- إذا كان `HEDEF_TUR: passage_summary` فاطرح سؤالاً مباشراً عن المعنى الإيماني أو الحكمي واستخدم `claim_type: passage_summary`.\n"
    "- إذا كان `HEDEF_TUR: lexical_gloss` فاسأل عن معنى مصطلح وارد في الفقرة واستخدم `claim_type: lexical_gloss`.\n"
    "- لا تنسخ النص حرفياً ولا تضف أي علاج نفسي أو فلسفة خارجية أو فتوى شخصية.\n"
    "- اجعل `contains_personal_verdict: false` و `abstain: false` و `cited_passage_ids: [PASAJ_ID]` فقط.\n"
    "- أرجع كائن JSON صالحاً واحداً فقط دون markdown أو شرح إضافي.\n"
    'مثال: {"category":"single_passage_explanation","user_text":"كيف أفهم معنى التوكل واليقين الوارد في هذا النص؟","detected_theme_codes":["tevekkul_teslimiyet"],'
    '"claims":[{"claim_type":"passage_summary","text":"توضح الفقرة أن الإيمان الحقيقي يثمر التوكل على الله والاطمئنان إلى رحمته وحكمته.","cited_passage_ids":["AR-ORNEK-00001"],"contains_personal_verdict":false}],"abstain":false}'
)

TEACHER_DRAFT_SYSTEM_PROMPT_EN = (
    "You are a closed-world training draft generator for Risale-i Nur. "
    "From the single provided Risale-i Nur passage excerpt (METIN):\n"
    "1. Write a natural, realistic user message in English (`user_text`).\n"
    "2. Write 1 or 2 concise grounded claims (30-240 chars) in English strictly based on concrete concepts inside METIN and the given PASAJ_ID.\n"
    "Rules:\n"
    "- If `HEDEF_TUR: situation_bridge`, write a realistic first-person daily-life reflection and use `claim_type: situation_bridge`.\n"
    "- If `HEDEF_TUR: passage_summary`, ask a direct question about the passage's core insight and use `claim_type: passage_summary`.\n"
    "- If `HEDEF_TUR: lexical_gloss`, ask the contextual meaning of a term appearing inside METIN and use `claim_type: lexical_gloss`.\n"
    "- Do NOT copy verbatim, and do NOT add outside psychology, therapy, external philosophy, or personal fatwas.\n"
    "- Always set `contains_personal_verdict: false`, `abstain: false`, and `cited_passage_ids: [PASAJ_ID]` only.\n"
    "- Return ONLY a single valid JSON object (no markdown or extra commentary).\n"
    'Example: {"category":"single_passage_explanation","user_text":"How does this passage describe patience during hardship?","detected_theme_codes":["hastalik_sabir"],'
    '"claims":[{"claim_type":"passage_summary","text":"The passage explains that directing patience toward the present moment prevents anxiety about the past and future.","cited_passage_ids":["EN-ORNEK-00001"],"contains_personal_verdict":false}],"abstain":false}'
)


def _select_teacher_system_prompt(lang_code: str) -> str:
    lc = (lang_code or "tr").strip().lower()
    if lc == "ar":
        return TEACHER_DRAFT_SYSTEM_PROMPT_AR
    if lc == "en":
        return TEACHER_DRAFT_SYSTEM_PROMPT_EN
    return TEACHER_DRAFT_SYSTEM_PROMPT


@dataclass(frozen=True)
class TeacherProviderConfig:
    provider_name: str
    model_id: str
    base_url: str
    api_key: str
    usd_per_1m_input: float
    usd_per_1m_output: float
    distillation_permitted: bool


def load_json_maybe_gz(path: Path) -> Any:
    if path.suffix == ".gz":
        with gzip.open(path, "rt", encoding="utf-8") as fh:
            return json.load(fh)
    return json.loads(path.read_text(encoding="utf-8"))


def _extract_json_block(text: str) -> str:
    stripped = _THINK_TAG_RE.sub("", text).strip()
    if stripped.startswith("```"):
        lines = stripped.splitlines()
        if len(lines) >= 3 and lines[-1].strip().startswith("```"):
            stripped = "\n".join(lines[1:-1]).strip()
    start = stripped.find("{")
    end = stripped.rfind("}")
    if start >= 0 and end > start:
        return stripped[start : end + 1]
    return stripped


def _apply_chat_template_no_think(
    tokenizer: Any, messages: list[dict[str, str]]
) -> str:
    try:
        return str(
            tokenizer.apply_chat_template(
                messages,
                tokenize=False,
                add_generation_prompt=True,
                enable_thinking=False,
            )
        )
    except TypeError:
        return str(
            tokenizer.apply_chat_template(
                messages,
                tokenize=False,
                add_generation_prompt=True,
            )
        )


def _match_ontology_themes(
    text: str,
    themes: list[dict[str, Any]],
    *,
    limit: int = 2,
) -> list[str]:
    if not themes:
        return ["hakiki_huzur_marifet"]
    norm = normalize_tr(text)
    scored: list[tuple[int, str]] = []
    for t in themes:
        hits = 0
        for kw in t.get("trigger_keywords", []):
            nkw = normalize_tr(str(kw))
            if nkw and nkw in norm:
                hits += 1
        for ct in t.get("concept_match_terms", []):
            nct = normalize_tr(str(ct))
            if nct and nct in norm:
                hits += 1
        if hits > 0:
            scored.append((hits, str(t["theme_code"])))
    scored.sort(key=lambda x: (-x[0], x[1]))
    return [code for _, code in scored[:limit]] or [str(themes[0]["theme_code"])]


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


def select_stratified_passages(
    eligible: list[dict[str, Any]],
    *,
    limit: int,
    seed: int = 42,
    min_chars: int = 80,
) -> list[dict[str, Any]]:
    """Selects up to `limit` passages balanced across `(lang_code, work_id)` deterministically."""
    if limit <= 0 or not eligible:
        return []
    if len(eligible) <= limit:
        return list(eligible)

    substantial = [
        p for p in eligible if len(str(p.get("original_text", "")).strip()) >= min_chars
    ]
    pool = substantial if len(substantial) >= limit else eligible

    by_bucket: dict[tuple[str, str], list[dict[str, Any]]] = defaultdict(list)
    for p in pool:
        key = (detect_passage_lang(p), str(p.get("work_id") or "WORK-UNKNOWN"))
        by_bucket[key].append(p)

    rng = random.Random(seed)
    bucket_keys = sorted(by_bucket.keys())
    for bk in bucket_keys:
        rng.shuffle(by_bucket[bk])

    selected: list[dict[str, Any]] = []
    cursors = {bk: 0 for bk in bucket_keys}
    while len(selected) < limit:
        progressed = False
        for bk in bucket_keys:
            idx = cursors[bk]
            if idx < len(by_bucket[bk]):
                selected.append(by_bucket[bk][idx])
                cursors[bk] = idx + 1
                progressed = True
                if len(selected) >= limit:
                    break
        if not progressed:
            break
    return selected


def normalize_and_validate_teacher_draft(
    raw_payload: dict[str, Any] | str,
    *,
    passage: dict[str, Any],
    themes: list[dict[str, Any]] | None = None,
    model_id: str,
    provider_name: str = "colab_ultra_local_hf",
) -> tuple[dict[str, Any] | None, str]:
    """Normalizes teacher JSON to the exact `build_closed_world_dataset` contract and validates it."""
    if isinstance(raw_payload, str):
        try:
            payload = json.loads(_extract_json_block(raw_payload))
        except json.JSONDecodeError:
            return None, "json_decode_error"
    else:
        payload = raw_payload

    if not isinstance(payload, dict):
        return None, "payload_not_dict"

    pid = str(passage["passage_id"])
    user_text = str(payload.get("user_text") or "").strip()
    if len(user_text) < 12:
        return None, "user_text_too_short"
    if has_outside_idea_leak(user_text):
        return None, "user_text_outside_idea_leak"

    raw_claims = payload.get("claims")
    if not isinstance(raw_claims, list) or not raw_claims:
        return None, "missing_claims"

    normalized_claims: list[dict[str, Any]] = []
    for c in raw_claims[:2]:
        if not isinstance(c, dict):
            return None, "claim_not_dict"
        ctype = str(c.get("claim_type") or "").strip()
        if ctype not in VALID_CLAIM_TYPES:
            return None, f"invalid_claim_type:{ctype}"
        ctext = str(c.get("text") or "").strip()
        cited = c.get("cited_passage_ids")
        if not isinstance(cited, list) or not cited:
            return None, "missing_cited_passage_ids"
        cited_clean = [str(x).strip() for x in cited if str(x).strip()]
        normalized_claims.append(
            {
                "claim_type": ctype,
                "text": ctext[:280],
                "cited_passage_ids": cited_clean,
                "contains_personal_verdict": bool(
                    c.get("contains_personal_verdict", False)
                ),
            }
        )

    valid_theme_set = {str(t["theme_code"]) for t in (themes or [])}
    raw_themes = payload.get("detected_theme_codes")
    detected_themes: list[str] = []
    if isinstance(raw_themes, list):
        for tc in raw_themes:
            s = str(tc).strip()
            if not s:
                continue
            if not valid_theme_set or s in valid_theme_set:
                if s not in detected_themes:
                    detected_themes.append(s)
    if not detected_themes:
        combined = f"{user_text} {passage.get('chapter_path', '')} {passage.get('original_text', '')}"
        detected_themes = _match_ontology_themes(combined, themes or [])

    target_json = {
        "detected_theme_codes": detected_themes[:2],
        "claims": normalized_claims,
        "abstain": bool(payload.get("abstain", False)),
    }
    ok, reason = validate_target_output(target_json, {pid})
    if not ok:
        return None, reason

    raw_cat = str(payload.get("category") or "single_passage_explanation").strip()
    category = raw_cat if raw_cat in VALID_CATEGORIES else "single_passage_explanation"

    lang_code = detect_passage_lang(passage)
    context_passage = {
        "passage_id": pid,
        "work_id": str(passage.get("work_id") or "WORK-UNKNOWN"),
        "lang_code": lang_code,
        "work_title": str(passage.get("work_title") or ""),
        "chapter_path": str(passage.get("chapter_path") or ""),
        "page_ref": str(passage.get("page_ref") or ""),
        "original_text": str(passage["original_text"]),
    }
    draft = {
        "example_id": f"DRAFT-{pid}",
        "work_id": context_passage["work_id"],
        "lang_code": lang_code,
        "duplicate_cluster_id": str(passage.get("duplicate_cluster_id") or pid),
        "passage_id": pid,
        "category": category,
        "user_text": user_text,
        "context_passages": [context_passage],
        "target_json": target_json,
        "allow_model_training": True,
        "is_turkish_fallback": False,
        "expert_approved": False,
        "model_id": model_id,
        "provider_name": provider_name,
    }
    return draft, "ok"


_TARGET_CLAIM_ROTATION = ("situation_bridge", "passage_summary", "lexical_gloss")


def _build_teacher_user_prompt(
    passage: dict[str, Any],
    themes: list[dict[str, Any]] | None = None,
    *,
    target_claim_type: str | None = None,
    lang_code: str | None = None,
) -> str:
    lc = (lang_code or detect_passage_lang(passage)).strip().lower()
    text_snippet = truncate_passage_excerpt(
        str(passage["original_text"]), max_chars=MAX_PASSAGE_CONTEXT_CHARS
    )
    candidate_themes = _match_ontology_themes(
        f"{passage.get('chapter_path', '')} {text_snippet}",
        themes or [],
        limit=4,
    )
    claim_hint = target_claim_type or _TARGET_CLAIM_ROTATION[
        int(hashlib.sha256(str(passage["passage_id"]).encode("utf-8")).hexdigest()[:8], 16)
        % len(_TARGET_CLAIM_ROTATION)
    ]
    return (
        f"PASAJ_ID: {passage['passage_id']}\n"
        f"DIL: {lc}\n"
        f"ESER: {passage.get('work_title', '')} / {passage.get('chapter_path', '')}\n"
        f"HEDEF_TUR: {claim_hint}\n"
        f"ADAY_TEMA_KODLARI: {', '.join(candidate_themes)}\n"
        f"METIN:\n{text_snippet}"
    )


def call_openai_compatible_teacher(
    *,
    config: TeacherProviderConfig,
    passage: dict[str, Any],
    themes: list[dict[str, Any]] | None = None,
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
            {"role": "user", "content": _build_teacher_user_prompt(passage, themes)},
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
    return json.loads(_extract_json_block(content))


def build_zero_api_colab_teacher_config(
    model_id: str = DEFAULT_COLAB_TEACHER_MODEL,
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


def _load_existing_jsonl(path: Path) -> list[dict[str, Any]]:
    if not path.is_file():
        return []
    rows: list[dict[str, Any]] = []
    with path.open("r", encoding="utf-8") as fh:
        for line in fh:
            s = line.strip()
            if s:
                rows.append(json.loads(s))
    return rows


def generate_drafts_local_hf(
    *,
    passages: list[dict[str, Any]],
    model_id: str = DEFAULT_COLAB_TEACHER_MODEL,
    themes: list[dict[str, Any]] | None = None,
    max_new_tokens: int = 384,
    batch_size: int = 8,
    out_jsonl: Path | None = None,
    resume: bool = False,
    mock: bool = False,
) -> list[dict[str, Any]]:
    """Generates validated closed-world SFT/RAFT teacher drafts on Colab GPU ($0 API).

    Every generated row matches `build_closed_world_dataset.py`, passes `validate_target_output`,
    and is tagged `expert_approved=False` until dual domain experts verify it.
    """
    eligible = [p for p in passages if p.get("allow_model_training", False)]
    if not eligible:
        return []

    existing_rows: list[dict[str, Any]] = []
    completed_pids: set[str] = set()
    if out_jsonl is not None:
        out_jsonl.parent.mkdir(parents=True, exist_ok=True)
        if resume and out_jsonl.is_file():
            existing_rows = _load_existing_jsonl(out_jsonl)
            completed_pids = {str(r.get("passage_id") or "") for r in existing_rows}
        elif not resume and out_jsonl.is_file():
            out_jsonl.unlink()

    pending = [p for p in eligible if str(p["passage_id"]) not in completed_pids]
    if not pending:
        return existing_rows

    drafts: list[dict[str, Any]] = list(existing_rows)

    def _append_jsonl(batch_valid: list[dict[str, Any]]) -> None:
        if out_jsonl is None or not batch_valid:
            return
        with out_jsonl.open("a", encoding="utf-8") as fh:
            for row in batch_valid:
                fh.write(json.dumps(row, ensure_ascii=False) + "\n")
            fh.flush()

    if mock:
        mock_valid: list[dict[str, Any]] = []
        for p in pending:
            pid = str(p["passage_id"])
            matched_themes = _match_ontology_themes(
                f"{p.get('chapter_path', '')} {p.get('original_text', '')}",
                themes or [],
            )
            raw_mock = {
                "category": "single_passage_explanation",
                "user_text": (
                    f"{p.get('chapter_path') or 'Bu bolum'} baglaminda zorluk yasadigimda "
                    "metin hangi hakikate dikkat cekiyor?"
                ),
                "detected_theme_codes": matched_themes,
                "claims": [
                    {
                        "claim_type": "situation_bridge",
                        "text": (
                            f"Verilen {pid} pasaji bu durumdaki bakis acisini yalnizca "
                            "kulliyat cercevesinde sabir ve tevekkul yonunden aciklar."
                        ),
                        "cited_passage_ids": [pid],
                        "contains_personal_verdict": False,
                    }
                ],
                "abstain": False,
            }
            validated, _ = normalize_and_validate_teacher_draft(
                raw_mock,
                passage=p,
                themes=themes,
                model_id=model_id,
                provider_name="colab_ultra_local_hf",
            )
            if validated is not None:
                mock_valid.append(validated)
        _append_jsonl(mock_valid)
        drafts.extend(mock_valid)
        return drafts

    try:
        import torch  # type: ignore
        from transformers import (  # type: ignore
            AutoModelForCausalLM,
            AutoTokenizer,
            BitsAndBytesConfig,
        )
    except ImportError as exc:
        raise SystemExit(
            "Local Colab GPU teacher requires `torch`, `transformers`, and `bitsandbytes`. "
            "Run inside Colab Ultra GPU or pass --mock for dry-run."
        ) from exc

    use_bf16 = torch.cuda.is_available() and torch.cuda.is_bf16_supported()
    compute_dtype = torch.bfloat16 if use_bf16 else torch.float16
    tokenizer = AutoTokenizer.from_pretrained(model_id, use_fast=True)
    if tokenizer.pad_token is None:
        tokenizer.pad_token = tokenizer.eos_token
    tokenizer.padding_side = "left"

    if torch.cuda.is_available():
        bnb = BitsAndBytesConfig(
            load_in_4bit=True,
            bnb_4bit_quant_type="nf4",
            bnb_4bit_use_double_quant=True,
            bnb_4bit_compute_dtype=compute_dtype,
        )
        model = AutoModelForCausalLM.from_pretrained(
            model_id,
            quantization_config=bnb,
            device_map="auto",
            torch_dtype=compute_dtype,
        )
    else:
        model = AutoModelForCausalLM.from_pretrained(model_id, device_map="auto")
    model.eval()

    eff_batch = max(1, int(batch_size))
    dropped_reasons: dict[str, int] = defaultdict(int)
    processed = 0
    t_start = time.monotonic()

    for start in range(0, len(pending), eff_batch):
        chunk = pending[start : start + eff_batch]
        prompts = [
            _apply_chat_template_no_think(
                tokenizer,
                [
                    {
                        "role": "system",
                        "content": _select_teacher_system_prompt(detect_passage_lang(p)),
                    },
                    {
                        "role": "user",
                        "content": _build_teacher_user_prompt(
                            p, themes, lang_code=detect_passage_lang(p)
                        ),
                    },
                ],
            )
            for p in chunk
        ]
        inputs = tokenizer(
            prompts,
            return_tensors="pt",
            padding=True,
            truncation=True,
            max_length=1600,
        ).to(model.device)
        prompt_width = inputs["input_ids"].shape[1]

        with torch.no_grad():
            outputs = model.generate(
                **inputs,
                max_new_tokens=max_new_tokens,
                do_sample=False,
                pad_token_id=tokenizer.pad_token_id,
            )

        batch_valid: list[dict[str, Any]] = []
        for idx, p in enumerate(chunk):
            gen_ids = outputs[idx][prompt_width:]
            generated = tokenizer.decode(gen_ids, skip_special_tokens=True).strip()
            validated, reason = normalize_and_validate_teacher_draft(
                generated,
                passage=p,
                themes=themes,
                model_id=model_id,
                provider_name="colab_ultra_local_hf",
            )
            if validated is not None:
                batch_valid.append(validated)
            else:
                dropped_reasons[reason] += 1

        _append_jsonl(batch_valid)
        drafts.extend(batch_valid)
        processed += len(chunk)
        elapsed = max(0.001, time.monotonic() - t_start)
        eta_min = ((len(pending) - processed) / (processed / elapsed)) / 60.0
        print(
            f"[teacher] processed={processed}/{len(pending)} "
            f"total_valid={len(drafts)} dropped={sum(dropped_reasons.values())} "
            f"eta_min={eta_min:.1f}",
            flush=True,
        )

    if dropped_reasons:
        print(f"[teacher] drop_breakdown={dict(dropped_reasons)}", flush=True)
    return drafts


def main() -> None:
    parser = argparse.ArgumentParser(
        description="$0 API local Colab Ultra teacher draft generator (with blind expert review output)."
    )
    parser.add_argument("--corpus-json", required=True, help="Bundle .json/.json.gz or corpus_pool .json/.json.gz")
    parser.add_argument("--out-blind-json", default=None)
    parser.add_argument("--out-jsonl", default=None, help="Resumable JSONL path for validated drafts")
    parser.add_argument("--ontology-json", default=None)
    parser.add_argument("--model-id", default=DEFAULT_COLAB_TEACHER_MODEL)
    parser.add_argument("--limit", type=int, default=50)
    parser.add_argument("--batch-size", type=int, default=8)
    parser.add_argument("--max-new-tokens", type=int, default=384)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--langs", default=None, help="Optional comma-separated filter e.g. tr,ar,en")
    parser.add_argument("--only-works", default=None, help="Optional comma-separated WORK-... filter")
    parser.add_argument(
        "--exclude-jsonl",
        action="append",
        default=[],
        help="Repeatable JSONL file(s) of already-covered passage_ids to skip",
    )
    parser.add_argument("--resume", action="store_true")
    parser.add_argument("--allow-dev-training", action="store_true")
    parser.add_argument("--mock", action="store_true")
    args = parser.parse_args()

    if not args.out_blind_json and not args.out_jsonl:
        parser.error("Provide at least one of --out-blind-json or --out-jsonl")

    raw = load_json_maybe_gz(Path(args.corpus_json))
    themes: list[dict[str, Any]] = []
    if args.ontology_json and Path(args.ontology_json).is_file():
        themes = json.loads(Path(args.ontology_json).read_text(encoding="utf-8"))

    rights_by_ed = {
        r["edition_id"]: r
        for r in (raw.get("rights", []) if isinstance(raw, dict) else [])
    }
    passages_raw = raw["passages"] if isinstance(raw, dict) else raw

    lang_filter = (
        {s.strip().lower() for s in args.langs.split(",") if s.strip()}
        if args.langs
        else None
    )
    work_filter = (
        {s.strip() for s in args.only_works.split(",") if s.strip()}
        if args.only_works
        else None
    )
    excluded_pids: set[str] = set()
    for ex_path in args.exclude_jsonl or []:
        for row in _load_existing_jsonl(Path(ex_path)):
            pid = str(row.get("passage_id") or "").strip()
            if pid:
                excluded_pids.add(pid)

    enriched: list[dict[str, Any]] = []
    for p in passages_raw:
        pid = str(p.get("passage_id") or "").strip()
        if pid in excluded_pids:
            continue
        lc = detect_passage_lang(p)
        if lang_filter is not None and lc not in lang_filter:
            continue
        if work_filter is not None and str(p.get("work_id") or "") not in work_filter:
            continue
        if "allow_model_training" in p:
            allowed = bool(p["allow_model_training"])
        elif rights_by_ed:
            allowed = bool(
                rights_by_ed.get(p.get("edition_id", ""), {}).get(
                    "allow_model_training", False
                )
            )
        else:
            allowed = bool(args.allow_dev_training)
        if allowed:
            enriched.append({**p, "lang_code": lc, "allow_model_training": True})

    selected = select_stratified_passages(enriched, limit=args.limit, seed=args.seed)

    cfg = build_zero_api_colab_teacher_config(args.model_id)
    assert_teacher_compliance_and_budget(
        config=cfg, num_passages=len(selected), max_budget_usd=0.0
    )

    out_jsonl_path = Path(args.out_jsonl) if args.out_jsonl else None
    drafts = generate_drafts_local_hf(
        passages=selected,
        model_id=args.model_id,
        themes=themes,
        max_new_tokens=args.max_new_tokens,
        batch_size=args.batch_size,
        out_jsonl=out_jsonl_path,
        resume=args.resume,
        mock=args.mock,
    )

    out_blind_str: str | None = None
    if args.out_blind_json:
        blind_rows, _ = anonymize_for_blind_review({args.model_id: drafts})
        out_path = Path(args.out_blind_json)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(
            json.dumps(blind_rows, ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
        out_blind_str = str(out_path)

    print(
        json.dumps(
            {
                "status": "ok",
                "backend": "colab_ultra_local_hf",
                "model_id": args.model_id,
                "api_cost_usd": 0.0,
                "selected_passages": len(selected),
                "draft_count": len(drafts),
                "out_jsonl": str(out_jsonl_path) if out_jsonl_path else None,
                "out_blind_json": out_blind_str,
            },
            indent=2,
            ensure_ascii=False,
        )
    )


if __name__ == "__main__":
    main()
