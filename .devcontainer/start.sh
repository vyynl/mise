#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

export MIX_ENV=dev
export DEMO_MODE=true
export LLM_API_KEY="${LLM_API_KEY:-}"
export PORT=4000

if [ -n "${CODESPACE_NAME:-}" ]; then
  domain="${GITHUB_CODESPACES_PORT_FORWARDING_DOMAIN:-app.github.dev}"
  export PUBLIC_URL="https://${CODESPACE_NAME}-4000.${domain}"
else
  export PUBLIC_URL="${PUBLIC_URL:-http://localhost:4000}"
fi

if [ -f /tmp/mise-server.pid ] && kill -0 "$(cat /tmp/mise-server.pid)" 2>/dev/null; then
  kill "$(cat /tmp/mise-server.pid)" 2>/dev/null || true
  sleep 1
fi

echo "Seeding the demo household..."
if ! mix run priv/repo/demo_seeds.exs >/tmp/mise-seed.log 2>&1; then
  cat /tmp/mise-seed.log
  exit 1
fi

echo "Starting Mise at ${PUBLIC_URL}"
nohup mix phx.server >/tmp/mise-server.log 2>&1 &
echo $! >/tmp/mise-server.pid

(
  for _ in $(seq 1 60); do
    if curl -fsS http://127.0.0.1:4000/health >/dev/null 2>&1; then
      break
    fi
    sleep 1
  done

  if [ -n "${CODESPACE_NAME:-}" ] && command -v gh >/dev/null 2>&1; then
    gh codespace ports visibility 4000:public -c "$CODESPACE_NAME" >/dev/null 2>&1 || true
  fi
) >/tmp/mise-port.log 2>&1 &
