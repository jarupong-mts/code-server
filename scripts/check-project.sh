#!/usr/bin/env bash
# Runs before every deploy (make up, t3-up, orca-up). Several checkouts of
# this repository can share one Docker host, for example a second copy that
# publishes code-server directly on another port. Whatever they share by name
# or number lets one silently take over or break the other, so this checks
# each of these in .env, and fixes it where that is safe:
#
#   HOST_PROJECT_DIR      must be this checkout, or the bind mounts would use
#                         another checkout's data (a copied .env). On the host
#                         it is corrected; inside code-server it is an error.
#   COMPOSE_PROJECT_NAME  Compose finds containers by project name, which
#                         defaults to the folder name, so a second checkout
#                         also named code-server would recreate the first
#                         one's containers. A name another checkout uses is
#                         replaced by the next free <name>-2, <name>-3, ...
#   CODE_SERVER_SUBNET    subnet of the default network. One another network
#                         overlaps is replaced by the next free 10.250.N.0/24.
#   T3_PORT, ORCA_PORT,   must not be published by another project. People
#   CODE_SERVER_PORT      use these addresses, so they are not changed here.
#   Traefik at /code/     only one checkout can be routed there.
set -euo pipefail

cd "$(dirname "$0")/.."
. scripts/env-lib.sh

die() { echo "$*" >&2; exit 1; }
[ -f "$ENV_FILE" ] || die "No $ENV_FILE yet; run make up first."
docker ps -q >/dev/null || die "Cannot reach Docker to check for other checkouts."

here=$(pwd -P)

# --- HOST_PROJECT_DIR -------------------------------------------------------
if [ ! -f /.dockerenv ]; then
  host_dir=${HOST_PROJECT_DIR:-$here}
  [ "$(cd "$host_dir" 2>/dev/null && pwd -P)" = "$here" ] \
    || die "HOST_PROJECT_DIR=$host_dir is not this checkout ($here)."
  saved=$(get HOST_PROJECT_DIR)
  if [ -n "$saved" ] && [ "$saved" != "$here" ]; then
    echo "HOST_PROJECT_DIR in $ENV_FILE pointed to $saved, another checkout; now $here."
    set_value HOST_PROJECT_DIR "$here"
  fi
else
  host_dir=${HOST_PROJECT_DIR:-$(get HOST_PROJECT_DIR)}
  [ -n "$host_dir" ] || die "Inside a container, set HOST_PROJECT_DIR to this project's host path."
  # The host path is only visible to the daemon, so look for a file created
  # here through a container that mounts it.
  marker=".host-dir-check.$$"
  : > "$marker"
  trap 'rm -f "$marker"' EXIT
  docker run --rm --mount "type=bind,source=$host_dir,target=/checkout,readonly" \
      httpd:2.4-alpine test -f "/checkout/$marker" >/dev/null 2>&1 \
    || die "HOST_PROJECT_DIR=$host_dir is not this checkout on the host (copied from another .env?). Set it to this checkout's host path."
  rm -f "$marker"
fi
export HOST_PROJECT_DIR=$host_dir

# --- COMPOSE_PROJECT_NAME ---------------------------------------------------
name=$(project_name)
[ -n "$name" ] || die "Cannot derive a Compose project name from $here; set COMPOSE_PROJECT_NAME in $ENV_FILE."
base=$name
taken=$(other_checkouts "$name" | paste -sd ' ' -)
n=1
while [ -n "$(other_checkouts "$name")" ]; do
  n=$((n + 1))
  name="$base-$n"
done
if [ -n "$taken" ]; then
  echo "Compose project '$base' belongs to another checkout ($taken); this one is now '$name'."
fi
# Saved even when unchanged, so renaming the folder later keeps the project.
[ "$(get COMPOSE_PROJECT_NAME)" = "$name" ] || set_value COMPOSE_PROJECT_NAME "$name"

# --- CODE_SERVER_SUBNET -----------------------------------------------------
own_net="${name}_default"
nets=$(docker network ls -q | xargs -r docker network inspect \
  --format '{{.Name}}|{{range .IPAM.Config}}{{.Subnet}} {{end}}')

ip2int() { local IFS=.; set -- $1; echo $(( ($1 << 24) + ($2 << 16) + ($3 << 8) + $4 )); }

# Succeeds when IPv4 CIDRs $1 and $2 overlap; IPv6 never does.
overlaps() {
  case "$1$2" in *:*) return 1 ;; esac
  local len=${1#*/} other=${2#*/} mask
  [ "$other" -lt "$len" ] && len=$other
  mask=$(( len == 0 ? 0 : (0xFFFFFFFF << (32 - len)) & 0xFFFFFFFF ))
  [ $(( $(ip2int "${1%/*}") & mask )) -eq $(( $(ip2int "${2%/*}") & mask )) ]
}

# Name of another network whose subnet overlaps $1, if any.
subnet_user() {
  local net subs s
  while IFS='|' read -r net subs; do
    [ -n "$net" ] && [ "$net" != "$own_net" ] || continue
    for s in $subs; do
      if overlaps "$1" "$s"; then echo "$net"; return; fi
    done
  done <<< "$nets"
}

subnet=$(get CODE_SERVER_SUBNET)
if [ -z "$subnet" ]; then
  # Keep the subnet this project's network already has.
  subnet=$(printf '%s\n' "$nets" | awk -F'|' -v n="$own_net" '$1 == n { split($2, s, " "); print s[1] }')
  case "$subnet" in *.*) ;; *) subnet=10.250.0.0/24 ;; esac
fi
[[ "$subnet" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$ ]] \
  || die "CODE_SERVER_SUBNET=$subnet in $ENV_FILE is not an IPv4 CIDR such as 10.250.0.0/24."
user=$(subnet_user "$subnet")
if [ -n "$user" ]; then
  for i in $(seq 0 255); do
    candidate="10.250.$i.0/24"
    [ -n "$(subnet_user "$candidate")" ] || break
    candidate=
  done
  [ -n "$candidate" ] || die "Subnet $subnet is used by network $user and 10.250.0-255.0/24 are all taken; set CODE_SERVER_SUBNET in $ENV_FILE."
  echo "Subnet $subnet is used by network $user; this checkout now uses $candidate."
  subnet=$candidate
fi
[ "$(get CODE_SERVER_SUBNET)" = "$subnet" ] || set_value CODE_SERVER_SUBNET "$subnet"

# --- Ports and Traefik ------------------------------------------------------
failed=
check_port() {
  local key=$1 port=$2 users next
  users=$(port_users "$port" "$name")
  [ -n "$users" ] || return 0
  next=$port
  while [ -n "$(port_users "$next" "$name")" ]; do next=$((next + 1)); done
  echo "$key=$port is already published by: $users. Set $key in $ENV_FILE to a free port, e.g. $next." >&2
  failed=1
}
t3_port=$(get T3_PORT); orca_port=$(get ORCA_PORT); code_port=$(get CODE_SERVER_PORT)
check_port T3_PORT "${t3_port:-3773}"
check_port ORCA_PORT "${orca_port:-6768}"

mode=$(get COMPOSE_FILE)
case "$mode" in
  *compose.direct.yaml*)
    check_port CODE_SERVER_PORT "${code_port:-8080}"
    ;;
  compose.yaml)
    routed=$(docker ps -a --filter label=traefik.enable=true \
        --filter label=traefik.http.routers.code-server.rule \
        --format '{{.Label "com.docker.compose.project"}}|{{.Names}}' \
      | awk -F'|' -v p="$name" '$1 != p { print $2 }' | paste -sd ' ' -)
    if [ -n "$routed" ]; then
      echo "Traefik already routes /code/ to $routed from another checkout. Publish this one directly instead: make direct PORT=..." >&2
      failed=1
    fi
    ;;
esac

[ -z "$failed" ] || exit 1
echo "Compose project '$name', subnet $subnet: no clash with other checkouts."
