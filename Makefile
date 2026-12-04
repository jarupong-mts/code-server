SHELL := /bin/bash
COMPOSE := docker compose

# Host path of this project. Compose resolves bind mounts on the Docker host, so
# from inside code-server this must be the host path, not /home/coder/project.
# Taken from the command line or environment first. On the host it is otherwise
# this checkout, whatever .env says (a .env copied from another checkout would
# name that one); inside a container (/.dockerenv exists) it comes from
# HOST_PROJECT_DIR in .env, which scripts/check-project.sh verifies.
ifeq ($(wildcard /.dockerenv),)
HOST_PROJECT_DIR ?= $(CURDIR)
else
HOST_PROJECT_DIR ?= $(shell sed -n 's/^HOST_PROJECT_DIR=//p' .env 2>/dev/null | tail -n 1 | tr -d "\"'")
endif
export HOST_PROJECT_DIR

# Rebuild the shared image and (re)create only the T3 Code services. t3code has
# no build section of its own, so the image is built via the code-server service;
# the running code-server container keeps its old image until it is recreated.
T3_UP := CODE_SERVER_HOME_PATH=$(HOST_PROJECT_DIR)/data/home $(COMPOSE) build code-server \
	&& CODE_SERVER_HOME_PATH=$(HOST_PROJECT_DIR)/data/home $(COMPOSE) up -d --no-deps --build t3-auth t3code

.PHONY: up t3-up orca-up t3-password check-host-dir check-project direct traefik \
	orca-user orca-users-up orca-user-link orca-user-down orca-users

check-host-dir:
	@test -n "$(HOST_PROJECT_DIR)" || { echo "Inside a container, set HOST_PROJECT_DIR to this project's host path." >&2; exit 1; }

# Keeps a second checkout on this host from taking over this one's containers:
# picks a free Compose project name and subnet, checks ports and HOST_PROJECT_DIR.
# `make up` runs it through setup-env.sh.
check-project: check-host-dir
	@scripts/check-project.sh

# First-time or repeat deploy: prompt for missing secrets in .env, then build
# and start the whole stack. Running this from inside code-server recreates
# code-server itself, so use t3-up for T3-only changes.
up: check-host-dir
	scripts/setup-env.sh
	CODE_SERVER_HOME_PATH=$(HOST_PROJECT_DIR)/data/home $(COMPOSE) up -d --build

# Choose how code-server is reached; only .env changes, `make up` applies it.
# PORT and BIND_IP count only when given on the command line, so a PORT
# variable in the shell environment is not picked up by accident:
#   make direct PORT=18090 [BIND_IP=100.64.0.10]
#   make traefik
direct:
	scripts/set-mode.sh direct "$(if $(filter command line,$(origin PORT)),$(PORT))" "$(if $(filter command line,$(origin BIND_IP)),$(BIND_IP))"

traefik:
	scripts/set-mode.sh traefik

t3-up: check-project
	$(T3_UP)

# Same as t3-up, for Orca.
orca-up: check-project
	CODE_SERVER_HOME_PATH=$(HOST_PROJECT_DIR)/data/home $(COMPOSE) build code-server \
	&& CODE_SERVER_HOME_PATH=$(HOST_PROJECT_DIR)/data/home $(COMPOSE) up -d --no-deps orca

# One Orca per person (see compose.orca.yaml). NAME and PORT count only when
# given on the command line; PORT is needed the first time, then remembered:
#   make orca-user NAME=alice PORT=6769   create or update alice's Orca
#   make orca-user-link NAME=alice        print alice's pairing link
#   make orca-user-down NAME=alice        stop it; data/orca/alice/ stays
#   make orca-users                       list everyone
#   make orca-users-up                    recreate all, e.g. after orca-up
ORCA_NAME = $(if $(filter command line,$(origin NAME)),$(NAME))
ORCA_USER_PORT = $(if $(filter command line,$(origin PORT)),$(PORT))

orca-user: check-host-dir
	scripts/orca-user.sh up "$(ORCA_NAME)" "$(ORCA_USER_PORT)"

orca-users-up: check-host-dir
	scripts/orca-user.sh up-all

orca-user-link: check-host-dir
	@scripts/orca-user.sh link "$(ORCA_NAME)"

orca-user-down: check-host-dir
	scripts/orca-user.sh down "$(ORCA_NAME)"

orca-users: check-host-dir
	@scripts/orca-user.sh list

# Prompt for a new T3 password, store its bcrypt hash in .env, then apply it.
t3-password: check-project
	@set -euo pipefail; \
	user=$$(sed -n 's/^T3_USER=//p' .env); user=$${user:-admin}; \
	grep -q '^T3_PASSWORD_HASH=' .env || { echo "T3_PASSWORD_HASH is not set in .env" >&2; exit 1; }; \
	read -r -s -p "New password for $$user: " pw; echo; \
	[ -n "$$pw" ] || { echo "Empty password; nothing changed" >&2; exit 1; }; \
	hash=$$(printf '%s\n' "$$pw" | docker run --rm -i httpd:2.4-alpine htpasswd -niB "$$user" | cut -d: -f2-); \
	case "$$hash" in '$$2y$$'*) ;; *) echo "Could not generate a bcrypt hash" >&2; exit 1 ;; esac; \
	umask 077; \
	awk -v h="$$hash" 'BEGIN { q = sprintf("%c", 39) } /^T3_PASSWORD_HASH=/ { print "T3_PASSWORD_HASH=" q h q; next } { print }' .env > .env.new; \
	cat .env.new > .env; rm -f .env.new; \
	echo "Updated T3_PASSWORD_HASH in .env"; \
	$(T3_UP)
