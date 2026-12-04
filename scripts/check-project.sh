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
#   CODE_SERVER_SUBNET,   subnets of the default and t3 networks. One that
#   CODE_SERVER_T3_SUBNET overlaps another network or an office LAN
#                         (LAN_SUBNETS) is replaced by the next free
#                         10.250.N.0/24.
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

# --- Subnets ----------------------------------------------------------------
# Every network of this project gets a fixed subnet. Left to Docker, a new
# network takes the next free 172.x.0.0/16, which on this host is an office
# LAN: the host then routes replies for that whole LAN into the bridge, and
# nobody there can reach the server at all.
lan_subnets=$(get LAN_SUBNETS)
lan_subnets=${lan_subnets:-172.16.0.0/16 172.18.0.0/16 172.20.0.0/16 172.29.0.0/16}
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

# What subnet $1 for network $2 would overlap: a LAN, a subnet already chosen
# for another network of this project, or another Docker network. Empty when
# it is free.
chosen=
subnet_conflict() {
  local s net subs
  for s in $lan_subnets; do
    if overlaps "$1" "$s"; then echo "LAN $s"; return; fi
  done
  for s in $chosen; do
    if overlaps "$1" "$s"; then echo "this project's other network ($s)"; return; fi
  done
  while IFS='|' read -r net subs; do
    [ -n "$net" ] && [ "$net" != "$2" ] || continue
    for s in $subs; do
      if overlaps "$1" "$s"; then echo "network $net ($s)"; return; fi
    done
  done <<< "$nets"
}

# Settle .env key $1, the subnet of network $2: the value in .env, else the
# subnet that network already has, else $3. A conflicting one is replaced by
# the next free 10.250.N.0/24.
pick_subnet() {
  local key=$1 net=$2 subnet why candidate= i
  subnet=$(get "$key")
  if [ -z "$subnet" ]; then
    subnet=$(printf '%s\n' "$nets" | awk -F'|' -v n="$net" '$1 == n { split($2, s, " "); print s[1] }')
    case "$subnet" in *.*/*) ;; *) subnet=$3 ;; esac
  fi
  [[ "$subnet" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$ ]] \
    || die "$key=$subnet in $ENV_FILE is not an IPv4 CIDR such as 10.250.0.0/24."
  why=$(subnet_conflict "$subnet" "$net")
  if [ -n "$why" ]; then
    for i in $(seq 0 255); do
      if [ -z "$(subnet_conflict "10.250.$i.0/24" "$net")" ]; then candidate="10.250.$i.0/24"; break; fi
    done
    [ -n "$candidate" ] || die "$key=$subnet overlaps $why, and 10.250.0-255.0/24 are all taken; set $key in $ENV_FILE."
    echo "$key=$subnet overlaps $why; this checkout now uses $candidate."
    subnet=$candidate
  fi
  [ "$(get "$key")" = "$subnet" ] || set_value "$key" "$subnet"
  chosen="$chosen $subnet"
}

pick_subnet CODE_SERVER_SUBNET "${name}_default" 10.250.0.0/24
pick_subnet CODE_SERVER_T3_SUBNET "${name}_t3" 10.250.1.0/24

# Networks of other projects are not changed here, but are worth knowing about.
lan_hits=$(while IFS='|' read -r net subs; do
  for s in $subs; do
    for l in $lan_subnets; do
      if overlaps "$s" "$l"; then echo "$net ($s)"; fi
    done
  done
done <<< "$nets" | sort -u | paste -sd ' ' -)
if [ -n "$lan_hits" ]; then
  echo "Warning: these Docker networks overlap LAN_SUBNETS, so clients on those LANs cannot reach this host: $lan_hits" >&2
fi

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
echo "Compose project '$name', subnets$chosen: no clash with other checkouts or LAN_SUBNETS."
