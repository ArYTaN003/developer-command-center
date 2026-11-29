#!/usr/bin/env bash
# =============================================================================
# Developer Command Center — one-command local runner
#
#   ./scripts/run.sh            Build + start the full stack, wait for health,
#                               print the URLs.
#   ./scripts/run.sh --clean    Wipe volumes first (fresh DBs/queues/vectors).
#   ./scripts/run.sh --smoke     Start, then run the end-to-end smoke test.
#   ./scripts/run.sh --logs      Start, then follow logs (Ctrl-C to detach).
#   ./scripts/run.sh --down      Stop the stack and exit.
#   ./scripts/run.sh --help
#
# Brings up: 2x PostgreSQL, Redis, Qdrant, RabbitMQ, NGINX gateway + 4 services.
# =============================================================================
set -euo pipefail

# Always operate from the repo root (one level up from this script).
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

CLEAN=false; SMOKE=false; LOGS=false; DOWN=false
for arg in "$@"; do
  case "$arg" in
    -c|--clean) CLEAN=true ;;
    -s|--smoke) SMOKE=true ;;
    -l|--logs)  LOGS=true ;;
    -d|--down)  DOWN=true ;;
    -h|--help)  grep '^#' "$0" | grep -v '^#!' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg (try --help)"; exit 2 ;;
  esac
done

# --- compose command (plugin 'docker compose' or legacy 'docker-compose') ---
if docker compose version >/dev/null 2>&1; then DC="docker compose"
elif command -v docker-compose >/dev/null 2>&1; then DC="docker-compose"
else echo "ERROR: docker compose not found. Install Docker Desktop." >&2; exit 1; fi

# --- preflight: Docker daemon up? ---
if ! docker info >/dev/null 2>&1; then
  echo "ERROR: Docker daemon is not running. Start Docker Desktop and retry." >&2
  exit 1
fi

if $DOWN; then
  echo "== Stopping stack =="
  $DC down
  exit 0
fi

# --- .env is OPTIONAL. Without it, Compose uses built-in defaults and every
#     external call (Claude, GitHub) falls back to a local stub, so the stack
#     still runs end-to-end. We deliberately do NOT auto-copy .env.example: its
#     PLACEHOLDER_* DB passwords would mismatch any Postgres volume already
#     initialized with the defaults -> InvalidPasswordError (see CLAUDE.md §6).
if [ ! -f .env ]; then
  echo "== No .env -> running in stub mode with built-in defaults =="
  echo "   For real Claude/GitHub keys: cp .env.example .env, set values, then re-run with --clean."
fi

if $CLEAN; then
  echo "== Clean start: removing volumes =="
  $DC down -v
fi

echo "== Building and starting the stack =="
$DC up -d --build

# --- wait for the API to be healthy through the gateway ---
echo "== Waiting for services to become healthy =="
deadline=$(( $(date +%s) + 180 ))
services="github rag reviews notify"
while :; do
  ok=true
  for p in $services; do
    curl -fsS --max-time 3 "http://localhost:8080/api/${p}/health" >/dev/null 2>&1 || ok=false
  done
  $ok && break
  if [ "$(date +%s)" -ge "$deadline" ]; then
    echo "WARNING: not all services became healthy within 180s. Current status:" >&2
    $DC ps
    echo "Check logs with:  $DC logs -f <service>" >&2
    exit 1
  fi
  sleep 3
done

echo
echo "✅ Developer Command Center is up:"
echo "   Dashboard / API : http://localhost:8080/"
echo "   RabbitMQ UI      : http://localhost:15672   (guest / guest)"
echo "   Stop it with     : ./scripts/run.sh --down   (add nothing to keep data)"
echo

if $SMOKE; then
  echo "== Running smoke test =="
  ./scripts/smoke-test.sh
fi

if $LOGS; then
  echo "== Following logs (Ctrl-C to detach; stack keeps running) =="
  $DC logs -f
fi
