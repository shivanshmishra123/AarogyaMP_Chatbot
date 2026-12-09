#!/usr/bin/env python3
"""
AarogyaMP — Local Ollama benchmark.

Usage (from repo root):
    PYTHONPATH=server .venv/bin/python -m server.scripts.benchmark_ollama \
        --model gemma3:4b --runs 5

Reports per-request seconds and p50/p95 so the operator can choose a model for
the target server. Uses the real assessment prompt and a MODERATE persona.
"""
import argparse
import asyncio
import os
import statistics
import sys
import time
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("--model", default=os.environ.get("OLLAMA_MODEL", "gemma3:4b"))
parser.add_argument("--runs", type=int, default=3)
args, _ = parser.parse_known_args()

os.environ["LLM_BASE_URL"] = os.environ.get(
    "LLM_BASE_URL", "http://localhost:11434/v1"
)
os.environ["LLM_API_KEY"] = os.environ.get("LLM_API_KEY", "ollama")
os.environ["LLM_MODEL"] = args.model
os.environ.setdefault("LLM_TIMEOUT_SECONDS", "75")

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from app.services.ai_symptom_engine import analyze  # noqa: E402


async def main() -> int:
    print(f"Model: {args.model} | runs: {args.runs}")
    times = []
    for i in range(args.runs):
        started = time.time()
        result, status = await analyze(
            raw_text="I have fever since two days, headache and body pain. Feeling weak.",
            duration_text="2 days",
            temperature_f=102.0,
            heart_rate_bpm=98,
            systolic_bp=130,
            diastolic_bp=85,
            spo2_pct=96,
            age=42,
        )
        elapsed = time.time() - started
        times.append(elapsed)
        print(
            f"  run {i + 1}: {elapsed:.1f}s | {status} | "
            f"{result.risk_level if result else '-'}"
        )

    ordered = sorted(times)
    print(f"\nmin={min(times):.1f}s  p50={statistics.median(times):.1f}s  "
          f"p95={ordered[max(0, int(len(ordered) * 0.95) - 1)]:.1f}s  "
          f"max={max(times):.1f}s")

    if statistics.median(times) <= 5:
        print("[PASS] median under 5s")
        return 0
    print("[INFO] median is above 5s; try a smaller model or a GPU")
    return 0


if __name__ == "__main__":
    raise SystemExit(asyncio.run(main()))
