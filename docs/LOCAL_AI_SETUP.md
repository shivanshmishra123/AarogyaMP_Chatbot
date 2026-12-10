# AarogyaMP — Self-Hosted Local AI Setup Guide

> **Status: Implemented.** The `server/docker-compose.yml` includes Ollama (local LLM),
> PostgreSQL, and ntfy (push notifications). No external API keys required.

---

## 8 GB MacBook Air (recommended: native Ollama, not Docker)

Docker Desktop on macOS does not use the Apple GPU, so an 8 GB machine will be
slow or run out of memory. Run Ollama natively (Metal) and the API on the host:

```bash
brew install ollama
ollama serve            # keep this terminal open
# in another terminal:
ollama pull llama3.2:3b # ~2.0 GB; verified on an 8 GB M1 Air

cd server
DATABASE_URL=sqlite:///./demo.db \
LLM_BASE_URL=http://localhost:11434/v1 \
LLM_MODEL=llama3.2:3b \
LLM_API_KEY=ollama \
LLM_TIMEOUT_SECONDS=75 \
uvicorn app.main:app --host 0.0.0.0 --port 8000
```

On an 8 GB Air, `llama3.2:3b` returned valid JSON and MODERATE risk in ~6–12 s.
`llama3.2:1b` works too (~3–10 s) but its clinical quality is poor. Use
`llama3.1:8b` only on a 16 GB+ machine.

---

## Quick Start (for anyone who clones the repo)

```bash
cd server
./start.sh --demo
```

That one command:

- creates `server/.env` if missing and generates strong secrets
- auto-detects an NVIDIA GPU
- starts Postgres + Ollama + ntfy + the API
- seeds synthetic demo doctors (only with `--demo`)
- waits for `/health`

Check:

```bash
curl http://localhost:8000/health
# → {"status":"ok","version":"0.3.0"}
```

No Groq account. No Firebase. No external API keys needed.

> `--demo` seeds synthetic doctors; do not use it in production. For production
> use the real doctor import/verification process.

> Docker Compose explicitly overrides `DATABASE_URL`, `LLM_BASE_URL` and
> `NTFY_BASE_URL` to the compose services, so native `localhost`/SQLite values in
> `.env` do not break Docker. `OLLAMA_MODEL` controls the model for both paths.
> To use the 8B model in Docker: `./start.sh --model llama3.1:8b`.

---

## Model Selection & Single-Command Override

The default is **`gemma3:4b`** (~3.3 GB, best small English/Hindi/Hinglish quality tested). On an 8 GB machine you can also use `llama3.2:3b`.

### How to change the model via a single command:

You can override the model without editing any files:

```bash
# Best small English/Hindi/Hinglish balance:
./start.sh --model gemma3:4b

# 70B clinical model (on a 64GB+ GPU server):
./start.sh --model llama3.1:70b-instruct-q4_K_M

# Lightweight 3B model:
./start.sh --model llama3.2:3b

# Qwen 72B for deep Hindi/multilingual capability:
./start.sh --model qwen2.5:72b-instruct-q8_0
```

### Or change it permanently in `server/.env`:

```env
OLLAMA_MODEL=gemma3:4b
```

---

## Model Reference Table

| RAM Available | Model Tag | Download Size | Response Time | Best For |
|---|---|---|---|---|
| **8 GB – 16 GB** | `llama3.2:3b` | ~2.0 GB | **6–12s** | Fast English; basic Hindi |
| **8 GB – 16 GB (Hindi)** | `gemma3:4b` | ~3.3 GB | **17–28s on 8GB CPU; faster on GPU** | Best small multilingual quality tested |
| **16 GB – 32 GB** | `llama3.1:8b` | ~4.7 GB | **5–15s GPU / 20–60s CPU** | Better clinical quality on 16GB+ |
| **64 GB** | `llama3.1:70b-instruct-q4_K_M` | ~40 GB | ~6–15s (GPU) / ~30s (CPU) | High clinical precision |
| **128 GB** | `qwen2.5:72b-instruct-q8_0` | ~80 GB | ~8–20s | Best multilingual (Hindi, Marathi) |

Watch the first model pull with:

```bash
docker compose logs -f ollama-pull
```

### Qwen2.5 (better Hindi/multilingual)

Same Docker stack, only the model changes:

```bash
./start.sh --model qwen2.5:7b
# or 14b / 32b / 72b on larger servers
```

Qwen2.5 sizes: 7B ~4.7 GB, 14B ~9 GB, 32B ~20 GB, 72B ~47 GB. **Disk is not the
constraint** — RAM/VRAM is. A 128 GB disk easily stores any of them, but 32B needs
about 24 GB of VRAM (or 32–48 GB RAM for CPU inference) and 72B needs 48 GB+ VRAM
(or 64–128 GB RAM). A “basic” 8 GB GPU can run 7B/8B, not 32B/72B.

For an NVIDIA server, Docker Ollama must be given GPU access (install the NVIDIA
Container Toolkit and add `gpus: all` / a `deploy.resources` GPU reservation to the
`ollama` service); otherwise it runs on CPU.

### Throughput ballpark (single request = ~600 prompt + ~500–800 output tokens)

| Model | Hardware | One request | 10–12 req/min? |
|---|---|---|---|
| 3B | 8 GB M1 (native) | ~6–12 s | possible with queue, but not 12/min |
| 7B/8B | 8–12 GB GPU | ~8–20 s | possible with 2–4 parallel slots |
| 14B | 16–24 GB GPU | ~15–35 s | borderline; needs 3–4 parallel |
| 32B | 24 GB GPU | ~30–70 s | 10–12/min only with several slots / a strong GPU |
| 72B | 48 GB+ GPU | ~1–4 min | no for 10–12/min; fine for 1–2/min |

Your stated baseline of 10–12 requests/minute is an average of one every 5–6 seconds.
A single 7B/8B GPU worker can handle that only with parallel slots; 32B/72B will
queue, so users may wait tens of seconds to minutes. If the real baseline is 1–2/min,
32B is comfortable and 72B is still slow on CPU. Keep the app’s 90 s timeout and the
server’s `ai_status="unavailable"` fallback in mind for overload.

**Sub-5 seconds:** 600 prompt + 500–800 output tokens requires roughly 100+ tokens/s.
That needs a GPU and a small model (1B–4B) with a shorter output (2–3 conditions).
A 120 GB CPU-only server will not do 4B–8B in under 5 s; expect tens of seconds.
`gemma3:4b` is the best small English/Hindi/Hinglish quality tested, but it is ~17–28 s
on an 8 GB M1 CPU. On a modest GPU it should be much faster; measure on the actual server.
Set `LLM_MAX_TOKENS=400` if you need shorter/faster answers (at the cost of fewer
conditions); the default is 800 for a wider differential.

---

## Concurrency: 100–200 Peak Users

Ollama is configured with:
- `OLLAMA_NUM_PARALLEL=2` by default in compose — processes up to 2 LLM requests simultaneously (raise only if GPU memory allows)
- `OLLAMA_MAX_QUEUE=20` — queues up to 20 more while the 4 slots are busy
- `OLLAMA_KEEP_ALIVE=24h` — model stays loaded in RAM, no cold start per request

At 100–200 peak users, most requests will be brief (assessment takes ~15-30s on 70B Q4 CPU-only,
~5-10s if a GPU is available). The queue handles bursts. The rule-based emergency engine
is entirely synchronous and never hits the LLM, so emergency triage is always instant.

**If you have a GPU:** Ollama automatically uses it. No configuration needed. This reduces
inference time from ~30s to ~3-5s and dramatically increases throughput.

---

## Architecture Diagram

```
[Android/iOS App]
      │
      │ HTTP/WebSocket
      ▼
[AarogyaMP API :8000]   ← demo doctors seeded only with `--profile demo`
      │          │
      │          │ SQL
      │          ▼
      │      [PostgreSQL :5432]
      │
      │ OpenAI-compatible HTTP
      ▼
[Ollama :11434]          ← Llama 3.1 70B or Qwen 2.5 72B running locally
  (no internet needed)
      
[ntfy :8080]             ← push notifications (doctors & patients)
  (subscribed by app)
```

---

## ntfy push notifications (implemented)

`server/app/services/notifications.py` posts to the self-hosted ntfy sidecar, and
the Flutter app subscribes over ntfy's WebSocket API. Topics are **HMAC-derived**
from `JWT_SECRET` (or `NOTIFY_HMAC_KEY` if set) and fetched from
`GET /api/notifications/topic` — never construct them from a bare user id.

- Doctor messages/queue → `topic_for("doctor", doctor_id)`
- Patient replies → `topic_for("patient", patient_id)`
- App build flag: `--dart-define=NTFY_BASE_URL=http://<host>:8080`
- On a USB Android device: `adb reverse tcp:8080 tcp:8080`

No FCM project or token is used. In-app notifications work while the app is running;
true background delivery is future work.

## What's Already Done (no code changes needed)

- ✅ `docker-compose.yml` — Ollama + PostgreSQL + ntfy + API server, all wired together
- ✅ `.env.example` — updated with model selection instructions, no external keys
- ✅ `ntfy.yml` — ntfy server configuration
- ✅ LLM config — `LLM_BASE_URL=http://ollama:11434/v1` already works with the existing
  `openai` Python SDK (it's OpenAI-compatible). Zero code changes to `ai_symptom_engine.py`.

---

## Keeping DEVLOG / Workplan in sync

After Person A wires ntfy, update:
1. `LLM_PROVIDER_DECISION.md` — mark local Ollama as the new decision
2. `DEVLOG.md` — session entry for the change
3. `server/.env.example` — already updated
