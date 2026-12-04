# code-server with Docker Compose

This deploys a custom code-server image based on the official container, with
Python, Node.js/npm, uv, Claude Code, Codex CLI, Pi coding agent, and common
development utilities. Settings, CLI credentials, extensions, Git config, and
the workspace persist on the host.

## Quick start

1. Install Docker Engine/Desktop with the Compose plugin.
2. Build and start everything (on Linux/macOS/WSL):

   ```sh
   make up
   docker compose ps
   ```

   On first run `make up` creates `.env` from `.env.example`. It asks how
   code-server should be reached:

   - **Through Traefik (default):** code-server joins the `proxy` network and
     is served at `/code/`. A running Traefik is required.
   - **Direct:** code-server publishes `CODE_SERVER_PORT` on
     `CODE_SERVER_BIND_IP` (default `0.0.0.0`, so `http://<server-ip>:<port>/`).
     This is plain HTTP, so the password crosses the network unencrypted; use a
     VPN such as Tailscale or an SSH tunnel for access from outside the office.

   The answer is saved as `COMPOSE_FILE` in `.env`, so every later `make` and
   `docker compose` run uses the same mode. To set or change it without the
   prompt, run one of these, then `make up` from the host:

   ```sh
   make direct PORT=18090                    # BIND_IP=100.64.0.10 to limit it to one interface
   make traefik
   ```

   A second checkout of this repository on the same host (another copy, for
   example published directly on another port) gets its own Compose project
   name, network subnet and ports, so it does not take over this one; see
   [Several checkouts on one host](#several-checkouts-on-one-host).

   Then it prompts for the code-server password and the T3 Code login (username and password).
   Secrets are typed into the prompt, not written to the shell history, and the
   T3 password is stored only as a bcrypt hash. It also creates the external
   `proxy` network if it is missing. Re-running it only prompts for values that
   are still unset.

   If your user is not in the `docker` group, run the make targets with
   `sudo` (e.g. `sudo make up`); `.env` stays owned by you and code-server
   still runs as your uid.

   Inside code-server, `make up` recreates code-server itself, so run it from
   the host, or pass the host path of this project explicitly:
   `HOST_PROJECT_DIR=/path/on/host/code-server make up`. Setup records it as
   `HOST_PROJECT_DIR` in `.env` (when run on the host), and `make` reads it from
   there, so `make t3-up` then works from inside code-server as is.

   Manual alternative (for example on PowerShell): copy `.env.example` to
   `.env`, set `CODE_SERVER_PASSWORD`, `T3_USER`, and `T3_PASSWORD_HASH`, then
   run `docker network create proxy` and `docker compose up -d --build`.

4. Ensure Traefik is running on the external `proxy` network, then open
   <http://127.0.0.1:18080/code/> and sign in with `CODE_SERVER_PASSWORD`.

On startup, the image automatically prepares the home/workspace mount roots
and repairs files under `~/.local` and `~/.config` that are owned by another
UID, including directories that Docker or a deployment step previously created
as root. Nested files in the workspace are left alone by default: it usually
holds every project, some with files other containers own on purpose, and
walking and re-owning all of it can take many minutes per start. Set
`FIX_WORKSPACE_OWNERSHIP=true` in `.env` to repair the workspace too, for
example once after root left files behind, then set it back. The preparation
step uses the upstream image's passwordless sudo configuration; setup hooks and
code-server continue to run as the unprivileged `coder` account. No host-side
`mkdir`, `chown`, or sudo access is required.

The default runtime identity is `1000:1000`. This is enough for code-server to
work on any normal local bind mount. `make up` sets `CODE_SERVER_UID` to the
deploying user's uid and `CODE_SERVER_GID` to the group that owns the Docker
socket as seen from a container, then saves both in `.env`. Set them by hand in
`.env` only to override that. The startup repair remains automatic either way.

The service is reachable through Traefik at the `/code/` path and is attached
to the external Docker network named `proxy`. The Compose file does not publish
the code-server port to the host; Traefik connects to the container on port
`8080` and strips the `/code` prefix. Keep the trailing slash in the URL.
For non-local access, configure HTTPS/TLS and authentication in Traefik.

The first startup installs the configured missing extensions and creates the
default `CODE_SERVER_THEME`. Both are stored under `data/home`, so normal
container recreation does not remove them. Change `VSCODE_EXTENSIONS` in
`.env` to add more comma-separated extension IDs; the bootstrap only adds
missing extensions and does not remove existing ones.

## Operations

The image includes Codex in `/usr/local`, and npm installs global packages for
the `coder` user under `/home/coder/.local`. To update Codex without sudo, run:

```sh
npm install -g @openai/codex@latest
hash -r
codex --version
```

Restart Codex to use the new version. User-installed global packages persist in
`data/home` and take precedence over the versions bundled in the image, including
after a rebuild. To use a newly pinned `CODEX_CLI_VERSION` from the image instead,
remove the user-installed Codex with `npm uninstall -g @openai/codex`.
This npm prefix also applies to other global npm installations by `coder`.

```sh
# Follow logs
docker compose logs -f code-server

# Stop/start without deleting persistent data
docker compose down
docker compose up -d

# Refresh all latest images and tools, then recreate. --no-cache is needed for
# `latest` npm/T3 versions: their build args do not change, so cached layers
# would be reused. It also skips the apt/npm cache mounts, so this is a full
# rebuild. To update only the agents, set new CLAUDE_CODE_VERSION /
# CODEX_CLI_VERSION / T3CODE_VERSION values in .env instead and run the normal
# build; just that stage rebuilds.
docker compose build --pull --no-cache
docker compose up -d
```

Back up `data/home` and `workspace`. Do not run
`docker compose down -v` for this setup: the persistent data is in bind mounts,
but removing volumes is still an easy mistake to make if the compose file is
later extended.

### Several checkouts on one host

Compose finds containers by project name, which defaults to the folder name.
Two checkouts both named `code-server` would therefore be one project to
Compose, and `make up` in the second would recreate the first one's containers
with the second one's ports and data. Before every `make up`, `t3-up`,
`orca-up` and `t3-password`, `scripts/check-project.sh` (also `make
check-project`) prevents that, and records what it chose in `.env`:

- `COMPOSE_PROJECT_NAME`: the folder name, or the next free `<name>-2`,
  `<name>-3`, ... when another checkout already runs containers under it.
- `CODE_SERVER_SUBNET` and `CODE_SERVER_T3_SUBNET`: `10.250.0.0/24` and
  `10.250.1.0/24`, or the next free `10.250.N.0/24` when another network or an
  office LAN in `LAN_SUBNETS` overlaps one. Without a fixed subnet Docker takes
  the next free `172.x.0.0/16`, and when that is an office LAN the host routes
  replies for the whole LAN into the bridge: nobody there can reach the server.
  The check also warns about other projects' networks that overlap a LAN.
- `HOST_PROJECT_DIR`: must be this checkout, so a `.env` copied from another
  checkout cannot mount that one's `data/home`. On the host it is corrected;
  inside code-server `make` stops and asks for the right path.
- `T3_PORT`, `ORCA_PORT` and, in direct mode, `CODE_SERVER_PORT`: `make` stops,
  suggesting a free port, when another project already publishes one. These
  are the addresses people use, so they are never changed automatically.
- Only one checkout can be served by Traefik at `/code/`; run any others in
  direct mode, which also takes code-server off the `proxy` network.

`make orca-user` likewise refuses a `NAME` that another checkout already runs.

## Notes

- The official image's default container user is UID 1000. Optional
  `CODE_SERVER_UID` and `CODE_SERVER_GID` overrides are useful only when files
  must have a different owner on the Linux host.
- `PASSWORD` is supplied through `.env`, which is ignored by git. Do not put
  credentials in `compose.yaml` or commit `.env`.
- The health check uses code-server's `/healthz` endpoint, which does not
  require authentication.
- The default image and tool versions use `latest`, so rebuilds can change the
  environment. Review release notes and test after upgrades; pin versions in
  `.env` when reproducibility matters.
- Git, Git LFS, and GitHub CLI (`gh`) are installed in the image. Python and Node.js
  are installed from the Debian base distribution; uv is copied from Astral's
  official image; the CLIs are installed from their official npm packages.
- This is a single-user code-server deployment. For multiple isolated users,
  use separate environments or a platform designed for multi-tenancy.

## Authenticate the coding agents

Run these from the code-server terminal after the first start. Credentials are
stored under the persisted `/home/coder` mount:

```sh
# Claude Code: choose /login for a browser-based account login
claude

# Codex CLI: Sign in with ChatGPT in the browser
codex --login

# Pi: start it, then run /login inside Pi to choose a provider
pi
# then use /login
```

Avoid putting `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, or provider keys in
`compose.yaml` or a committed file. If you prefer environment-based auth, use
an external secret manager or inject the variables only for the session that
needs them.

## Orca

[Orca](https://github.com/stablyai/orca) runs as the `orca` service from the
same image and shares `/home/coder` (agent logins) and the workspace with
code-server. Set `ORCA_PAIRING_ADDRESS` in `.env` to an address of this server
that your browser can reach, start it with `make orca-up`, then open the link
it prints:

```sh
docker compose logs orca | grep 'Web client URL'
```

Each browser pairs once and stays paired across restarts. The link is the
credential: anyone who opens it gets full access to Orca, including its
terminals. Orca refuses connections from public addresses by default; reach it
over the LAN, Tailscale, or an SSH tunnel.

In a browser, Orca can only open files inside a workspace it knows about (add
another folder with `orca-ide repo add --path <dir> --kind folder`), and
**Open in VS Code** does nothing; open the folder in code-server instead.

### One Orca per person

The `orca` service above is one shared runtime: everyone paired to it uses the
same home directory, agent logins and files, and Orca has no user accounts to
separate them. To give each person their own, run one Orca per person from
`compose.orca.yaml`:

```sh
make orca-user NAME=alice PORT=6769   # first start needs a free port
make orca-user-link NAME=alice        # send this link to alice only
make orca-users                       # everyone, their port and status
make orca-user-down NAME=alice        # stop; data/orca/alice/ is kept
make orca-users-up                    # recreate all after `make orca-up` rebuilds the image
```

Each person gets `data/orca/<name>/home` (their own Claude, Codex and Pi
logins, git config and Orca state) and `data/orca/<name>/project` as their
workspace, so after pairing they log in to their own AI provider and clone
their own repositories. Orca's web client cannot add accounts ("only available
in the desktop app"), so sign in from a terminal inside Orca instead: either the
agent's own login (`claude` then `/login`, `codex login --device-auth`), which
Orca uses as the "System default" account, or `orca-ide account add [--agent
codex]` to add a managed account Orca can switch between.
These containers have no Docker socket, which would otherwise let anyone reach
everyone else's files. They all run as `CODE_SERVER_UID`, so whoever has
code-server or a shell on the host can still read every person's data,
credentials included.

## What I recommend installing

The image includes a useful general-purpose baseline:

- Core: Git, Git LFS, GitHub CLI (`gh`), OpenSSH client, curl, jq, ripgrep, fd-find, zip/unzip,
  tree, less, and build tools.
- Python: `python3`, `venv`, headers, pip, and uv. Use `uv venv` and
  `uv sync` per project rather than installing application dependencies
  globally.
- JavaScript: Node.js and npm for the coding-agent CLIs and project tooling.
- AI agents: Claude Code, Codex CLI, and Pi coding agent.
- Editor setup: a default dark theme plus Python/Ruff, Prettier, ESLint,
  YAML, and Markdown extensions. Pylance is not published to Open VSX, so it
  is not installed by default. Edit `CODE_SERVER_THEME` and
  `VSCODE_EXTENSIONS` in `.env` to customize this baseline.

## Docker access from inside code-server

A Docker socket is bind-mounted into `code-server` so the Docker CLI
inside it controls the host Docker daemon directly (e.g. running
`docker compose up -d --build` for other projects under `projects/`). This
is powerful, host-level access — anyone who can reach the socket can run
containers as root on the host — so treat this container's shell with the
same care as host root access.

`make up` fills in `DOCKER_SOCKET_PATH` and `CODE_SERVER_GID` for the current
host and writes them to `.env`. The socket defaults to `/var/run/docker.sock`;
only a host without it (rootless Docker) falls back to the socket the Docker CLI
uses. On every run it also checks both values against the host and stops if they
do not match, so an `.env` copied from another server fails there instead of
when the containers start. The steps below explain how those values are derived
and are only needed to override them.

Unix socket permissions are just a uid/gid match, so `code-server` needs
to run as whatever uid/gid owns the daemon's socket — no `sudo`,
`group_add`, or `userns_mode` needed:

- **Rootful Docker** (the default on most hosts): the socket is
  `/var/run/docker.sock`, owned `root:docker`. Set `CODE_SERVER_GID` to
  that group's id (`stat -c '%g' /var/run/docker.sock`).
- **Rootless Docker** (dockerd running as a regular user, not root): the
  socket instead lives at `/run/user/<uid>/docker.sock`, owned by that
  user. Set `DOCKER_SOCKET_PATH` to that path.

  Run `docker context ls` on the host if you're not sure which mode it's
  in — a context pointing at `/run/user/<uid>/docker.sock` means rootless.

  For the uid/gid: if `code-server` is deployed by that *same* rootless
  engine (i.e. you run `docker compose up` as that same user — the setup
  this repo assumes), don't use `id <uid>` on the host. Rootless Docker
  runs every container inside rootlesskit's own nested user namespace,
  which remaps uids/gids per its own subuid/subgid table — the host
  user's real uid typically shows up as `root` *inside* any container on
  that engine, and its gid maps to some unrelated number too. Get any
  container running on that engine (even with the wrong permissions for
  now) and read the real number straight off `ls -la /var/run/docker.sock`
  from inside it, then set `CODE_SERVER_GID` to that. Group, not uid or
  root — matching the mapped owner (`root`, inside that namespace) would
  mean running `code-server` itself as root, which fights the `fixuid`
  setup this image relies on for the non-root `coder` account.

All variables are in `.env.example`. Get them wrong and you'll see
`permission denied while trying to connect to the docker API` — that's
always a uid/gid mismatch between `code-server` and whichever socket
`DOCKER_SOCKET_PATH` points at, never something a container-side
workaround (root, sudo, extra groups) can paper over.

## References

- [Official installation guide](https://coder.com/docs/code-server/install)
- [Official Docker image](https://hub.docker.com/r/codercom/code-server/)
- [Configuration and health-check FAQ](https://github.com/coder/code-server/blob/main/docs/FAQ.md)
- [Claude Code installation](https://support.claude.com/en/articles/14552382-your-first-day-in-claude-code)
- [Codex CLI getting started](https://help.openai.com/en/articles/11096431)
- [Pi coding agent documentation](https://pi.dev)
- [uv installation](https://docs.astral.sh/uv/getting-started/installation/)
