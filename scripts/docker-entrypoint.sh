#!/bin/sh
set -eu

# The upstream image provides fixuid specifically so an arbitrary Compose
# user can become the coder account and use its passwordless sudo rule.
eval "$(fixuid -q)"

runtime_uid="$(id -u)"
runtime_gid="$(id -g)"

# Docker creates missing bind-mount source directories as root, so the mount
# roots themselves always need the runtime owner.
sudo mkdir -p /home/coder/.local /home/coder/.config /home/coder/project
sudo chown "$runtime_uid:$runtime_gid" /home/coder /home/coder/project
sudo mkdir -p /home/coder/.t3
sudo chown -R "$(id -u):$(id -g)" /home/coder/.t3
mkdir -p /home/coder/.t3/userdata/logs
test -w /home/coder/.t3/userdata/logs

repair_tree() {
    tree_path="$1"

    # Avoid a recursive chown on every restart when the tree is already owned
    # by the runtime user.  -xdev keeps the check inside the bind mount.
    if sudo find "$tree_path" -xdev \
        \( ! -uid "$runtime_uid" -o ! -gid "$runtime_gid" \) \
        -print -quit | grep -q .; then
        echo "Preparing writable directory tree: $tree_path"
        sudo chown -R "$runtime_uid:$runtime_gid" "$tree_path"
    fi
}

# These trees belong to code-server alone and are cheap to check.
repair_tree /home/coder/.local
repair_tree /home/coder/.config

# The workspace usually holds every project, including files that other
# containers own on purpose (an Airflow logs directory with group root, say).
# Checking it means walking every node_modules and .venv, and one such file
# triggers a chown of the whole tree: that took ~16 minutes per start and
# undid the other containers' ownership. Opt in only to fix files left behind
# by root, ideally once, then turn it back off.
case "${FIX_WORKSPACE_OWNERSHIP:-false}" in
    true | 1 | yes) repair_tree /home/coder/project ;;
esac

# The upstream entrypoint runs fixuid harmlessly a second time, applies
# DOCKER_USER, executes setup hooks, and starts code-server under dumb-init.
exec /usr/bin/entrypoint.sh "$@"
