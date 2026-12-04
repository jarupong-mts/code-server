# Helpers for reading and writing .env, sourced by the scripts in this folder.
# The file is never sourced itself, so the `$` characters in a bcrypt hash are
# not expanded.

ENV_FILE=${ENV_FILE:-.env}

# Value of KEY from .env without surrounding single quotes, empty when missing.
get() { sed -n "s/^$1=//p" "$ENV_FILE" | tail -n 1 | sed -e "s/^'//" -e "s/'\$//"; }

# Replace KEY=... (or append it) with a single-quoted value. Compose reads
# single-quoted values literally.
set_value() {
  local key=$1 value=$2 tmp
  tmp=$(mktemp "$ENV_FILE.XXXXXX")
  KEY="$key" VAL="'$value'" awk '
    BEGIN { k = ENVIRON["KEY"]; v = ENVIRON["VAL"]; done = 0 }
    index($0, k "=") == 1 { print k "=" v; done = 1; next }
    { print }
    END { if (!done) print k "=" v }
  ' "$ENV_FILE" > "$tmp"
  chmod 600 "$tmp"
  mv "$tmp" "$ENV_FILE"
  # Under sudo, keep .env owned by the user who ran it.
  [ -z "${SUDO_UID:-}" ] || chown "$SUDO_UID:$SUDO_GID" "$ENV_FILE"
}

# Compose project name: COMPOSE_PROJECT_NAME from .env, else the folder name
# normalized the way Compose does it (lowercase; a-z, 0-9, _ and - only).
project_name() {
  local name
  name=$(get COMPOSE_PROJECT_NAME)
  [ -n "$name" ] || name=$(basename "$(pwd -P)" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9_-')
  printf '%s\n' "$name"
}

# Directories of other checkouts that own containers in Compose project $1,
# one per line. Compose labels each container with the directory it ran in:
# this checkout's own path, or HOST_PROJECT_DIR when it ran on the host while
# this shell is inside code-server.
other_checkouts() {
  local out
  out=$(docker ps -a --filter "label=com.docker.compose.project=$1" \
    --format '{{.Label "com.docker.compose.project.working_dir"}}') || return 1
  printf '%s\n' "$out" | awk -v a="$(pwd -P)" -v b="${HOST_PROJECT_DIR:-}" 'NF && $0 != a && $0 != b' | sort -u
}

# Running containers outside Compose project $2 that publish host port $1,
# space-separated.
port_users() {
  local out
  out=$(docker ps --format '{{.Label "com.docker.compose.project"}}|{{.Names}}|{{.Ports}}') || return 1
  printf '%s\n' "$out" | awk -F'|' -v p="$2" -v port=":$1->" '$1 != p && index($3, port) { print $2 }' | paste -sd ' ' -
}
