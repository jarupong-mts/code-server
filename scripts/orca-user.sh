#!/usr/bin/env bash
# One Orca per person, each from compose.orca.yaml as Compose project
# orca-<name>, with its data under data/orca/<name>/:
#   home/     mounted at /home/coder (agent logins, git config, Orca state)
#   project/  mounted at /home/coder/project
#   orca.env  the person's port, so later commands need only the name
#
#   orca-user.sh up NAME [PORT]  create or update NAME's Orca (PORT is
#                                required the first time, or to change it)
#   orca-user.sh up-all          recreate every person's Orca, e.g. after
#                                the image was rebuilt
#   orca-user.sh link NAME       print NAME's pairing link
#   orca-user.sh down NAME       stop and remove NAME's container; data stays
#   orca-user.sh list            show every person, port and status
set -euo pipefail

cd "$(dirname "$0")/.."
. scripts/env-lib.sh

: "${HOST_PROJECT_DIR:?Set HOST_PROJECT_DIR (run this through make)}"
export HOST_PROJECT_DIR
# Only orca.env may set these; a stray value in the shell would win over it.
unset ORCA_USER ORCA_PORT

usage() {
  echo "Usage: $0 up NAME [PORT] | up-all | link NAME | down NAME | list" >&2
  exit 1
}

check_name() {
  case "$1" in
    '') echo "Give the person's name, e.g. NAME=alice" >&2; exit 1 ;;
    *[!a-z0-9-]* | -*) echo "Name must use a-z, 0-9 and '-' only: $1" >&2; exit 1 ;;
  esac
}

compose() {
  local name=$1; shift
  docker compose -p "orca-$name" -f compose.orca.yaml \
    --env-file .env --env-file "data/orca/$name/orca.env" "$@"
}

saved_port() {
  sed -n 's/^ORCA_PORT=//p' "data/orca/$1/orca.env" 2>/dev/null || true
}

up() {
  local name=$1 port=${2:-} dir="data/orca/$1"
  check_name "$name"
  if [ -z "$port" ]; then
    port=$(saved_port "$name")
    [ -n "$port" ] || { echo "First start of $name: give the port, e.g. PORT=6769" >&2; exit 1; }
  fi
  case "$port" in
    *[!0-9]*) echo "Port must be a number: $port" >&2; exit 1 ;;
  esac
  # Another person's saved port would clash as soon as both are running.
  local other
  for other in data/orca/*/orca.env; do
    [ -f "$other" ] && [ "$other" != "$dir/orca.env" ] || continue
    if [ "$(sed -n 's/^ORCA_PORT=//p' "$other")" = "$port" ]; then
      echo "Port $port already belongs to $(basename "$(dirname "$other")")" >&2
      exit 1
    fi
  done
  # orca-<name> is one Compose project per host, so another checkout of this
  # repository may already run it; `up` would take over that container.
  local others users
  others=$(other_checkouts "orca-$name" | paste -sd ' ' -)
  if [ -n "$others" ]; then
    echo "orca-$name belongs to another checkout ($others); choose another NAME." >&2
    exit 1
  fi
  users=$(port_users "$port" "orca-$name")
  if [ -n "$users" ]; then
    echo "Port $port is already published by: $users" >&2
    exit 1
  fi
  # Created here, not by Docker, which would make missing mount sources
  # root-owned and unwritable for the container user.
  mkdir -p "$dir/home" "$dir/project"
  printf 'ORCA_USER=%s\nORCA_PORT=%s\n' "$name" "$port" > "$dir/orca.env"
  compose "$name" up -d
  echo "Orca for $name is on port $port. Pairing link: make orca-user-link NAME=$name"
}

case "${1:-}" in
  up) up "${2:-}" "${3:-}" ;;
  up-all)
    for env in data/orca/*/orca.env; do
      [ -f "$env" ] || continue
      up "$(basename "$(dirname "$env")")"
    done
    ;;
  link)
    check_name "${2:-}"
    url=$(compose "$2" logs orca 2>/dev/null | grep -o 'Web client URL.*' | tail -n 1)
    [ -n "$url" ] || { echo "No pairing link yet; is orca-$2 running? Try again in a few seconds." >&2; exit 1; }
    echo "$url"
    ;;
  down)
    check_name "${2:-}"
    compose "$2" down
    echo "Stopped orca-$2. Its data stays in data/orca/$2/."
    ;;
  list)
    for env in data/orca/*/orca.env; do
      [ -f "$env" ] || continue
      name=$(basename "$(dirname "$env")")
      status=$(docker ps -a --filter "label=com.docker.compose.project=orca-$name" --format '{{.Status}}' | head -n 1)
      printf '%-16s port %-6s %s\n' "$name" "$(saved_port "$name")" "${status:-not created}"
    done
    ;;
  *) usage ;;
esac
