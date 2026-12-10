# AarogyaMP (आरोग्यMP) 🩺

> **AI-Assisted Symptom Triage, Verified Doctor Discovery, and Consultation Platform**  
> *"AI narrows down what it could be and how urgent it is — a verified doctor decides what it actually is."*

> **New here? Read [`START_HERE.md`](START_HERE.md) first — one-command setup, app build flags, model/GPU notes and production checklist.**

---

## Table of Contents
- [Project Overview](#project-overview)
- [Architecture & Tech Stack](#architecture--tech-stack)
- [Prerequisites](#prerequisites)
- [Backend & AI Stack (Docker - Recommended)](#1-backend--ai-stack-docker---recommended)
  - [Single-Command Model Override](#single-command-model-override)
  - [Service Ports & Dashboards](#service-ports--dashboards)
- [Backend Manual Setup (Without Docker)](#2-backend-manual-setup-without-docker)
- [Frontend (Flutter Mobile App)](#3-frontend-flutter-mobile-app)
  - [Running with Live Backend](#running-with-live-backend)
  - [Running in Standalone Mock Mode](#running-in-standalone-mock-mode)
  - [Connecting from a Physical Phone](#connecting-from-a-physical-phone-on-local-wi-fi)
- [Testing & Verification](#testing--verification)
- [Demo Credentials](#demo-credentials)
- [Repository Structure](#repository-structure)

---

## Project Overview

AarogyaMP is a full-loop medical triage and consultation ecosystem featuring:
1. **Patient App (Flutter)**: Input symptoms via natural voice or text, enter vital signs with inline validation, receive a calibrated AI assessment (possible causes + risk tier), and directly connect with nearby verified doctors via live chat, call, or email.
2. **Deterministic Emergency Gatekeeper**: A rules engine that intercepts life-threatening red flags (chest pain, stroke symptoms, respiratory distress) instantly (<1ms), bypassing LLM inference entirely and directing the patient to emergency guidance.
3. **Doctor Portal (Flutter)**: Verified doctors receive patient intake summaries, vital records, and AI triage assessments directly in their queue to conduct live WebSocket-based consultations.
4. **Self-Hosted AI & Infra**: Designed to run with zero external accounts (no OpenAI/Groq or Firebase keys). Outbound traffic in the default build is limited to public OpenStreetMap tiles and Google Fonts' first-run download; production operators should vendor fonts and host tiles or use an OSM-compatible provider.

---

## Architecture & Tech Stack

| Layer | Technology | Details |
|---|---|---|
| **Frontend** | Flutter (Dart 3.x) | State management via Riverpod, navigation via `go_router`, real-time WebSockets |
| **Backend API** | FastAPI (Python 3.11+) | Asynchronous REST endpoints, JWT auth, WebSocket chat rooms |
| **Local AI Engine** | Ollama | OpenAI-compatible inference server running `gemma3:4b` by default (up to 70B on larger hosts) |
| **Database** | PostgreSQL 16 / SQLite | Relational persistence with SQLAlchemy & psycopg |
| **Maps** | flutter_map + OpenStreetMap | No API key; operator can host tiles for production |
| **Notifications** | ntfy | Self-hosted, lightweight push notification server (no Firebase needed) |

---

## Prerequisites

Make sure the following are installed on your system:
- [Docker](https://docs.docker.com/get-docker/) & Docker Compose (v2.0+)
- [Flutter SDK](https://docs.flutter.dev/get-started/install) (v3.44+; the committed lockfile requires Dart >=3.12)
- [Python](https://www.python.org/) 3.11+ (only needed if running backend outside Docker)

---

## 1. Backend & AI Stack (Docker - Recommended)

The backend runs as one stack: API, PostgreSQL, Ollama (local AI), and ntfy.
Everything is wrapped in one launcher:

```bash
cd server
./start.sh --model gemma3:4b
```

The launcher creates `server/.env` if missing, generates strong placeholder
secrets, auto-detects an NVIDIA GPU, starts the stack, waits for `/health`, and
prints the URLs. For the teacher demo, one command also seeds synthetic doctors:

```bash
cd server
./start.sh --demo
```

Stop everything with:

```bash
cd server
./stop.sh
```

> **Production:** after the first run, set `ENVIRONMENT=production` in
> `server/.env`; the generated secrets are already strong. The backend refuses
> placeholders in production.

On the first run, Ollama downloads the selected model. The default is
**`gemma3:4b`** (best small English/Hindi/Hinglish quality tested). You can choose
another model without code changes:

```bash
./start.sh --model qwen2.5:7b
./start.sh --model llama3.1:8b
./start.sh --model llama3.2:3b
```

> **8 GB MacBook Air:** Docker Desktop does not use the Apple GPU and is too heavy.
> Run Ollama natively instead — see `docs/LOCAL_AI_SETUP.md` §"8 GB MacBook Air".

> **NVIDIA server:** `./start.sh` uses `docker-compose.gpu.yml` automatically when
> the NVIDIA runtime is available. See `docs/GPU_SERVER_SETUP.md` for driver/toolkit
> checks and sub-5-second expectations.

Watch the first model pull with:

```bash
cd server
docker compose logs -f ollama-pull
```

Synthetic demo doctors are **not** seeded in production. Use `./start.sh --demo`
for demos, or the admin/import process for real doctors.

### Single-Command Model Override
Switch models without editing code:

```bash
# Best small English/Hindi/Hinglish model tested:
./start.sh --model gemma3:4b

# Better quality on a 16GB+ GPU:
./start.sh --model qwen2.5:7b

# English-focused:
./start.sh --model llama3.1:8b

# Tightest RAM / fastest smoke test:
./start.sh --model llama3.2:1b
```

### Service Ports & Dashboards

| Service | Address | Description |
|---|---|---|
| **API Server** | `http://localhost:8000` | FastAPI server (`http://localhost:8000/docs` for Swagger UI) |
| **Local AI (Ollama)** | `http://localhost:11434` | OpenAI-compatible endpoint at `/v1` |
| **Push Notifications (ntfy)** | `http://localhost:8080` | Web dashboard & topic stream |
| **PostgreSQL** | `localhost:5432` | DB: `aarogyamp`, User: `aarogya`, Pass: `aarogya` |

---

## 2. Backend Manual Setup (Without Docker)

If you prefer to run the backend natively without Docker:

```bash
cd server

# Create and activate Python virtual environment
python3 -m venv .venv
source .venv/bin/activate  # On Windows: .venv\Scripts\activate

# Install dependencies
pip install -r requirements.txt

# Configure environment. For a host Postgres, `.env.example` points at
# localhost:5432; for SQLite set DATABASE_URL=sqlite:///./demo.db
cp .env.example .env

# Optional demo-only synthetic doctors (never for production)
python scripts/seed_doctors.py

# Launch API server
uvicorn app.main:app --host 0.0.0.0 --port 8000 --reload
```

---

## 3. Frontend (Flutter Mobile App)

### Running with Live Backend

```bash
cd app

# Fetch Flutter dependencies
flutter pub get

# Run against the live API (USE_MOCKS defaults to true, so opt in explicitly)
flutter run --dart-define=USE_MOCKS=false \
  --dart-define=API_BASE_URL=http://localhost:8000 \
  --dart-define=WS_BASE_URL=ws://localhost:8000 \
  --dart-define=NTFY_BASE_URL=http://localhost:8080
```
> `NTFY_BASE_URL` is where the in-app notification subscription connects. On a
> physical Android device over USB, run `adb reverse tcp:8080 tcp:8080`; on Wi-Fi,
> use the host's LAN IP. Topics are fetched from the backend and HMAC-derived from
> `NOTIFY_HMAC_KEY` (or `JWT_SECRET` in dev), so do not configure topic names client-side.

> `flutter run` with no flags starts in **mock mode**. That is intentional for
> offline UI work, but it does not exercise the real backend.

### Running in Standalone Mock Mode
If the backend is not running, you can run the entire mobile app in mock mode with zero server dependencies:

```bash
cd app
flutter run --dart-define=USE_MOCKS=true
```

### Connecting from a Physical Phone (on Local Wi-Fi)
1. Find your host machine's local IP address (`ipconfig` on Windows or `ifconfig` / `ip a` on Mac/Linux, e.g. `192.168.1.15`).
2. Pass it at build time (do not edit a `baseUrl` constant — the app reads `--dart-define`):
   ```bash
   flutter run --dart-define=USE_MOCKS=false \
     --dart-define=API_BASE_URL=http://192.168.1.15:8000 \
     --dart-define=WS_BASE_URL=ws://192.168.1.15:8000
   ```

---

## Testing & Verification

### Running Server Tests
Run the backend automated test suite:

```bash
# From the repo root, using the venv created inside server/
PYTHONPATH=server ./server/.venv/bin/pytest server/tests/ -v
```

### Testing Emergency Rule Engine
Verify that the emergency detection system flags critical conditions:

```bash
PYTHONPATH=server ./server/.venv/bin/pytest server/tests/test_emergency_rule_engine.py -v
```

### Persona Clinical Audit
To audit AI triage output against the synthetic patient personas:

```bash
PYTHONPATH=server python -m server.scripts.test_ai_engine --persona persona_moderate
```

---

## Demo Credentials

The database seeds multiple verified doctors across various specialties **only after the demo seeding command above**. These are synthetic development accounts — never use them in production.

| Role | Phone | Password | Specialty |
|---|---|---|---|
| **Doctor** | `9000000001` | `Doctor@123` | General Physician |
| **Doctor** | `9000000002` | `Doctor@123` | Cardiologist |
| **Doctor** | `9000000003` | `Doctor@123` | Dermatologist |
| **Patient** | Register any 10-digit number | Any password | — |

*Admin Operations Token (for verifying doctors via API): `CHANGE_ME_BEFORE_PRODUCTION` (or as configured in `.env`).*

---

## Repository Structure

```
arogya/
├── app/                        # Flutter mobile application
│   ├── lib/
│   │   ├── core/               # API clients, auth services, routing, state models
│   │   ├── features/           # Symptom intake, triage result, chat, doctor directory
│   │   └── mocks/              # Offline test mocks for standalone UI dev
├── server/                     # FastAPI backend
│   ├── app/
│   │   ├── routers/            # Auth, consultations, assessments, admin endpoints
│   │   ├── services/           # AI symptom engine, emergency rules, doctor search
│   │   ├── data/               # Clinical emergency rules and specialty mapping YAMLs
│   │   └── models.py           # SQLAlchemy database schemas
│   ├── scripts/                # Seeding utilities, clinical persona test scripts
│   ├── tests/                  # Pytest test suites (M1, M2, emergency engine)
│   ├── docker-compose.yml      # Complete self-hosted production stack (Postgres + Ollama + ntfy + API)
│   └── .env.example            # Environment configuration template
├── docs/                       # Technical specs, architecture decisions, and setup guides
│   └── LOCAL_AI_SETUP.md       # Detailed guide for self-hosted local AI inference
├── DEVLOG.md                   # Session-by-session engineering changelog
├── AAROGYAMP-REFERENCE.md      # Full architecture specification and frozen API contracts
└── AAROGYAMP-WORKPLAN.md       # Team milestone responsibilities and file ownership map
```

---

## Safety & Compliance Note

> **AarogyaMP is designed as a clinical decision-support and triage triage aid, NOT a diagnostic medical device.**  
> All AI-generated outputs represent preliminary assessments and possible conditions to be evaluated by a licensed, verified medical professional. Emergency clinical rules are governed deterministically and cannot be overridden by generative AI outputs.
