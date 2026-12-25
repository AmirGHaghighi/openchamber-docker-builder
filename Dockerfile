# syntax=docker/dockerfile:1
# Based on the official upstream image ghcr.io/openchamber/openchamber
# (multi-arch; ships non-root). This image deliberately runs as root again
# (agents install packages at runtime) and adds the agent toolchain on top:
# gh, docker CLI + compose plugin, uv/uvx, and @opencode/cli on PATH.
# Update OPENCHAMBER_VERSION + UPSTREAM_IMAGE_DIGEST together (upstream-check
# does both); the digest pins the base like any other base image.
ARG OPENCHAMBER_VERSION
ARG UPSTREAM_IMAGE_DIGEST
ARG UV_VERSION
FROM ghcr.io/astral-sh/uv:${UV_VERSION} AS uv

FROM ghcr.io/openchamber/openchamber:${OPENCHAMBER_VERSION}@${UPSTREAM_IMAGE_DIGEST}

ARG OPENCHAMBER_VERSION
ARG UPSTREAM_IMAGE_DIGEST
ARG OPENCODE_VERSION
ARG GH_VERSION
ARG DOCKER_CLI_VERSION
ARG DOCKER_COMPOSE_VERSION
ARG UV_VERSION
ARG BUILDER_VERSION

# Fail fast: versions.env is the single source of truth, passed as build args.
# NOTE: the old `test -n ... || (echo; exit 1)` pattern does NOT abort — the
# exit runs in a subshell and the RUN continues. `: "${VAR:?msg}"` aborts the
# shell (and fails the step) when a build arg is unset or empty.
RUN : "${OPENCHAMBER_VERSION:?error: OPENCHAMBER_VERSION build arg is empty (source versions.env)}" && \
    : "${UPSTREAM_IMAGE_DIGEST:?error: UPSTREAM_IMAGE_DIGEST build arg is empty (source versions.env)}" && \
    : "${OPENCODE_VERSION:?error: OPENCODE_VERSION build arg is empty (source versions.env)}" && \
    : "${GH_VERSION:?error: GH_VERSION build arg is empty (source versions.env)}" && \
    : "${DOCKER_CLI_VERSION:?error: DOCKER_CLI_VERSION build arg is empty (source versions.env)}" && \
    : "${DOCKER_COMPOSE_VERSION:?error: DOCKER_COMPOSE_VERSION build arg is empty (source versions.env)}" && \
    : "${UV_VERSION:?error: UV_VERSION build arg is empty (source versions.env)}" && \
    : "${BUILDER_VERSION:?error: BUILDER_VERSION build arg is empty (source versions.env)}"

LABEL org.opencontainers.image.version=${OPENCHAMBER_VERSION} \
      builder.version=${BUILDER_VERSION} \
      org.opencontainers.image.base.name=ghcr.io/openchamber/openchamber \
      org.opencontainers.image.base.digest=${UPSTREAM_IMAGE_DIGEST}

# Upstream already sets NODE_ENV, LANG, NPM_CONFIG_PREFIX and PATH.
ENV HOME=/home/openchamber

# Upstream ships USER openchamber (UID 1000). Run as root: agents install
# packages (gitleaks) at runtime. See README "Security model".
USER root

RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    apt-get update && apt-get install -y --no-install-recommends \
      curl \
    && rm -rf /var/cache/apt/archives/* \
    # GitHub CLI apt repo (amd64-only ceiling; GitHub publishes arm64 too).
    # ponytail: TOFU keyring download; pin keyring hash when supply-chain requires it.
    && curl -fsSL -o /usr/share/keyrings/githubcli-archive-keyring.gpg https://cli.github.com/packages/githubcli-archive-keyring.gpg \
    && chmod 644 /usr/share/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=amd64 signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update && apt-get install -y --no-install-recommends "gh=${GH_VERSION}*" \
    && rm -rf /var/cache/apt/archives/* \
    # Docker CLI apt repo (amd64-only ceiling, same as gh above).
    # Docker serves an ASCII-armored key: save as .asc per upstream docs
    # (a .gpg path makes apt reject the repo with NO_PUBKEY).
    # ponytail: TOFU keyring download; pin keyring hash when supply-chain requires it.
    && curl -fsSL -o /usr/share/keyrings/docker-archive-keyring.asc https://download.docker.com/linux/debian/gpg \
    && chmod 644 /usr/share/keyrings/docker-archive-keyring.asc \
    && echo "deb [arch=amd64 signed-by=/usr/share/keyrings/docker-archive-keyring.asc] https://download.docker.com/linux/debian bookworm stable" \
      > /etc/apt/sources.list.d/docker.list \
    && apt-get update && apt-get install -y --no-install-recommends \
      "docker-ce-cli=5:${DOCKER_CLI_VERSION}*" \
      "docker-compose-plugin=${DOCKER_COMPOSE_VERSION}*" \
    && rm -rf /var/cache/apt/archives/*

# uv/uvx binaries from the pinned official image (UV_VERSION).
COPY --from=uv /uv /uvx /usr/local/bin/

COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod 755 /usr/local/bin/docker-entrypoint.sh

# @opencode/cli on PATH for agents that invoke `opencode` directly; keeps the
# independent OPENCODE_VERSION pin. The web app uses its own bundled OpenCode
# server (upstream behavior, unchanged by the rebase).
RUN --mount=type=cache,target=/home/openchamber/.npm \
    npm install -g "@opencode/cli@${OPENCODE_VERSION}" \
    && opencode --version \
    && gh --version \
    && docker --version \
    && docker compose version \
    && uv --version \
    && uvx --version \
    # The upstream image has no `openchamber` bin; the CLI is this file:
    && bun /home/openchamber/packages/web/build/bin/cli.js --version

EXPOSE 3000

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD curl -fsS http://127.0.0.1:${OPENCHAMBER_PORT:-3000}/health || exit 1

ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
# Keep flags out of CMD: entrypoint applies OPENCHAMBER_HOST (default 0.0.0.0)
# and OPENCHAMBER_PORT (translated to --port) from the environment.
# Explicit flags in a compose `command:` override still win.
CMD ["serve", "--foreground"]