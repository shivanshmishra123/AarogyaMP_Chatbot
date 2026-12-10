# AarogyaMP — Parallel Team Workplan

> Companion document to `AAROGYAMP-REFERENCE.md` (the full technical spec). That document says WHAT we're building; this one says WHO builds WHAT, IN WHAT ORDER, and HOW TO VERIFY each piece — designed so a small team (each possibly working with their own AI assistant) can build in one repo without stepping on each other, over an ongoing timeline rather than a single hackathon day.
>
> **Assumptions:** small team, no fixed deadline, iterating in milestones rather than hour-blocks. All architecture/API/schema decisions come from the Reference doc — do NOT redesign here.

---

## 0. Read This First: How We Parallelize One Repo

Working simultaneously in one repo is safe **only if file ownership is disjoint**. Our folder layout makes this almost automatic.

### File Ownership Map (STRICT)

| Folder/files | Owner | Nobody else touches |
|---|---|---|
| `server/app/main.py`, `config.py`, `database.py`, `models.py`, `auth.py`, `routers/auth.py`, `routers/doctors.py`, `routers/consultations.py`, `routers/admin.py`, `services/doctor_search.py`, `services/notifications.py`, `alembic/`, `Dockerfile`, `docker-compose.yml`, `requirements.txt` | **Person A** | — |
| `server/services/emergency_rule_engine.py`, `ai_symptom_engine.py`, `specialty_mapper.py`, `data/emergency_rules.yaml`, `data/specialty_map.yaml`, `routers/assessments.py`, `server/tests/` | **Person B** | — |
| `app/**` (entire Flutter codebase, both patient and doctor role screens) | **Person C** | — |
| `server/app/schemas.py` | **Person A**, but see Contract Freeze below | — |

### Contract Freeze (Milestone 0, non-negotiable)

The API request/response shapes and the LLM output schema in `AAROGYAMP-REFERENCE.md` §6, §9, §11 are **FROZEN at Milestone 0**. Everyone codes against those shapes immediately using committed fixture/mock files:

- **B never waits for A**: B develops `ai_symptom_engine.py` and `emergency_rule_engine.py` against a committed set of synthetic patient personas (`server/tests/fixtures/personas.json`, per §16 of the Reference doc), not against A's live auth/DB.
- **C never waits for A or B**: C develops the entire app against `app/lib/mocks/` (mock assessment responses, mock doctor directory, mock chat) matching §11 exactly. Mock toggle via a build flag (`--dart-define=USE_MOCKS=true`).

If anyone MUST change a frozen shape: announce it, update the Reference doc first, then code. Never silently drift.

### Git Discipline

```
main          ← always deployable/runnable; merged only at scheduled checkpoints
├── a/backend     ← Person A
├── b/ai-clinical ← Person B
├── c/app         ← Person C
```

- Commit to your personal branch regularly. Commit messages: `a: doctor search distance filter` style.
- Merge to `main` only at scheduled checkpoints (§3). Between checkpoints, `main` stays stable.
- Merge order at checkpoints: A first (backend is the dependency root), then B, then C. Resolve conflicts in YOUR OWN folder only.
- Any change to `emergency_rules.yaml` needs clinical sign-off noted in the commit message or linked review, per Reference §18 — this file does not get "quick fixed" like normal code.

### Working With Your AI (if teammates use different AI assistants)

Add an `AGENTS.md` to the repo root (already provided — see the companion file) containing:

```markdown
# Repo instructions
1. Before ANY work, read AAROGYAMP-REFERENCE.md (full spec) and AAROGYAMP-WORKPLAN.md (who owns what).
2. You are assisting ONE person. Only modify files listed under their ownership in AAROGYAMP-WORKPLAN.md §File Ownership Map. If a needed change falls outside, STOP and tell the human to coordinate.
3. API shapes and the LLM JSON schema are frozen per Reference doc §6, §9, §11. Do not invent new fields.
4. Never modify server/app/data/emergency_rules.yaml thresholds without an explicit human instruction that clinical sign-off has been obtained — flag this requirement rather than assuming it.
5. Do not add features listed in Reference doc §17 (out of scope) or state/imply a confirmed diagnosis anywhere in UI copy, prompts, or docs — see Reference §18.
6. After changes, run the verification command for that milestone from AAROGYAMP-WORKPLAN.md and paste results.
7. At the end of every session, add an entry to DEVLOG.md (newest at top) summarizing what was done, how, and any gotchas — the next person's AI reads it before starting.
```

Each milestone below ends with a **"Kickoff prompt"** you can paste into your AI assistant at the start of that milestone.

---

## 1. Personas & Tracks

| | Person A — Backend Core | Person B — AI & Clinical Logic | Person C — Mobile App |
|---|---|---|---|
| Language | Python | Python | Dart/Flutter |
| Owns | Auth, data model, doctor search, consultations + chat WS | Emergency rules, AI symptom engine, specialty mapping | Entire app, both patient and doctor roles |
| Deliverable | Login → doctor directory → chat all work against real DB | Assessment pipeline returns correct risk level + narrative, emergency path never touches the LLM | Full app flow, first on mocks then wired live |
| Needs from others | Nothing to start (works from spec) | Nothing to start (works from synthetic personas) | A's API live + B's assessment endpoint before final wiring milestone |

> Why B can start instantly: the AI/rules layer only needs (a) synthetic personas as input and (b) the frozen output schema. Fixtures are committed at Milestone 0 so B is never blocked by A's auth/DB work.

---

## 2. Milestone Roadmap

| Milestone | Theme | Ends with |
|---|---|---|
| M0 — Setup | Repo, branches, fixtures/mocks committed, contract freeze confirmed | Everyone can run their own slice against fixtures/mocks |
| M1 — Independent cores | A: auth + data model + doctor search work standalone. B: rule engine + AI engine return correct schema against synthetic personas. C: full app UI built against mocks | Each track demoable in isolation |
| ✅ CP1 — First integration | Real assessment submission → real risk level on a real (non-mocked) app screen | Patient can submit symptoms+vitals and see a real (not mocked) AI Assessment card |
| M2 — Doctor loop | Doctor directory (real data), doctor login/verification, call/email deep links, chat (WS) wired end-to-end | Patient can go from assessment → find a doctor → chat, live |
| ✅ CP2 — Full E2E | Both roles live: patient submits → sees assessment → contacts doctor → doctor sees queue + AI card → responds in chat | Full loop works with synthetic personas + synthetic doctor directory |
| ✅ CP3 — Hardening & compliance pass | Timeouts/error paths, emergency-path regression tests green, disclaimer copy audited everywhere, data-handling review against Reference §18 | No confirmed-diagnosis language anywhere; emergency path tested against every synthetic emergency persona |
| M4 — Beta readiness | Deployed backend, TestFlight/internal-track build, real doctor onboarding process defined, clinical sign-off obtained on `emergency_rules.yaml` | Ready to onboard a small real pilot group |

There's no fixed hour budget — move to the next milestone when the previous one's exit criteria are met, not on a clock. Keep `main` releasable at every checkpoint even if features beyond it aren't built yet.

---

## 3. Milestone-by-Milestone Detail

### MILESTONE 0 — Setup

**ALL (together, first):**
- [x] Create repo; add `AAROGYAMP-REFERENCE.md` + `AAROGYAMP-WORKPLAN.md` + `AGENTS.md` at root
- [x] Create branch structure (`a/backend`, `b/ai-clinical`, `c/app`)
- [x] Create `.gitignore`: `.env`, `**/build/`, `.dart_tool/`, `server/storage/`, `*.db`
- [x] **Contract freeze announcement** — confirm everyone has read Reference §6, §9, §11
- [x] Commit `server/tests/fixtures/personas.json` — at minimum: one LOW, one MODERATE, one HIGH, one EMERGENCY (vitals-triggered), one EMERGENCY (keyword-triggered), one invalid-vitals persona (per Reference §16)
- [x] Commit `app/lib/mocks/` — mock assessment responses (one per persona above) + a mock doctor directory (5–10 synthetic verified doctors across specialties)

**Person A:**
- [x] Scaffold `server/app/` per Reference §4; database setup; `uvicorn app.main:app --reload` serves `GET /health`
- [x] `models.py` + table initialization for all tables in Reference §6

**Person B:**
- [x] Get an LLM provider working end-to-end for a throwaway prompt (pick hosted or local per Reference §15 — this is a real decision to make now, not defer)
- [x] Write a script that sends one persona through a draft prompt and demands the §9 JSON schema back, parsed with Pydantic
- [x] Commit the script as `server/scripts/test_ai_engine.py`

**Person C:**
- [x] Flutter project scaffold per Reference §4 folder layout; confirm `flutter run` works on a real device/emulator
- [x] Build the mic permission + basic voice capture flow early — same rationale as APK Sentinel's "risk spike first": if `speech_to_text` integration is going to be painful, find out now, not late

**Milestone 0 exit criteria:** A's server boots and tables initialize · B parses a real LLM JSON response for at least one persona · C's app runs and can request mic permission successfully.

---

### MILESTONE 1 — Independent Cores

**Person A:**
- [x] Auth: register/login, JWT issue/verify, role-based route guards (patient vs doctor)
- [x] Doctor search: `GET /api/doctors` with specialty/distance/verified filters against seeded synthetic doctor data
- [x] Consultation creation + WebSocket chat (`/ws/chat/{consultation_id}`), persisted `ChatMessage` rows
- [x] `GET /api/doctor/queue` for the doctor dashboard

**Person B:**
- [x] `emergency_rule_engine.py` against `emergency_rules.yaml` — deterministic, unit-tested against every persona in `personas.json`, especially the two emergency ones
- [x] `ai_symptom_engine.py`: prompt assembly, JSON-mode or robust-parse fallback, retry-once-on-parse-failure, schema validation via Pydantic
- [x] `specialty_mapper.py`: cross-checks LLM's specialty pick against `specialty_map.yaml`, falls back to General Physician
- [x] `routers/assessments.py`: wires Stages 1–6 from Reference §8 together, runnable standalone against `personas.json` without needing A's DB/auth (use a lightweight in-memory or SQLite store for this milestone if useful, swap to real DB at integration)

**Person B verification (alone):**
```bash
python -m server.scripts.test_ai_engine --persona persona_emergency_vitals
# PASS = is_emergency=true, ai_status="skipped", correct emergency_triggers, in well under 1s
python -m server.scripts.test_ai_engine --persona persona_moderate
# PASS = valid schema JSON, risk_level="MODERATE", recommended_specialty in the fixed list
```

**Person C:**
- [x] Build every screen in Reference §12 against `app/lib/mocks/`, both patient and doctor roles
- [x] Symptom text/voice input, vitals form with inline validation
- [x] Assessment Result card (§10) and a separate, distinct Emergency screen — visually and structurally different, not the same widget with a red color swap
- [x] Doctor directory (list + map) + doctor profile with Call/Email/Chat buttons (deep-link `tel:`/`mailto:`, chat opens a mocked thread)
- [x] Doctor-role screens: queue + patient detail + chat

**Person C verification (alone):**
```bash
flutter run --dart-define=USE_MOCKS=true
# Click through: login (either role) → full patient flow → full doctor flow
# PASS = zero dead buttons, every persona's mock renders its correct risk level/UI variant
```

**Milestone 1 exit criteria:** A's auth+directory+chat work standalone against seeded data · B's pipeline returns correct output for every persona in under the target time · C's app is feature-complete on mocks for both roles.

---

### ✅ CHECKPOINT 1 — First Integration

**Merge order: A → B → C. Then run together:**
1. Start A's server (real DB) with B's `assessments.py` merged in
2. C flips `USE_MOCKS=false` for the assessment flow only (doctor directory/chat can stay mocked a bit longer if not ready)
3. Submit a real symptom+vitals report from the app → confirm the real (non-mocked) risk level and possible-conditions render correctly
4. Submit the emergency persona's inputs → confirm the emergency screen appears and the LLM was skipped (check `ai_status="skipped"` in the response/logs)

**Rules for this checkpoint:** timebox it. Bug found? Owner fixes solo on their branch; don't crowd one screen. If integration reveals a schema drift, fix the Reference doc first, then code — don't patch around a silent mismatch.

---

### MILESTONE 2 — Doctor Loop

**Person A:**
- [x] Doctor onboarding/verification flow (even if `routers/admin.py` is just an ops-token-gated endpoint for now, per Reference §3)
- [x] Push notifications: new chat message, new patient in doctor's queue (**ntfy.sh** via HTTP POST to `http://ntfy/<doctor_id>` — see Reference §15 Push Notifications; add `ntfy` service to `docker-compose.yml`)
- [x] `GET /api/consultations/{id}/messages` pagination for reconnects and dashboard load

**Person B:**
- [x] Prompt-quality pass using real (synthetic) end-to-end data flowing through A's real pipeline, not just the standalone fixture script
- [x] Confirm `recommendation_text` phrasing is consistently actionable and never states a confirmed diagnosis — do a manual audit pass across all personas
- [x] Decide and document final LLM provider choice (Reference §15) if not already locked in at M0

**Person C:**
- [x] Kill assessment-flow mocks fully; wire doctor directory + consultations + WebSocket chat live
- [x] Handle WebSocket reconnect (re-fetch messages since last known id before resuming socket, per Reference §14)
- [x] Handle location-permission-denied gracefully (manual city/pincode fallback for doctor search)
- [x] Doctor-side: live queue + patient detail pulling real AI assessment data

**Milestone 2 exit criteria:** a synthetic patient can go from symptom submission through to a live chat reply from a synthetic doctor account, entirely on real (non-mock) endpoints.

---

### ✅ CHECKPOINT 2 — Full E2E, Both Surfaces

1. Patient: submit MODERATE-risk persona → assessment card → find doctor → start chat → send text + one voice message
2. Doctor: log in → see the patient in queue with symptoms/vitals/AI assessment attached → reply in chat
3. Patient: submit an EMERGENCY persona → confirm full-screen emergency guidance, no possible-causes list, LLM skipped
4. Confirm an unverified doctor never appears in search results or profile screens

Same checkpoint discipline as CP1: fix solo, don't crowd, re-run both flows twice to confirm stability.

---

### MILESTONE 3 — Hardening & Compliance Pass

- [x] **A:** timeouts on every external call (ntfy: 3s, FCM: 5s, LLM: 120s), concurrency handling on the WebSocket layer (asyncio.gather, room close on consultation end), structured error responses for all failure modes
- [x] **B:** `test_emergency_rule_engine.py` runs in CI against every persona and must stay green; any future edit to `emergency_rules.yaml` requires this suite to pass plus the clinical sign-off note from §0
- [x] **C:** full UI copy audit — confirm the disclaimer from Reference §10 renders on every non-emergency assessment, confirm no screen anywhere implies a confirmed diagnosis, empty/error/loading states everywhere
- [x] **ALL:** walk through Reference §18 (Safety & Compliance Notes) line by line and note open items (legal review, DPDP Act compliance review, telemedicine guideline review) — these are real gating items before real patients use this, not just nice-to-haves

**Milestone 3 exit criteria:** emergency-path tests green in CI · disclaimer audit passed · open compliance items are tracked, not silently skipped.

---

### ✅ CHECKPOINT 3 — Hardening & Compliance Integration Complete

**Merge order: A → B → C onto `main`. Release branch: `checkpoint-3` (alias: `checkpoint3`).**
1. **Person A Integrated**: WebSocket room concurrency (`asyncio.Lock`), isolated network timeouts (`3.0s`), standardized structured error responses, consultation close broadcast (`WS_1000`).
2. **Person B Integrated**: Emergency rule engine regression across all synthetic personas with boundary checks (20/20 tests), clinical copy scanner ensuring zero definitive diagnoses, in-memory availability rate telemetry.
3. **Person C Integrated**: Full UI copy audit across all 38 Dart files (0 diagnostic phrasing violations), mandatory non-diagnostic disclaimer verification on all non-emergency assessment cards, distinct emergency screen isolation, and robust loading/empty/error states across all screens (including `DoctorMapScreen`).
4. **Unified CI Workflow**: `.github/workflows/ci.yml` runs all 5 test suites on pushes to `main`, `checkpoint-*`, `a/*`, `b/*`, and `c/*`.
5. **Full Test Suite Status**: 78/78 tests passing (100% green).

---

### ✅ POST-CP3 CORRECTNESS PASS (2026-12-08)

A non-AI correctness pass closed the gap between the documented full loop and what was
actually wired live. No frozen request/response shape was changed; `assessment_id` now
doubles as `symptom_report_id` (same UUID), so existing clients can link the two.

- [x] `POST /api/assessments` requires auth and persists `SymptomReport` + `Vitals` + `AIAssessment`
- [x] `GET /api/assessments/{id}` implemented (owning patient or linked doctor only)
- [x] `vitals_validator.py` implemented (sanity bounds, not clinical thresholds) and called at Stage 2
- [x] Doctor queue returns `assessment_id`, `symptom_report_id`, `possible_conditions`, `recommended_specialty`, `recommendation_text`, `ai_status`
- [x] Doctor patient-detail screen renders the AI card + non-diagnostic disclaimer
- [x] Flutter persists the assessment id and passes it as `symptom_report_id` when creating a consultation
- [x] Flutter calls `GET /api/auth/me`; doctor verification is no longer hardcoded; unverified doctors cannot reach the queue
- [x] "Continue as Guest" is mock-only (no fake live token)
- [x] Doctor-card Chat creates a real consultation in live mode (shared helper with profile)
- [x] Client-side vitals validation + optional age/duration fields
- [x] WebSocket optimistic-message dedupe; UTC timestamp parsing fixed
- [x] Fake PDF/QR replaced with a working "Copy Summary" action
- [x] Manual city fallback for doctor distance (GPS denied)
- [x] Docs drift fixed (live-run commands, health version, provider decision, seeding credentials)
- [x] Server-side `GET /api/consultations` history for both roles; Flutter history screen uses live data when `USE_MOCKS=false`
- [x] Chat attachments: authenticated upload/download, images, documents, recorded voice notes (2-minute cap), playback/open
- [x] ntfy in-app WebSocket subscription with topic per role/user
- [x] OpenStreetMap doctor map via `flutter_map` (no Google Maps key); `DoctorOut` now returns coordinates
- [x] Review hardening: server validates WS attachment paths against the consultation; attachment size capped while streaming; downloads forced to `application/octet-stream`; closed consultations open as read-only transcripts; ntfy topics HMAC-derived from `JWT_SECRET` and fetched via `/api/notifications/topic`; chat cache keyed per user and purged on logout; 401 clears in-memory auth; map recentre guarded until ready; document opens via `open_filex` (FileProvider)
- [x] Adversarial audit pass (backend + Flutter + build):
  - WebSocket no longer pins a DB pool connection for its lifetime; per-message short sessions, frame/message size caps, per-connection rate limit, rollback + error frame on persistence failure
  - `ENVIRONMENT=production` rejects placeholder `JWT_SECRET`/`ADMIN_OPS_TOKEN`; optional `NOTIFY_HMAC_KEY`; refresh-token endpoint and access/refresh type separation
  - Doctor phone uniqueness + registration `IntegrityError` handling; assessment endpoints use `require_patient`/verify doctor; `pool_pre_ping`; radius without coordinates returns 422
  - Docker no longer auto-seeds verified shared-password doctors; `seed-doctors` is a `demo` profile service, Postgres is bound to localhost, secrets come from env, `.dockerignore` exists, API no longer hard-depends on Ollama health
  - Flutter no longer fabricates default vitals, voice transcripts, emergency signs, facilities, ABDM/FHIR claims, patient vitals, or profile phone/verification; deep links declared; mock doctor role reachable; chat reconnect/backoff/dedupe/errors fixed; mock radius filtering implemented
  - CI runs Flutter analyze/tests; iOS/macOS permissions/entitlements fixed; docs refreshed (manual setup, persona IDs, seeded doctors, ntfy, timeouts, migrations status)
- [x] Clinician-approved English + Hindi + Hinglish emergency keyword lists activated (2026-12-10) with regression tests; **vital-sign thresholds and combination rules still need clinical sign-off**
- [x] Six-agent adversarial audit + fixes (2026-12-10): placeholder-secret fail-closed outside dev/test, generic ntfy bodies, WS per-message reauthorization + threadpool persistence, streaming/allowlisted attachments, emergency-before-invalid-vitals ordering, normalized/negation-aware keywords, production clinical-language gate, phone canonicalization, refresh-session revocation, Flutter live-default/role guards/chat reliability, and contract/build/CI repairs

Still open / feature-sized (not part of this pass): Alembic scaffold + initial
migration (tables still created by `init_db`), sync SQLAlchemy calls inside some
async handlers, history N+1 queries, true background push when the app is fully
closed, institutional OSM tile hosting for production volume, clinician sign-off
on `emergency_rules.yaml`, DPDP/telemedicine legal review.

---

### MILESTONE 4 — Beta Readiness

- [ ] **C:** internal test track build (TestFlight / Play internal testing), crash reporting wired
- [ ] **A:** deploy backend + Postgres + ntfy (Docker Compose) — single `docker compose up` deploys all three services; no external accounts required for the operator
- [ ] **B:** final LLM provider decision documented with the data-handling rationale (Reference §15/§18), monitoring for `ai_status="unavailable"` rate in production
- [ ] **ALL:** real doctor onboarding/verification process defined (who checks credentials, how `verification_status` actually gets flipped in production — not just the ops-token placeholder), clinical sign-off obtained and recorded for `emergency_rules.yaml`

---

## 4. Testing Cheat Sheet

| Layer | Command/artifact | PASS condition |
|---|---|---|
| B: emergency rules | `pytest server/tests/test_emergency_rule_engine.py` | Every emergency persona flagged; every non-emergency persona NOT flagged |
| B: AI engine | `python -m server.scripts.test_ai_engine --persona X` | Valid schema JSON, correct risk_level, specialty in fixed list, degraded path (`ai_status="unavailable"`) doesn't crash |
| A: API | integration script hitting each endpoint in Reference §11 | All expected status codes + shapes |
| C: app (mocks) | `flutter run --dart-define=USE_MOCKS=true` + click-through | Zero dead buttons/console errors, every persona renders correctly |
| C: app (live) | CP1/CP2 flows | Real assessment + chat flow matches expected persona behavior |
| Full loop | Every synthetic persona through the real pipeline, both roles | Correct risk level, correct emergency short-circuit, chat delivers both directions |

Golden rule: **continuous solo testing on your own track, scheduled group testing only at checkpoints.**

---

## 5. Fallback / Risk Decisions

| Risk | Trigger | Fallback |
|---|---|---|
| Chosen LLM provider unreliable/down | Any milestone | Swap `LLM_BASE_URL`/`LLM_MODEL` (config-only change per Reference §15); worst case ship with `ai_status="unavailable"` handling proven and demo the rule-based floor alone |
| On-device STT poor for regional languages | M0/M1 | Fall back to server-side Whisper (Reference §15) — flagged as a data-handling decision, not just a technical swap |
| Google Maps cost/ToS a blocker | Any milestone | **Resolved:** switched to OSM via `flutter_map` (no key). If public tile volume becomes a problem, host tiles or use an OSM-compatible provider; the doctor search API shape (Reference §11) doesn't change. |
| Real doctor onboarding lags behind engineering | M2+ | Keep demoing/testing against the synthetic doctor directory (Reference §16); never block engineering progress on real onboarding completing |
| Push notification provider | M3/M4 | ntfy.sh self-hosted (Docker sidecar). **Do not implement Firebase FCM** — the project is a handoff to an institutional operator who cannot be expected to own a Firebase project. FCM_SERVER_KEY env var is preserved as a migration hook if FCM is ever required. |
| Clinical sign-off on emergency rules delayed | M3/M4 | Do not ship emergency-rule changes without it — this is the one item allowed to block a release |

---

## 6. Kickoff Prompts (paste into your AI assistant at each milestone start)

**A:** *"Read AAROGYAMP-REFERENCE.md fully. You are helping build the backend core (folders/files owned by Person A in AAROGYAMP-WORKPLAN.md §File Ownership Map). Current milestone: [MILESTONE TASKS]. Follow the frozen schemas in Reference §6/§11 exactly. Finish by running the milestone's verification and showing me output."*

**B:** *"Read AAROGYAMP-REFERENCE.md §7, §8, §9, §16, §18. You own emergency_rule_engine.py, ai_symptom_engine.py, specialty_mapper.py, the two rule/mapping YAML files, and routers/assessments.py. Current milestone: [TASKS]. The emergency rule engine is deterministic and must never depend on the LLM being available. Never let output imply a confirmed diagnosis. Flag if a rules.yaml threshold change needs clinical sign-off rather than making the change yourself."*

**C:** *"Read AAROGYAMP-REFERENCE.md §10, §11, §12, §13, §14. You own app/ (all of it, both patient and doctor roles). Current milestone: [TASKS]. While USE_MOCKS=true nothing may import from the network layer except core/api/. Always show the non-diagnostic disclaimer on assessment screens. Handle location-permission-denied and WebSocket-reconnect per §14."*

---

*Sync this file's checkboxes as work happens. When reality diverges from plan, update THIS doc — it's the shared brain for however many different AI assistants are helping build this.*
