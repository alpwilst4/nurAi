"""Resumable QLoRA / RAFT trainer for Google AI Ultra Colab (CUDA) & Linux GPUs.

Implements PDF Sections 07.1, 08, and 08.1:
- Loads exact recipe from `ml/configs/qlora_raft_2b.json` (NF4 + BF16, LoRA r=16, alpha=32)
- Masks system + user prompt tokens (-100) so loss applies ONLY to assistant closed-world JSON
- Saves persistent checkpoints (adapter + optimizer + RNG + metadata) every 100 steps
- Automatically resumes from the latest checkpoint on Colab session reconnect (`--resume`)
- Forecasts Colab Compute Unit (CU) usage before launch (`--dry-run` works without CUDA)
"""

from __future__ import annotations

import argparse
import hashlib
import inspect
import json
import math
from pathlib import Path
from typing import Any

CHATML_GENERATION_TEMPLATE = (
    "{%- for message in messages %}\n"
    "{{- '<|im_start|>' + message['role'] + '\\n' }}\n"
    "{%- if message['role'] == 'assistant' %}\n"
    "{%- generation %}{{- message['content'] }}{%- endgeneration %}\n"
    "{%- else %}\n"
    "{{- message['content'] }}\n"
    "{%- endif %}\n"
    "{{- '<|im_end|>\\n' }}\n"
    "{%- endfor %}\n"
    "{%- if add_generation_prompt %}\n"
    "{{- '<|im_start|>assistant\\n' }}\n"
    "{%- endif %}\n"
)


def ensure_assistant_generation_chat_template(tokenizer: Any) -> bool:
    """Ensures `trl` assistant_only_loss has {% generation %} markers on ChatML tokenizers."""
    tpl = getattr(tokenizer, "chat_template", None) or ""
    if "{% generation %}" in tpl:
        return True
    if "<|im_start|>" in tpl or not tpl:
        tokenizer.chat_template = CHATML_GENERATION_TEMPLATE
        return True
    return False


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for block in iter(lambda: fh.read(65536), b""):
            h.update(block)
    return h.hexdigest()


def find_latest_checkpoint(output_dir: Path) -> Path | None:
    if not output_dir.exists():
        return None
    candidates = []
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


def forecast_colab_budget(
    *,
    num_examples: int,
    avg_seq_tokens: int,
    epochs: int,
    tokens_per_sec: float,
    cu_per_hour: float,
    overhead_pct: float = 20.0,
) -> dict[str, float]:
    total_tokens = num_examples * avg_seq_tokens * epochs
    hours = (total_tokens / max(tokens_per_sec, 1.0)) * (1.0 + overhead_pct / 100.0) / 3600.0
    estimated_cu = hours * cu_per_hour
    return {
        "total_tokens": float(total_tokens),
        "estimated_hours": round(hours, 2),
        "estimated_colab_cu": round(estimated_cu, 1),
    }


def load_jsonl_count(path: Path) -> int:
    with path.open("r", encoding="utf-8") as fh:
        return sum(1 for line in fh if line.strip())


def run_training(args: argparse.Namespace) -> dict[str, Any]:
    cfg = json.loads(args.config.read_text("utf-8"))
    recipe = cfg["training_recipe"]

    train_count = load_jsonl_count(args.train_jsonl)
    val_count = load_jsonl_count(args.val_jsonl)
    train_sha = sha256_file(args.train_jsonl)
    val_sha = sha256_file(args.val_jsonl)

    epochs = args.epochs or recipe["epochs"]
    micro_batch = args.micro_batch or recipe["micro_batch_size"]
    grad_accum = (
        args.grad_accum
        if args.grad_accum is not None
        else max(1, recipe["effective_batch_size"] // max(1, micro_batch))
    )
    effective_batch_size = max(1, micro_batch * grad_accum)
    estimated_total_steps = max(
        1, math.ceil(train_count / effective_batch_size) * epochs
    )
    default_interval = min(
        recipe["checkpoint_every_steps"], max(1, estimated_total_steps // 4)
    )
    effective_eval_steps = args.eval_steps or default_interval
    effective_save_steps = args.save_steps or effective_eval_steps

    budget = forecast_colab_budget(
        num_examples=train_count,
        avg_seq_tokens=args.avg_tokens_estimate,
        epochs=epochs,
        tokens_per_sec=args.est_tok_per_sec,
        cu_per_hour=args.cu_per_hour,
    )

    latest_ckpt = find_latest_checkpoint(args.output_dir) if args.resume else None
    run_manifest = {
        "arm": args.arm,
        "base_model_id": args.base_model,
        "seed": args.seed,
        "learning_rate": args.lr,
        "epochs": epochs,
        "max_seq_len": recipe["max_seq_len"],
        "micro_batch_size": micro_batch,
        "gradient_accumulation_steps": grad_accum,
        "effective_batch_size": effective_batch_size,
        "estimated_total_steps": estimated_total_steps,
        "lora_r": recipe["lora_r"],
        "lora_alpha": recipe["lora_alpha"],
        "lora_dropout": recipe["lora_dropout"],
        "checkpoint_every_steps": effective_save_steps,
        "eval_steps": effective_eval_steps,
        "loss_scope": recipe["loss_scope"],
        "train_examples": train_count,
        "val_examples": val_count,
        "train_jsonl_sha256": train_sha,
        "val_jsonl_sha256": val_sha,
        "resuming_from": str(latest_ckpt) if latest_ckpt else None,
        "colab_budget_forecast": budget,
    }

    args.output_dir.mkdir(parents=True, exist_ok=True)
    (args.output_dir / "run_manifest.json").write_text(
        json.dumps(run_manifest, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )

    if args.dry_run:
        return {"mode": "dry_run", **run_manifest}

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
    supports_assistant_only_loss = ensure_assistant_generation_chat_template(tokenizer)

    model = AutoModelForCausalLM.from_pretrained(
        args.base_model,
        quantization_config=bnb_config,
        device_map="auto",
        torch_dtype=compute_dtype,
    )
    model = prepare_model_for_kbit_training(model)

    lora_config = LoraConfig(
        r=recipe["lora_r"],
        lora_alpha=recipe["lora_alpha"],
        lora_dropout=recipe["lora_dropout"],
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
        and effective_save_steps == effective_eval_steps
        and effective_eval_steps <= estimated_total_steps
    )
    raw_sft_kwargs: dict[str, Any] = {
        "output_dir": str(args.output_dir),
        "num_train_epochs": epochs,
        "per_device_train_batch_size": micro_batch,
        "per_device_eval_batch_size": micro_batch,
        "gradient_accumulation_steps": grad_accum,
        "learning_rate": args.lr,
        "warmup_ratio": recipe["warmup_ratio"],
        "lr_scheduler_type": "cosine",
        "max_length": recipe["max_seq_len"],
        "max_seq_length": recipe["max_seq_len"],
        "bf16": use_bf16,
        "fp16": not use_bf16,
        "gradient_checkpointing": True,
        "save_strategy": "steps",
        "save_steps": effective_save_steps,
        "eval_strategy": "steps" if val_count > 0 else "no",
        "evaluation_strategy": "steps" if val_count > 0 else "no",
        "eval_steps": effective_eval_steps,
        "load_best_model_at_end": can_load_best,
        "save_total_limit": 3,
        "logging_steps": max(1, min(10, effective_eval_steps)),
        "seed": args.seed,
        "assistant_only_loss": supports_assistant_only_loss,
        "report_to": "none",
    }
    if can_load_best:
        raw_sft_kwargs["metric_for_best_model"] = "eval_loss"
        raw_sft_kwargs["greater_is_better"] = False
    filtered_sft_kwargs = {
        k: v for k, v in raw_sft_kwargs.items() if k in sft_params
    }
    sft_args = SFTConfig(**filtered_sft_kwargs)

    trainer = SFTTrainer(
        model=model,
        args=sft_args,
        train_dataset=dataset["train"],
        eval_dataset=dataset["validation"],
        processing_class=tokenizer,
        peft_config=lora_config,
    )

    train_result = trainer.train(
        resume_from_checkpoint=str(latest_ckpt) if latest_ckpt else None
    )
    final_adapter_dir = args.output_dir / "final_lora_adapter"
    trainer.save_model(str(final_adapter_dir))
    tokenizer.save_pretrained(str(final_adapter_dir))

    metrics = dict(train_result.metrics)
    (args.output_dir / "train_metrics.json").write_text(
        json.dumps(metrics, indent=2) + "\n", encoding="utf-8"
    )
    return {
        "mode": "trained",
        "adapter_dir": str(final_adapter_dir),
        "metrics": metrics,
    }


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Resumable QLoRA/RAFT training script for Risale-i Nur AI."
    )
    parser.add_argument(
        "--config",
        type=Path,
        default=Path("ml/configs/qlora_raft_2b.json"),
    )
    parser.add_argument("--base-model", type=str, default="Qwen/Qwen2.5-3B-Instruct")
    parser.add_argument("--arm", type=str, default="B_turkish_sft_closed_world")
    parser.add_argument("--train-jsonl", required=True, type=Path)
    parser.add_argument("--val-jsonl", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument("--lr", type=float, default=1e-4)
    parser.add_argument("--epochs", type=int, default=1)
    parser.add_argument("--micro-batch", type=int, default=None)
    parser.add_argument("--grad-accum", type=int, default=None)
    parser.add_argument("--eval-steps", type=int, default=None)
    parser.add_argument("--save-steps", type=int, default=None)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--resume", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--avg-tokens-estimate", type=int, default=1200)
    parser.add_argument("--est-tok-per-sec", type=float, default=300.0)
    parser.add_argument("--cu-per-hour", type=float, default=10.0)
    args = parser.parse_args()

    result = run_training(args)
    print(json.dumps(result, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
