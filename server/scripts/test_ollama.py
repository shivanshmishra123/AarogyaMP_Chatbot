#!/usr/bin/env python3
"""
AarogyaMP — Local Ollama smoke test.

Usage (from repo root):
    PYTHONPATH=server .venv/bin/python -m server.scripts.test_ollama
    PYTHONPATH=server .venv/bin/python -m server.scripts.test_ollama --model llama3.2:3b

Checks the Ollama OpenAI-compatible endpoint, then runs the real assessment
engine against the MODERATE persona. No Groq/OpenAI key is used.

If Ollama is not running:
    brew install ollama
    ollama serve
    ollama pull llama3.2:3b
"""
import argparse
import asyncio
import os
import sys
import time
from pathlib import Path

import httpx

# Set env BEFORE importing app.config so the client picks it up.
parser = argparse.ArgumentParser()
parser.add_argument("--model", default=os.environ.get("OLLAMA_MODEL", "llama3.2:3b"))
args, _ = parser.parse_known_args()
os.environ["LLM_BASE_URL"] = os.environ.get(
    "LLM_BASE_URL", "http://localhost:11434/v1"
)
os.environ["LLM_API_KEY"] = os.environ.get("LLM_API_KEY", "ollama")
os.environ["LLM_MODEL"] = args.model
os.environ.setdefault("LLM_TIMEOUT_SECONDS", "75")

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from app.services import ai_symptom_engine  # noqa: E402
from app.services.specialty_mapper import resolve  # noqa: E402


async def main() -> int:
    base = os.environ["LLM_BASE_URL"].removesuffix("/v1").removesuffix("/")
    model = os.environ["LLM_MODEL"]
    print(f"Ollama: {base}")
    print(f"Model:  {model}")

    try:
        async with httpx.AsyncClient(timeout=5.0) as client:
            response = await client.get(f"{base}/api/tags")
            response.raise_for_status()
            models = [m.get("name") for m in response.json().get("models", [])]
    except Exception as exc:
        print(f"\n[FAIL] Cannot reach Ollama: {exc}")
        print("Start it with: ollama serve")
        return 1

    print(f"Installed: {', '.join(models) if models else '(none)'}")
    if not any(name == model or name == f"{model}:latest" for name in models):
        print(f"\n[FAIL] Model '{model}' is not installed.")
        print(f"Pull it with: ollama pull {model}")
        return 1

    print("\nRunning the real assessment engine...")
    started = time.time()
    result, status = await ai_symptom_engine.analyze(
        raw_text="I have fever since two days, headache and body pain. Feeling weak.",
        duration_text="2 days",
        temperature_f=102.0,
        heart_rate_bpm=98,
        systolic_bp=130,
        diastolic_bp=85,
        spo2_pct=96,
        age=42,
    )
    elapsed = round(time.time() - started, 1)
    print(f"Elapsed: {elapsed}s | ai_status: {status}")

    if result is None:
        print("[FAIL] The engine returned no result (see logs above).")
        print("Metrics:", ai_symptom_engine.get_ai_metrics())
        return 1

    print(f"Risk: {result.risk_level}")
    print(f"Specialty: {result.recommended_specialty} -> {resolve(result.recommended_specialty)}")
    print("Conditions:", [(c.name, c.likelihood) for c in result.possible_conditions])
    print("Recommendation:", result.recommendation_text[:160])
    print("Metrics:", ai_symptom_engine.get_ai_metrics())
    print("\n[PASS] Local Ollama -> Section 9 JSON round-trip verified.")
    return 0


if __name__ == "__main__":
    raise SystemExit(asyncio.run(main()))
