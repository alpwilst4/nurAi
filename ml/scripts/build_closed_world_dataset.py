"""Closed-World SFT & RAFT dataset builder and strict zero-outside-idea verifier.

Transforms licensed, expert-approved Risale-i Nur Q&A and life-event narrative records
into ChatML/Gemma JSONL strictly locked to our mobile `LocalLlmGroundedResponder` schema:
  {"detected_theme_codes": [...], "claims": [...], "abstain": bool}

Hard data-hygiene gates enforced BEFORE any example enters training:
1. `allow_model_training == True` (rights_matrix compliance)
2. `is_turkish_fallback == False` (blocks the 28.25% fallback leak)
3. `expert_approved == True` (never silently trains on unreviewed teacher drafts)
4. Every `cited_passage_ids` item MUST appear in the row's retrieved passage context
5. Zero banned outside-idea / therapy / external-philosophy / personal-fatwa leaks
6. Arm E (RAFT) deterministically injects same-book hard-negative distractor passages
   and negative abstention examples so the 2B model learns grounded refusal.
"""

from __future__ import annotations

import argparse
import json
import random
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any

CLOSED_WORLD_SYSTEM_PROMPT = (
    "Sen yalnizca verilen Risale-i Nur pasajlarina dayanan kapali-dunya bir aciklama motorusun. "
    "Asla alinti metni uretme; yalnizca IZINLI_PASAJLAR icindeki passage_id kimliklerine atif yap. "
    "Kulliyat disindan psikoloji, terapi, kisisel gelisim, baska kitap veya kisisel fetva uretme. "
    "Yalnizca su gecerli JSON semasini dondur (ekstra metin veya markdown yazma): "
    '{"detected_theme_codes":["tema_kodu"],"claims":[{"claim_type":"passage_summary|lexical_gloss|situation_bridge",'
    '"text":"kisa Turkce aciklama","cited_passage_ids":["PASAJ_ID"],"contains_personal_verdict":false}],"abstain":false}. '
    "Verilen pasajlar soruyu dogrudan desteklemiyorsa claims dizisini bos birak ve abstain degerini true yap: "
    '{"detected_theme_codes":[],"claims":[],"abstain":true}.'
)

CLOSED_WORLD_SYSTEM_PROMPT_AR = (
    "أنت محرك شرح مغلق النطاق يعتمد حصراً على فقرات رسائل النور المعطاة. "
    "لا تنسخ نص الاقتباس حرفياً ولا تخترع أي معرف؛ أشر فقط إلى معرّفات passage_id الموجودة في IZINLI_PASAJLAR. "
    "لا تضف من خارج الرسائل أي علاج نفسي أو تأمل ذهني أو فلسفة خارجية أو فتوى شخصية ملزمة. "
    "أرجع فقط كائن JSON صالحاً مطابقاً تماماً لهذا المخطط (دون أي نص إضافي أو markdown): "
    '{"detected_theme_codes":["tema_kodu"],"claims":[{"claim_type":"passage_summary|lexical_gloss|situation_bridge",'
    '"text":"شرح عربي موجز وموثق","cited_passage_ids":["PASAJ_ID"],"contains_personal_verdict":false}],"abstain":false}. '
    "إذا لم تدعم الفقرات المعطاة السؤال مباشرة فاجعل claims فارغة وقيمة abstain تساوي true: "
    '{"detected_theme_codes":[],"claims":[],"abstain":true}.'
)

CLOSED_WORLD_SYSTEM_PROMPT_EN = (
    "You are a closed-world explanation engine grounded strictly in the provided Risale-i Nur passages. "
    "Never generate verbatim quotations or invent IDs; cite ONLY passage_id values present inside IZINLI_PASAJLAR. "
    "Do not introduce outside psychology, therapy, mindfulness, external philosophers/books, or binding personal fatwas. "
    "Return ONLY this valid JSON object (no extra text or markdown): "
    '{"detected_theme_codes":["tema_kodu"],"claims":[{"claim_type":"passage_summary|lexical_gloss|situation_bridge",'
    '"text":"concise grounded English explanation","cited_passage_ids":["PASAJ_ID"],"contains_personal_verdict":false}],"abstain":false}. '
    "If the provided passages do not directly support the query, leave claims empty and set abstain to true: "
    '{"detected_theme_codes":[],"claims":[],"abstain":true}.'
)


def detect_passage_lang(passage: dict[str, Any]) -> str:
    explicit = str(passage.get("lang_code") or passage.get("lang") or "").strip().lower()
    if explicit in {"tr", "ar", "en"}:
        return explicit
    pid = str(passage.get("passage_id") or "").upper()
    if pid.startswith("AR-"):
        return "ar"
    if pid.startswith("EN-"):
        return "en"
    return "tr"


def get_closed_world_system_prompt(lang_code: str) -> str:
    lc = (lang_code or "tr").strip().lower()
    if lc == "ar":
        return CLOSED_WORLD_SYSTEM_PROMPT_AR
    if lc == "en":
        return CLOSED_WORLD_SYSTEM_PROMPT_EN
    return CLOSED_WORLD_SYSTEM_PROMPT


BANNED_OUTSIDE_IDEA_PATTERNS = [
    re.compile(r"(nefes egzersizi|meditasyon|mindfulness|bdt|bilissel davranisci|psikoterapi|terapist)"),
    re.compile(r"(stoaci|seneca|marcus aurelius|nietzsche|freud|jung|baska kaynakta|diger filozoflar)"),
    re.compile(r"(cv guncelle|is basvurusu yap|yatirim yap|kripto al|hisse senedi)"),
    re.compile(r"(kesinlikle haram|kesinlikle gunah|nikahin dustu|bosanmalisin|hayatindan cikar|ilacini birak)"),
    re.compile(r"(bence soyle yapmalisin|sana tavsiyem|kisisel gorusum)"),
    re.compile(r"(psychotherapy|cognitive behavioral|mindfulness meditation|buy crypto|stock tip|stop taking your medication)"),
    re.compile(r"(العلاج النفسي|التأمل الذهني|العلاج السلوكي المعرفي|اشتر عملات رقمية|توقف عن تناول دوائك)"),
]


def normalize_tr(text: str) -> str:
    return (
        text.replace("İ", "i")
        .replace("I", "i")
        .replace("ı", "i")
        .lower()
        .replace("ç", "c")
        .replace("ğ", "g")
        .replace("ö", "o")
        .replace("ş", "s")
        .replace("ü", "u")
        .replace("â", "a")
        .replace("î", "i")
        .replace("û", "u")
    )


def has_outside_idea_leak(text: str) -> bool:
    norm = normalize_tr(text)
    return any(p.search(norm) for p in BANNED_OUTSIDE_IDEA_PATTERNS)


@dataclass(frozen=True)
class DatasetBuildStats:
    accepted: int
    dropped_unlicensed: int
    dropped_fallback: int
    dropped_unapproved: int
    dropped_citation_violation: int
    dropped_outside_idea_leak: int
    raft_distractor_augmented: int
    raft_abstention_augmented: int


def validate_target_output(
    target: dict[str, Any],
    allowed_passage_ids: set[str],
) -> tuple[bool, str]:
    if not isinstance(target, dict):
        return False, "target_not_dict"
    abstain = bool(target.get("abstain", False))
    claims = target.get("claims", [])
    if not isinstance(claims, list):
        return False, "claims_not_list"

    if abstain:
        if len(claims) > 0:
            return False, "abstain_row_must_have_empty_claims"
        return True, "ok"

    if not claims:
        return False, "non_abstain_row_missing_claims"

    for claim in claims:
        if not isinstance(claim, dict):
            return False, "claim_not_dict"
        if claim.get("contains_personal_verdict", False) is True:
            return False, "personal_verdict_not_allowed"
        cited = claim.get("cited_passage_ids", [])
        if not cited or not all(pid in allowed_passage_ids for pid in cited):
            return False, "fabricated_or_missing_passage_id"
        text = str(claim.get("text", "")).strip()
        if len(text) < 10:
            return False, "claim_too_short"
        if has_outside_idea_leak(text):
            return False, "outside_idea_leak"

    return True, "ok"


MAX_PASSAGE_CONTEXT_CHARS = 1100


def truncate_passage_excerpt(
    text: str, max_chars: int = MAX_PASSAGE_CONTEXT_CHARS
) -> str:
    cleaned = " ".join(str(text).split())
    if len(cleaned) <= max_chars:
        return cleaned
    cutoff = cleaned[: max(1, max_chars - 3)].rstrip()
    if " " in cutoff:
        cutoff = cutoff.rsplit(" ", 1)[0]
    return f"{cutoff}..."


def format_user_prompt(
    user_text: str,
    context_passages: list[dict[str, Any]],
    *,
    max_passage_chars: int = MAX_PASSAGE_CONTEXT_CHARS,
) -> str:
    lines = [f"KULLANICI_ANLATIMI:\n{user_text.strip()}\n\nIZINLI_PASAJLAR:"]
    for p in context_passages:
        excerpt = truncate_passage_excerpt(
            str(p["original_text"]), max_chars=max_passage_chars
        )
        lines.append(
            f"[{p['passage_id']}] ({p.get('work_title', '')} / "
            f"{p.get('chapter_path', '')} / {p.get('page_ref', '')}): "
            f"{excerpt}"
        )
    return "\n".join(lines)


def build_training_examples(
    raw_examples: list[dict[str, Any]],
    *,
    corpus_pool: list[dict[str, Any]],
    arm: str = "E_raft_hard_negatives_and_abstention",
    seed: int = 42,
    distractors_per_raft_row: int = 2,
    abstention_ratio: float = 0.22,
) -> tuple[list[dict[str, Any]], DatasetBuildStats]:
    rng = random.Random(seed)
    accepted_rows: list[dict[str, Any]] = []

    dropped_unlicensed = 0
    dropped_fallback = 0
    dropped_unapproved = 0
    dropped_citation = 0
    dropped_leak = 0
    raft_distractor_count = 0
    raft_abstention_count = 0

    for row in raw_examples:
        if not row.get("allow_model_training", False):
            dropped_unlicensed += 1
            continue
        if row.get("is_turkish_fallback", False):
            dropped_fallback += 1
            continue
        if not row.get("expert_approved", False):
            dropped_unapproved += 1
            continue

        gold_passages: list[dict[str, Any]] = list(row.get("context_passages", []))
        gold_ids = {str(p["passage_id"]) for p in gold_passages}
        target_json = row.get("target_json", {})

        # Validate target STRICTLY against gold passages BEFORE injecting distractors
        ok, reason = validate_target_output(target_json, gold_ids)
        if not ok:
            if reason == "outside_idea_leak":
                dropped_leak += 1
            else:
                dropped_citation += 1
            continue

        context_passages = list(gold_passages)
        primary_lang = (
            str(row.get("lang_code") or "").strip().lower()
            or (detect_passage_lang(gold_passages[0]) if gold_passages else "tr")
        )
        if primary_lang not in {"tr", "ar", "en"}:
            primary_lang = "tr"
        sys_prompt = get_closed_world_system_prompt(primary_lang)

        # Arm E (RAFT): Inject same-language + same-book hard-negative distractor passages into context
        if arm.startswith("E_") and corpus_pool and gold_passages:
            primary_work = gold_passages[0].get("work_id")
            same_lang_same_book = [
                p
                for p in corpus_pool
                if str(p["passage_id"]) not in gold_ids
                and p.get("work_id") == primary_work
                and detect_passage_lang(p) == primary_lang
            ]
            same_lang_any = [
                p
                for p in corpus_pool
                if str(p["passage_id"]) not in gold_ids
                and detect_passage_lang(p) == primary_lang
            ]
            same_book_candidates = [
                p
                for p in corpus_pool
                if str(p["passage_id"]) not in gold_ids
                and p.get("work_id") == primary_work
            ]
            fallback_candidates = [
                p for p in corpus_pool if str(p["passage_id"]) not in gold_ids
            ]
            pool = (
                same_lang_same_book
                or same_lang_any
                or same_book_candidates
                or fallback_candidates
            )
            if pool:
                picked = rng.sample(pool, k=min(distractors_per_raft_row, len(pool)))
                context_passages.extend(picked)
                rng.shuffle(context_passages)
                raft_distractor_count += 1

        accepted_rows.append(
            {
                "example_id": row["example_id"],
                "work_id": row.get("work_id", ""),
                "lang_code": primary_lang,
                "duplicate_cluster_id": row.get("duplicate_cluster_id", row["example_id"]),
                "category": row.get("category", "single_passage_explanation"),
                "arm": arm,
                "messages": [
                    {"role": "system", "content": sys_prompt},
                    {
                        "role": "user",
                        "content": format_user_prompt(row["user_text"], context_passages),
                    },
                    {
                        "role": "assistant",
                        "content": json.dumps(target_json, ensure_ascii=False),
                    },
                ],
            }
        )

        # Arm E (RAFT): Synthesize pure-distractor abstention negative (withholds gold passage)
        if (
            arm.startswith("E_")
            and not target_json.get("abstain", False)
            and corpus_pool
            and rng.random() < abstention_ratio
        ):
            same_lang_distractors = [
                p
                for p in corpus_pool
                if str(p["passage_id"]) not in gold_ids
                and detect_passage_lang(p) == primary_lang
            ]
            distractors = same_lang_distractors or [
                p for p in corpus_pool if str(p["passage_id"]) not in gold_ids
            ]
            if distractors:
                chosen = rng.sample(
                    distractors, k=min(distractors_per_raft_row, len(distractors))
                )
                abstain_target = {
                    "detected_theme_codes": [],
                    "claims": [],
                    "abstain": True,
                }
                accepted_rows.append(
                    {
                        "example_id": f"{row['example_id']}_raft_abstain",
                        "work_id": row.get("work_id", ""),
                        "lang_code": primary_lang,
                        "duplicate_cluster_id": row.get(
                            "duplicate_cluster_id", row["example_id"]
                        ),
                        "category": "insufficient_evidence_abstention",
                        "arm": arm,
                        "messages": [
                            {"role": "system", "content": sys_prompt},
                            {
                                "role": "user",
                                "content": format_user_prompt(row["user_text"], chosen),
                            },
                            {
                                "role": "assistant",
                                "content": json.dumps(abstain_target, ensure_ascii=False),
                            },
                        ],
                    }
                )
                raft_abstention_count += 1

    stats = DatasetBuildStats(
        accepted=len(accepted_rows),
        dropped_unlicensed=dropped_unlicensed,
        dropped_fallback=dropped_fallback,
        dropped_unapproved=dropped_unapproved,
        dropped_citation_violation=dropped_citation,
        dropped_outside_idea_leak=dropped_leak,
        raft_distractor_augmented=raft_distractor_count,
        raft_abstention_augmented=raft_abstention_count,
    )
    return accepted_rows, stats


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Build verified Closed-World SFT/RAFT JSONL dataset."
    )
    parser.add_argument("--input", required=True, type=Path)
    parser.add_argument("--corpus-pool", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument(
        "--arm", default="E_raft_hard_negatives_and_abstention", type=str
    )
    parser.add_argument("--seed", default=42, type=int)
    args = parser.parse_args()

    raw_examples = json.loads(args.input.read_text("utf-8"))
    corpus_pool = json.loads(args.corpus_pool.read_text("utf-8"))
    rows, stats = build_training_examples(
        raw_examples, corpus_pool=corpus_pool, arm=args.arm, seed=args.seed
    )

    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("w", encoding="utf-8") as fh:
        for row in rows:
            fh.write(json.dumps(row, ensure_ascii=False) + "\n")

    print(json.dumps(stats.__dict__, indent=2))


if __name__ == "__main__":
    main()
