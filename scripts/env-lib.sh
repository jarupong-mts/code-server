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
}

# Stop unless the Docker CLI can talk to the daemon as the current user. Under
# sudo the scripts would record uid 0 and leave .env owned by root, so the fix
# is Docker access for this user, not sudo.
require_docker() {
  if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ]; then
    echo "Do not run this with sudo: code-server would run as root and .env would be owned by root." >&2
    echo "Give $SUDO_USER Docker access instead: sudo usermod -aG docker $SUDO_USER, then log out and back in." >&2
    exit 1
  fi
  local err user
  user=$(id -un 2>/dev/null) || user=$(id -u)
  if ! err=$(docker info 2>&1 >/dev/null); then
    echo "Cannot reach Docker as $user: $(printf '%s\n' "$err" | grep -m1 -i -e denied -e cannot -e error || printf '%s\n' "$err" | head -n 1)" >&2
    case "$err" in
      *"permission denied"*)
        echo "Add this user to the docker group: sudo usermod -aG docker $user" >&2
        echo "then log out and back in (or run: newgrp docker) and try again. Do not use sudo make." >&2 ;;
    esac
    exit 1
  fi
}
