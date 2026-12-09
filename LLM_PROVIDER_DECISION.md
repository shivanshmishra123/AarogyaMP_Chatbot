# AarogyaMP — LLM Provider Decision

> Milestone 2 deliverable (Person B). Required by AAROGYAMP-WORKPLAN.md §M2:
> "Decide and document final LLM provider choice (Reference §15) if not already locked in at M0."

---

## Decision: Local Ollama (Self-Hosted)

> **Updated 2026-10-22:** Teacher requirement — no external API calls. Migrated from Groq to
> self-hosted Ollama. See `docs/LOCAL_AI_SETUP.md` for the full setup guide.

**Provider:** Ollama (self-hosted in Docker)  
**Endpoint:** `http://ollama:11434/v1` (OpenAI-compatible — zero code changes)  
**Model:** `llama3.2:3b` (default for 8 GB machines, ~2.0 GB; use `llama3.1:8b` on 16 GB+, up to 70B on servers) — see `docs/LOCAL_AI_SETUP.md`
**Decision date updated:** 2026-10-22  
**Decision maker:** Person C (infra migration)

---

## Provider comparison (why we ended on local Ollama)

| Criterion | Groq (early dev) | Local Ollama (current default) |
|---|---|---|
| **Latency** | ~2–5s for full assessment | Variable; 2–5s for 8B on a 16GB machine, longer on CPU-only 70B |
| **JSON reliability** | Excellent — usually valid §9 JSON on first attempt | Model-dependent; 8B models may need the retry path |
| **Setup complexity** | API key only | Model download + Ollama daemon (handled by Docker Compose) |
| **Cost** | Free tier, then paid | Free at runtime; hardware cost |
| **Data handling** | Symptom text leaves infrastructure | **No health data leaves the operator's infrastructure** |

The project moved to local Ollama because the deployment target is an institutional
operator with a data-handling requirement (Reference §18). Groq remains a config-only
fallback if the host cannot run a model.

### Why not OpenAI directly?

OpenAI's `gpt-4o-mini` would work (same OpenAI-compatible interface), but it sends
health data to a third party. The architecture supports switching with a single config
change (`LLM_BASE_URL` + `LLM_MODEL` + `LLM_API_KEY`), so this stays a deployment
decision, not a code fork.

---

## Data-Handling Rationale (Reference §15, §18)

### What data leaves our infrastructure

When a non-emergency assessment runs, the following is sent to the configured LLM
endpoint:

1. **Patient's self-reported symptom text** (free-text, in the patient's own words)
2. **Symptom duration** (e.g., "2 days")
3. **Vital signs** (temperature, heart rate, BP, SpO₂, age)

With the **default self-hosted Ollama deployment**, this data stays on the operator's
infrastructure. If an operator explicitly configures Groq/OpenAI, this becomes sensitive
personal health data leaving the infrastructure under India's DPDP Act, 2023.

### Mitigations in place

| Risk | Mitigation |
|---|---|
| **Data leaves infrastructure** | Default path is local Ollama; no external API key is required. A hosted provider is an explicit operator choice and needs consent disclosure (Reference §18). |
| **No PII sent** | The prompt contains only symptoms, duration, and vitals — no patient name, phone, email, or ID is ever sent to the LLM. |
| **Hosted-provider retention** | If Groq/OpenAI is configured, verify its retention/training policy before production launch. |
| **Fallback if unavailable** | `ai_status="unavailable"` path is fully implemented and tested — the app degrades gracefully to a rule-based MODERATE risk assessment with "consult a doctor" guidance. |
| **Emergency path never touches LLM** | The deterministic rule engine short-circuits emergencies before the LLM is called. Patient safety does not depend on the LLM being available or correct. |

### Before production launch (gating items)

- [ ] Record the operator's decision: local Ollama (default) or a hosted provider
- [ ] If hosted: obtain explicit patient consent for sending symptom data to a third party (DPDP Act compliance)
- [ ] If hosted: review the provider's current data retention and processing terms
- [ ] Document the data flow in a patient-facing privacy notice regardless of provider

---

## Swap path

The entire LLM integration is behind three environment variables in `server/.env`:

```env
LLM_BASE_URL=http://ollama:11434/v1
LLM_API_KEY=ollama
LLM_MODEL=llama3.1:70b-instruct-q4_K_M
```

To switch to any other OpenAI-compatible provider (zero code changes):

| Target | Change |
|---|---|
| **Local Ollama (current)** | `LLM_BASE_URL=http://ollama:11434/v1`, `LLM_MODEL=llama3.1:70b-instruct-q4_K_M`, `LLM_API_KEY=ollama` |
| **Different local model** | Change `LLM_MODEL` + set `OLLAMA_MODEL` env var (see `docs/LOCAL_AI_SETUP.md`) |
| **Groq (fallback if HW unavailable)** | `LLM_BASE_URL=https://api.groq.com/openai/v1`, `LLM_MODEL=openai/gpt-oss-120b`, `LLM_API_KEY=<groq_key>` |
| **OpenAI** | `LLM_BASE_URL=https://api.openai.com/v1`, `LLM_MODEL=gpt-4o-mini`, `LLM_API_KEY=<key>` |

Zero code changes required. The `ai_symptom_engine.py` uses the standard `openai` Python SDK which works with any compatible endpoint.

---

## Monitoring (M4 readiness)

Per AAROGYAMP-WORKPLAN.md §M4, Person B must monitor `ai_status="unavailable"` rate in production. Implementation plan:

- Log every `ai_status` value at INFO level (already done in `ai_symptom_engine.py`)
- At M4: add a simple counter/metric that tracks `ok` vs `unavailable` vs `skipped` rates
- Alert threshold: if `unavailable` rate exceeds 10% over a rolling 1-hour window, investigate provider issues

---

*This document is the authoritative record of the LLM provider decision for AarogyaMP. Update it here if the decision changes — do not silently swap providers without updating this file and notifying all tracks.*
