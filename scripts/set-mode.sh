#!/usr/bin/env bash
# Records in .env how code-server is reached, so every later `make` and
# `docker compose` run uses the same compose files.
#
#   set-mode.sh direct PORT [BIND_IP]  publish code-server on BIND_IP:PORT
#   set-mode.sh traefik                route it through Traefik at /code/
#
# Only .env changes; run `make up` (from the host) to apply it.
set -euo pipefail

cd "$(dirname "$0")/.."
. scripts/env-lib.sh

if [ ! -f "$ENV_FILE" ]; then
  install -m 600 .env.example "$ENV_FILE"
  echo "Created $ENV_FILE from .env.example"
fi

usage() { echo "Usage: $0 direct PORT [BIND_IP] | $0 traefik" >&2; exit 1; }

case "${1:-}" in
  direct)
    port=${2:-}
    bind_ip=${3:-$(get CODE_SERVER_BIND_IP)}
    bind_ip=${bind_ip:-0.0.0.0}
    case "$port" in
      '') echo "Give the port, e.g. make direct PORT=18090" >&2; exit 1 ;;
      *[!0-9]*) echo "Port must be a number: $port" >&2; exit 1 ;;
    esac
    if [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
      echo "Port must be between 1 and 65535: $port" >&2; exit 1
    fi
    # Another container publishing the port would make code-server fail to
    # start. This project's own code-server may already hold it.
    require_docker
    project=$(basename "$(pwd -P)")
    if ! running=$(docker ps --format '{{.Label "com.docker.compose.project"}}/{{.Label "com.docker.compose.service"}} {{.Names}} {{.Ports}}'); then
      echo "Cannot list containers to check port $port; .env is unchanged." >&2
      exit 1
    fi
    taken=$(printf '%s\n' "$running" \
      | awk -v self="$project/code-server" '$1 != self' \
      | grep -E "[:]$port->" || true)
    if [ -n "$taken" ]; then
      echo "Port $port is already published by: $(echo "$taken" | awk '{print $2}' | paste -sd ' ')" >&2
      exit 1
    fi
    set_value CODE_SERVER_BIND_IP "$bind_ip"
    set_value CODE_SERVER_PORT "$port"
    set_value COMPOSE_FILE "compose.yaml:compose.direct.yaml"
    echo "code-server: direct on $bind_ip:$port. Run make up from the host to apply."
    ;;
  traefik)
    set_value COMPOSE_FILE "compose.yaml"
    echo "code-server: through Traefik at /code/. Run make up from the host to apply."
    ;;
  *) usage ;;
esac
