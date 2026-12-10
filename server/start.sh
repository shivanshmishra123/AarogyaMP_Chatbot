#!/usr/bin/env bash
# AarogyaMP — one-command backend launcher.
#
# Usage:
#   ./start.sh                  # auto-detect NVIDIA GPU, default gemma3:4b
#   ./start.sh --model qwen2.5:7b
#   ./start.sh --cpu            # force CPU even if a GPU is present
#   ./start.sh --demo           # also seed synthetic demo doctors (never production)
#
# It prepares server/.env if missing, starts Postgres + Ollama + ntfy + API,
# waits for /health, and prints the endpoint.
set -euo pipefail

cd "$(dirname "$0")"

MODEL="${OLLAMA_MODEL:-gemma3:4b}"
USE_GPU="auto"
SEED_DEMO="0"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --model)
      MODEL="$2"
      shift 2
      ;;
    --cpu)
      USE_GPU="0"
      shift
      ;;
    --gpu)
      USE_GPU="1"
      shift
      ;;
    --demo)
      SEED_DEMO="1"
      shift
      ;;
    -h|--help)
      cat <<'EOF'
Usage:
  ./start.sh                  # auto-detect NVIDIA GPU, default gemma3:4b
  ./start.sh --model qwen2.5:7b
  ./start.sh --cpu            # force CPU even if a GPU is present
  ./start.sh --demo           # also seed synthetic demo doctors (never production)
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

if ! command -v docker >/dev/null 2>&1; then
  echo "Docker is required. Install Docker Engine/Desktop first." >&2
  exit 1
fi
if ! docker info >/dev/null 2>&1; then
  echo "Docker is installed but not running. Start Docker, then run this again." >&2
  exit 1
fi

# ── .env: create it once and replace placeholder secrets ──────────────────────
NEW_ENV="0"
if [[ ! -f .env ]]; then
  cp .env.example .env
  NEW_ENV="1"
  echo "Created server/.env from .env.example"
fi

rand_secret() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 24
  else
    date +%s%N | shasum -a 256 | cut -c1-48
  fi
}

set_env() {
  local key="$1" value="$2"
  awk -v k="$key" -v v="$value" '
    BEGIN { done = 0 }
    index($0, k "=") == 1 { print k "=" v; done = 1; next }
    { print }
    END { if (!done) print k "=" v }
  ' .env > .env.tmp && mv .env.tmp .env
}

if ! grep -q '^JWT_SECRET=' .env || grep -Eq '^JWT_SECRET=(CHANGE_ME_BEFORE_PRODUCTION|changeme|)$' .env; then
  set_env JWT_SECRET "$(rand_secret)"
  echo "Generated a strong JWT_SECRET in server/.env"
fi
if ! grep -q '^ADMIN_OPS_TOKEN=' .env || grep -Eq '^ADMIN_OPS_TOKEN=(CHANGE_ME_BEFORE_PRODUCTION|changeme|)$' .env; then
  set_env ADMIN_OPS_TOKEN "$(rand_secret)"
  echo "Generated a strong ADMIN_OPS_TOKEN in server/.env"
fi
if [[ "$NEW_ENV" == "1" ]]; then
  set_env POSTGRES_PASSWORD "$(rand_secret)"
fi

set_env OLLAMA_MODEL "$MODEL"
if ! grep -q '^LLM_MAX_TOKENS=' .env; then
  set_env LLM_MAX_TOKENS "800"
fi

export OLLAMA_MODEL="$MODEL"
echo "Model: $MODEL"

# ── GPU detection ─────────────────────────────────────────────────────────────
COMPOSE_FILES=(-f docker-compose.yml)
GPU_ACTIVE="0"

if [[ "$USE_GPU" != "0" ]]; then
  if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi >/dev/null 2>&1; then
    if docker info --format '{{json .Runtimes}}' 2>/dev/null | grep -qi nvidia; then
      COMPOSE_FILES+=(-f docker-compose.gpu.yml)
      GPU_ACTIVE="1"
    else
      echo "NVIDIA GPU found, but Docker's nvidia runtime is missing."
      echo "Install nvidia-container-toolkit; falling back to CPU for now."
    fi
  fi
fi

if [[ "$USE_GPU" == "1" && "$GPU_ACTIVE" != "1" ]]; then
  echo "GPU was requested but is not available to Docker." >&2
  exit 1
fi

if [[ "$GPU_ACTIVE" == "1" ]]; then
  echo "GPU: enabled"
else
  echo "GPU: not used (CPU mode; expect slower inference)"
fi

# ── Start ─────────────────────────────────────────────────────────────────────
docker compose "${COMPOSE_FILES[@]}" up -d --build

if [[ "$SEED_DEMO" == "1" ]]; then
  echo "Seeding synthetic demo doctors..."
  docker compose "${COMPOSE_FILES[@]}" --profile demo run --rm seed-doctors
fi

echo
echo "Waiting for the API..."
for _ in $(seq 1 60); do
  if curl -fsS --max-time 2 http://localhost:8000/health >/dev/null 2>&1; then
    echo "API is up."
    break
  fi
  sleep 2
done

echo
echo "Backend:  http://localhost:8000"
echo "Swagger:  http://localhost:8000/docs"
echo "ntfy:     http://localhost:8080"
echo
echo "First run downloads the model; watch it with:"
echo "  docker compose ${COMPOSE_FILES[*]} logs -f ollama-pull"
echo
echo "Benchmark it with:"
echo "  PYTHONPATH=server ./server/.venv/bin/python -m server.scripts.benchmark_ollama --model $MODEL --runs 5"
echo
echo "Stop with: ./stop.sh"
