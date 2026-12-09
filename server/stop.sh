#!/usr/bin/env bash
# AarogyaMP — stop the backend stack (and remove the GPU override if it was used).
set -euo pipefail
cd "$(dirname "$0")"

COMPOSE_FILES=(-f docker-compose.yml)
if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi >/dev/null 2>&1; then
  if docker info --format '{{json .Runtimes}}' 2>/dev/null | grep -qi nvidia; then
    COMPOSE_FILES+=(-f docker-compose.gpu.yml)
  fi
fi

docker compose "${COMPOSE_FILES[@]}" down
