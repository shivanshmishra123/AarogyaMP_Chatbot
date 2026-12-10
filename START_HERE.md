# START HERE — AarogyaMP Handoff (Short)

One backend, one app, one local AI. No Groq/OpenAI/Firebase account required.

## 1. Start the backend (Docker)

From the repo root:

```bash
./server/start.sh --demo
```

`start.sh` creates `server/.env` if missing, generates strong secrets,
auto-detects an NVIDIA GPU, starts Postgres + API + Ollama + ntfy, waits for
`/health`, and seeds synthetic demo doctors.

Production (no demo doctors):

```bash
./server/start.sh
```

Stop:

```bash
./server/stop.sh
```

URLs:

- API: `http://localhost:8000`
- Swagger: `http://localhost:8000/docs`
- ntfy: `http://localhost:8080`

Prerequisites: Docker installed and running. First run downloads the model
(`gemma3:4b`, ~3.3 GB); watch with `cd server && docker compose logs -f ollama-pull`.

## 2. Choose a model

```bash
./server/start.sh --model gemma3:4b      # default; best small Hindi/English tested
./server/start.sh --model qwen2.5:7b     # strong multilingual, needs more GPU
./server/start.sh --model llama3.1:8b    # English-focused
./server/start.sh --model llama3.2:3b    # 8 GB laptop / CPU
```

`./server/start.sh` auto-detects an NVIDIA GPU. Force with `--gpu` or `--cpu`.
See `docs/GPU_SERVER_SETUP.md` for the NVIDIA driver/toolkit steps and expected
latency. 128 GB RAM is not a GPU; sub-5-second answers need a GPU such as an
L4/A10 or better.

Benchmark on the real server:

```bash
PYTHONPATH=server ./server/.venv/bin/python -m server.scripts.benchmark_ollama \
  --model gemma3:4b --runs 5
```

## 3. Build the app

The app calls the backend using build-time values:

```bash
cd app
flutter build apk --release \
  --dart-define=USE_MOCKS=false \
  --dart-define=API_BASE_URL=https://api.<their-domain> \
  --dart-define=WS_BASE_URL=wss://api.<their-domain> \
  --dart-define=NTFY_BASE_URL=https://ntfy.<their-domain>
```

`USE_MOCKS=false` is mandatory. A prebuilt APK is locked to the domain it was
built with; rebuild for a different domain. For a local demo on the same Wi-Fi,
use the laptop's LAN IP (`http://192.168.x.x:8000` / `ws://...`).

## 4. Demo credentials

Only after `--demo`:

- Doctor phone: `9000000001`, password: `Doctor@123`
- Doctor phone: `9000000002`, password: `Doctor@123`
- Patient: register any 10-digit phone.

These are synthetic demo records, never production data.

## 5. What is implemented

- Patient/doctor auth, JWT + refresh, verified-doctor gate
- Text/voice symptoms, vitals validation, local-AI assessment
- Deterministic emergency rule engine (runs before the LLM)
- Doctor directory + OSM map, call/email/chat
- Doctor queue with symptoms/vitals/AI card
- WebSocket chat: text, images, documents, recorded voice notes
- Server-side consultation history; doctor can resolve
- ntfy in-app notifications
- Hindi/Hinglish/English emergency keywords (clinician-approved 2026-12-10)

## 6. Verification

```bash
PYTHONPATH=server:. ./server/.venv/bin/python -m pytest server/tests -q
cd app && flutter analyze && flutter test
```

Current baseline: **103 backend tests, 19 Flutter tests, analyze clean**.

## 7. Before real patients

- **Vital-sign thresholds and combination rules still need clinician sign-off.**
  The keyword lists are approved; thresholds are still developer test values.
- Set `ENVIRONMENT=production` and verify secrets in `server/.env`.
- Put the API and ntfy behind HTTPS/WSS (Caddy/Traefik/nginx) and open the
  firewall only for those ports.
- Add real doctors through the import/admin verification process; do not use
  `--demo` in production.
- Complete the DPDP Act and telemedicine legal review (Reference §18).

## 8. Troubleshooting

- **Docker not running:** start Docker Desktop/Engine first.
- **GPU not used:** `nvidia-smi` must work and Docker needs the NVIDIA Container
  Toolkit; see `docs/GPU_SERVER_SETUP.md`.
- **App shows mock data:** rebuild with `--dart-define=USE_MOCKS=false`.
- **App cannot reach backend:** check `API_BASE_URL`/`WS_BASE_URL`, phone and
  host network, firewall, and HTTPS/WSS.
- **8 GB Mac:** Docker is too heavy; run Ollama natively — see
  `docs/LOCAL_AI_SETUP.md` §"8 GB MacBook Air".
- **AI unavailable:** check `docker compose logs -f ollama-pull` / `ollama`;
  the app degrades to the deterministic rule engine instead of crashing.

## 9. Full docs

- `README.md` — detailed setup
- `docs/LOCAL_AI_SETUP.md` — models, CPU/GPU, 8 GB Mac
- `docs/GPU_SERVER_SETUP.md` — NVIDIA server setup + latency
- `docs/EMERGENCY_KEYWORDS.md` — approved keyword lists
- `AAROGYAMP-REFERENCE.md` — architecture/API contracts
- `DEVLOG.md` — change history and known gotchas
