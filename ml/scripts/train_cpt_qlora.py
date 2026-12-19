#!/usr/bin/env python3
"""Resumable Stage-1 Continued Pre-Training (CPT) QLoRA trainer for Colab A100.

Adapts the base model (default `Qwen/Qwen2.5-3B-Instruct`) on the full deduplicated
multilingual Risale-i Nur + Arabic originals + Evrad + Ta'likat + EN corpus with
4-bit NF4 + BF16 LoRA (`r=32, alpha=64`) and sequence packing.

Supports `.jsonl` and `.jsonl.gz` transparently, writes `cpt_run_manifest.json`
with Colab CU budget estimate, and runs `--dry-run` with zero CUDA imports.
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import inspect
import json
import math
from pathlib import Path
from typing import Any


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for block in iter(lambda: fh.read(65536), b""):
            h.update(block)
    return h.hexdigest()


def count_jsonl_lines_and_chars(path: Path) -> tuple[int, int]:
    opener = gzip.open if path.suffix == ".gz" else open
    rows = 0
    total_chars = 0
    with opener(path, "rt", encoding="utf-8") as fh:
        for raw_line in fh:
            line = raw_line.strip()
            if not line:
                continue
            rows += 1
            try:
                obj = json.loads(line)
                total_chars += len(str(obj.get("text") or ""))
            except json.JSONDecodeError:
                total_chars += len(line)
    return rows, total_chars


def find_latest_checkpoint(output_dir: Path) -> Path | None:
    if not output_dir.exists():
        return None
    candidates: list[tuple[int, Path]] = []
    for p in output_dir.iterdir():
        if p.is_dir() and p.name.startswith("checkpoint-"):
            try:
                step = int(p.name.split("-", 1)[1])
                candidates.append((step, p))
            except ValueError:
                continue
    if not candidates:
        return None
    candidates.sort(key=lambda item: item[0])
    return candidates[-1][1]


def forecast_cpt_budget(
    *,
    total_chars: int,
    epochs: int,
    chars_per_token: float = 3.5,
    tokens_per_sec: float = 5500.0,
    cu_per_hour: float = 10.0,
    overhead_pct: float = 15.0,
) -> dict[str, float]:
    total_tokens = (total_chars / max(chars_per_token, 1.0)) * epochs
    hours = (total_tokens / max(tokens_per_sec, 1.0)) * (1.0 + overhead_pct / 100.0) / 3600.0
    estimated_cu = hours * cu_per_hour
    return {
        "total_tokens": round(total_tokens, 0),
        "estimated_hours": round(hours, 2),
        "estimated_colab_cu": round(estimated_cu, 1),
    }


def run_cpt_training(args: argparse.Namespace) -> dict[str, Any]:
    train_count, train_chars = count_jsonl_lines_and_chars(args.train_jsonl)
    val_count, val_chars = count_jsonl_lines_and_chars(args.val_jsonl)
    train_sha = sha256_file(args.train_jsonl)
    val_sha = sha256_file(args.val_jsonl)

    budget = forecast_cpt_budget(
        total_chars=train_chars,
        epochs=args.epochs,
        tokens_per_sec=args.est_tok_per_sec,
        cu_per_hour=args.cu_per_hour,
    )
    effective_batch_size = max(1, args.micro_batch * args.grad_accum)
    est_packed_examples = max(
        1,
        math.ceil((budget["total_tokens"] / max(1, args.epochs)) / max(1, args.max_seq_len)),
    )
    est_total_steps = max(
        1, math.ceil(est_packed_examples / effective_batch_size) * args.epochs
    )
    latest_ckpt = find_latest_checkpoint(args.output_dir) if args.resume else None

    manifest = {
        "stage": "cpt_qlora",
        "base_model_id": args.base_model,
        "seed": args.seed,
        "learning_rate": args.lr,
        "epochs": args.epochs,
        "max_seq_len": args.max_seq_len,
        "micro_batch_size": args.micro_batch,
        "gradient_accumulation_steps": args.grad_accum,
        "effective_batch_size": effective_batch_size,
        "estimated_packed_examples": est_packed_examples,
        "estimated_total_steps": est_total_steps,
        "lora_r": args.lora_r,
        "lora_alpha": args.lora_alpha,
        "lora_dropout": args.lora_dropout,
        "warmup_ratio": args.warmup_ratio,
        "packing": True,
        "assistant_only_loss": False,
        "save_steps": args.save_steps,
        "eval_steps": args.eval_steps,
        "train_examples": train_count,
        "val_examples": val_count,
        "train_chars": train_chars,
        "val_chars": val_chars,
        "train_jsonl_sha256": train_sha,
        "val_jsonl_sha256": val_sha,
        "resuming_from": str(latest_ckpt) if latest_ckpt else None,
        "colab_budget_forecast": budget,
    }

    args.output_dir.mkdir(parents=True, exist_ok=True)
    (args.output_dir / "cpt_run_manifest.json").write_text(
        json.dumps(manifest, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )

    if args.dry_run:
        return {"mode": "dry_run", **manifest}

    # Heavy GPU imports loaded lazily only during live CUDA training
    import torch  # type: ignore[import-not-found]
    from datasets import load_dataset  # type: ignore[import-not-found]
    from peft import LoraConfig, prepare_model_for_kbit_training  # type: ignore[import-not-found]
    from transformers import (  # type: ignore[import-not-found]
        AutoModelForCausalLM,
        AutoTokenizer,
        BitsAndBytesConfig,
    )
    from trl import SFTConfig, SFTTrainer  # type: ignore[import-not-found]

    use_bf16 = torch.cuda.is_available() and torch.cuda.is_bf16_supported()
    compute_dtype = torch.bfloat16 if use_bf16 else torch.float16

    bnb_config = BitsAndBytesConfig(
        load_in_4bit=True,
        bnb_4bit_quant_type="nf4",
        bnb_4bit_use_double_quant=True,
        bnb_4bit_compute_dtype=compute_dtype,
    )

    tokenizer = AutoTokenizer.from_pretrained(args.base_model, use_fast=True)
    if tokenizer.pad_token is None:
        tokenizer.pad_token = tokenizer.eos_token

    model = AutoModelForCausalLM.from_pretrained(
        args.base_model,
        quantization_config=bnb_config,
        device_map="auto",
        torch_dtype=compute_dtype,
    )
    model = prepare_model_for_kbit_training(model)

    lora_config = LoraConfig(
        r=args.lora_r,
        lora_alpha=args.lora_alpha,
        lora_dropout=args.lora_dropout,
        bias="none",
        task_type="CAUSAL_LM",
        target_modules=[
            "q_proj",
            "k_proj",
            "v_proj",
            "o_proj",
            "gate_proj",
            "up_proj",
            "down_proj",
        ],
    )

    dataset = load_dataset(
        "json",
        data_files={"train": str(args.train_jsonl), "validation": str(args.val_jsonl)},
    )

    sft_params = inspect.signature(SFTConfig.__init__).parameters
    can_load_best = (
        val_count > 0
        and args.save_steps == args.eval_steps
        and args.eval_steps <= est_total_steps
    )
    raw_sft_kwargs: dict[str, Any] = {
        "output_dir": str(args.output_dir),
        "num_train_epochs": args.epochs,
        "per_device_train_batch_size": args.micro_batch,
        "per_device_eval_batch_size": args.micro_batch,
        "gradient_accumulation_steps": args.grad_accum,
        "learning_rate": args.lr,
        "warmup_ratio": args.warmup_ratio,
        "lr_scheduler_type": "cosine",
        "max_length": args.max_seq_len,
        "max_seq_length": args.max_seq_len,
        "dataset_text_field": "text",
        "packing": True,
        "assistant_only_loss": False,
        "bf16": use_bf16,
        "fp16": not use_bf16,
        "gradient_checkpointing": True,
        "save_strategy": "steps",
        "save_steps": args.save_steps,
        "eval_strategy": "steps" if val_count > 0 else "no",
        "evaluation_strategy": "steps" if val_count > 0 else "no",
        "eval_steps": args.eval_steps,
        "load_best_model_at_end": can_load_best,
        "save_total_limit": 3,
        "logging_steps": max(1, min(10, args.eval_steps)),
        "seed": args.seed,
        "report_to": "none",
    }
    if can_load_best:
        raw_sft_kwargs["metric_for_best_model"] = "eval_loss"
        raw_sft_kwargs["greater_is_better"] = False

    filtered_sft_kwargs = {
        k: v for k, v in raw_sft_kwargs.items() if k in sft_params
    }
    sft_args = SFTConfig(**filtered_sft_kwargs)

    trainer_params = inspect.signature(SFTTrainer.__init__).parameters
    trainer_kwargs: dict[str, Any] = {
        "model": model,
        "args": sft_args,
        "train_dataset": dataset["train"],
        "eval_dataset": dataset["validation"] if val_count > 0 else None,
        "processing_class": tokenizer,
        "peft_config": lora_config,
    }
    if "dataset_text_field" in trainer_params and "dataset_text_field" not in sft_params:
        trainer_kwargs["dataset_text_field"] = "text"
    if "packing" in trainer_params and "packing" not in sft_params:
        trainer_kwargs["packing"] = True
    if "max_seq_length" in trainer_params and "max_seq_length" not in sft_params:
        trainer_kwargs["max_seq_length"] = args.max_seq_len

    trainer = SFTTrainer(**trainer_kwargs)
    train_result = trainer.train(
        resume_from_checkpoint=str(latest_ckpt) if latest_ckpt else None
    )

    final_adapter_dir = args.output_dir / "final_cpt_adapter"
    trainer.save_model(str(final_adapter_dir))
    tokenizer.save_pretrained(str(final_adapter_dir))

    metrics = dict(train_result.metrics)
    (args.output_dir / "cpt_train_metrics.json").write_text(
        json.dumps(metrics, indent=2) + "\n", encoding="utf-8"
    )
    return {
        "mode": "trained",
        "adapter_dir": str(final_adapter_dir),
        "metrics": metrics,
    }


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Resumable Stage-1 CPT QLoRA trainer for Risale-i Nur AI."
    )
    parser.add_argument("--base-model", default="Qwen/Qwen2.5-3B-Instruct")
    parser.add_argument("--train-jsonl", required=True, type=Path)
    parser.add_argument("--val-jsonl", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument("--lr", type=float, default=5e-5)
    parser.add_argument("--epochs", type=int, default=1)
    parser.add_argument("--max-seq-len", type=int, default=2048)
    parser.add_argument("--micro-batch", type=int, default=4)
    parser.add_argument("--grad-accum", type=int, default=8)
    parser.add_argument("--lora-r", type=int, default=32)
    parser.add_argument("--lora-alpha", type=int, default=64)
    parser.add_argument("--lora-dropout", type=float, default=0.05)
    parser.add_argument("--warmup-ratio", type=float, default=0.05)
    parser.add_argument("--save-steps", type=int, default=25)
    parser.add_argument("--eval-steps", type=int, default=25)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--resume", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--est-tok-per-sec", type=float, default=5500.0)
    parser.add_argument("--cu-per-hour", type=float, default=10.0)
    args = parser.parse_args()

    result = run_cpt_training(args)
    print(json.dumps(result, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
