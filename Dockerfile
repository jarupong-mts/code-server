# syntax=docker/dockerfile:1

ARG CODE_SERVER_BASE_IMAGE=ghcr.io/coder/code-server:latest
ARG NODE_VERSION=24
ARG UV_VERSION=latest

FROM docker:cli AS docker-cli
FROM ghcr.io/astral-sh/uv:${UV_VERSION} AS uv

FROM node:${NODE_VERSION}-bookworm-slim AS node
ARG CLAUDE_CODE_VERSION=latest
ARG CODEX_CLI_VERSION=latest

RUN node -e 'if (Number(process.versions.node.split(".")[0]) < 23) throw new Error("Node.js 23 or newer is required")' \
    && npm install --global \
        "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
        "@openai/codex@${CODEX_CLI_VERSION}" \
    && claude --version \
    && codex --version

FROM ${CODE_SERVER_BASE_IMAGE}
USER root

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        build-essential ca-certificates curl fd-find gh jq less \
        libffi-dev libssl-dev pkg-config \
        python3 python3-dev python3-pip python3-venv \
        ripgrep tree unzip zip \
    && rm -rf /var/lib/apt/lists/*

COPY --from=uv /uv /uvx /usr/local/bin/
COPY --from=docker-cli /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker-cli /usr/local/libexec/docker/cli-plugins/docker-compose /usr/local/libexec/docker/cli-plugins/docker-compose

# Copy Node.js and the global npm packages together to preserve their symlinks.
COPY --from=node /usr/local/ /usr/local/

# An empty version selects the latest stable T3 Code release.
ARG T3CODE_VERSION=
RUN curl -fsSL https://t3.codes/install.sh -o /tmp/install-t3.sh \
    && T3CODE_VERSION="$T3CODE_VERSION" \
       T3CODE_HOME=/opt/t3-cli \
       T3CODE_INSTALL_BIN_DIR=/usr/local/bin \
       sh /tmp/install-t3.sh \
    && chmod -R a+rX /opt/t3-cli \
    && rm /tmp/install-t3.sh

# Orca's Linux package. apt pulls in its desktop libraries and Xvfb, which its
# browser panes need even when it is served headless.
ARG ORCA_VERSION=1.4.286
RUN curl -fsSLo /tmp/orca.deb "https://github.com/stablyai/orca/releases/download/v${ORCA_VERSION}/orca-ide_${ORCA_VERSION}_$(dpkg --print-architecture).deb" \
    && apt-get update \
    && apt-get install -y --no-install-recommends /tmp/orca.deb \
    && rm -rf /var/lib/apt/lists/* /tmp/orca.deb

ENV npm_config_prefix=/home/coder/.local
ENV PATH="/home/coder/.local/bin:${PATH}"
ENV ENTRYPOINTD=/usr/local/lib/code-server/entrypoint.d

# The entrypoint prepares the bind-mounted home directory at container startup.
COPY --chmod=755 scripts/entrypoint.d/10-code-server-setup.sh ${ENTRYPOINTD}/10-code-server-setup.sh
COPY --chmod=755 scripts/docker-entrypoint.sh /usr/local/bin/oia-code-server-entrypoint

USER 1000
WORKDIR /home/coder
RUN /usr/local/bin/t3 --version && orca-ide --version

ENTRYPOINT ["/usr/local/bin/oia-code-server-entrypoint", "--bind-addr", "0.0.0.0:8080", "."]
