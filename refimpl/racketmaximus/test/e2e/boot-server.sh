#!/usr/bin/env bash
# Boot a fresh Telemachus server on a temp DB for the e2e run. Playwright's
# webServer runs this and tears it down. Points at ollama if present so chat /
# agent / translate screenshots show real model output; falls back otherwise.
set -e
cd "$(dirname "$0")/../.."                 # -> refimpl/racketmaximus (impl root)
export PLTCOLLECTS="$(pwd)/pkgs:"
# A test run uses the SHIPPED plugin set. These are unset rather than merely
# unused: a developer working on a downstream plugin exports them in their own
# shell, and an inherited value would put someone else's plugin — and its load
# failure, since PLTCOLLECTS is reset just above — into this suite's assertions.
unset TMACH_PLUGINS TMACH_PLUGINS_LINKS TELEMACHUS_PLUGINS TELEMACHUS_PLUGINS_LINKS
# The MCP and sandboxed-plugin FIXTURES are opt-in (they used to load from
# mcp.json/oop.json by default, on every instance), and this suite asserts on
# them, so it names them.
export TMACH_MCP="$(pwd)/mcp.example.json" TMACH_OOP="$(pwd)/oop.example.json"
# Refuse a port somebody else is on. Playwright's webServer polls for readiness
# and would happily attach to a FOREIGN server, running the tour against an
# instance this script did not boot.
if [ -n "${PORT:-}" ] && bash -c "exec 3<>/dev/tcp/127.0.0.1/$PORT" >/dev/null 2>&1; then
  echo "port $PORT is already in use — set PORT=<free port>" >&2
  exit 1
fi
: "${E2E_DATA_DIR:=$(mktemp -d)}"
export TMACH_DATA_DIR="$E2E_DATA_DIR"
export DATABASE_URL="sqlite:///$E2E_DATA_DIR/e2e.db"
export TMACH_BIND=127.0.0.1
# A demo federated executor so the Admin › Compute table has something to show
# (it is only listed, never called — no second endpoint required).
export TMACH_EXECUTORS="${TMACH_EXECUTORS:-$PWD/test/e2e/executors.example.json}"
# The model is inherited from the environment (run.sh sets it when a local ollama
# is reachable). With none set the server uses its deterministic fallback, so the
# tour still passes on CI runners that have no GPU/model.
export TMACH_CHECK_RESPONSES="${TMACH_CHECK_RESPONSES:-$(mktemp)}"   # answers are held to their declared shape
exec racket server/main.rkt
