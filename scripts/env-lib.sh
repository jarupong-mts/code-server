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
