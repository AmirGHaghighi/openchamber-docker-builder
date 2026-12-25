# openchamber-docker-builder

Production-ready Docker image bundling [OpenChamber](https://github.com/openchamber/openchamber)
(web UI) and [OpenCode](https://github.com/sst/opencode) (coding agent), published to GHCR.

Based on the official upstream image `ghcr.io/openchamber/openchamber`
(digest-pinned), with the agent toolchain added on top: GitHub CLI, Docker
CLI + compose plugin, the `@opencode/cli` package, and `uv`/`uvx`. The upstream image
ships multi-arch and non-root; this image builds amd64-only and runs as
root (see [Security model](#security-model) and
[Volume ownership](#volume-ownership)).

## Quickstart

```bash
docker run -d --name openchamber -p 3000:3000 \
  -e OPENCHAMBER_UI_PASSWORD="$(openssl rand -base64 24)" \
  -v openchamber-home:/home/openchamber \
  -v ./workspaces:/home/openchamber/workspaces \
  ghcr.io/amirghaghighi/openchamber:2.10.2-2.6.0-0.1.0
```

Open http://localhost:3000 and sign in with the password. Health: `/health`.

With compose (explicit 6-mount layout, named volumes):

```bash
OPENCHAMBER_UI_PASSWORD="$(openssl rand -base64 24)" docker compose up -d
```

The container fails fast with a clear error when `OPENCHAMBER_UI_PASSWORD` is
missing, since Docker binds `0.0.0.0` and unauthenticated LAN exposure is
blocked upstream.

## Deploy with compose

On the server:

```bash
git clone https://github.com/AmirGHaghighi/openchamber-docker-builder.git
cd openchamber-docker-builder
cp .env.example .env   # set OPENCHAMBER_UI_PASSWORD (and IMAGE_TAG if pinned)
mkdir -p workspaces
docker compose up -d
```

Check health, then follow logs:

```bash
curl -fsS http://localhost:3000/health
docker compose logs -f
```

Update to a newer image:

```bash
docker compose pull && docker compose up -d
```

Back up everything except `opencode-state` (see Volumes table below). Named
volumes live under Docker's volume dir; the bind-mounted `./workspaces` backs
up with plain file copy.

## Environment

| Variable | Required | Purpose |
|---|---|---|
| `OPENCHAMBER_UI_PASSWORD` | yes (server) | Browser UI password |
| `OPENCHAMBER_UI_PASSWORD_FILE` | no | Read-only file-mount alternative to the env password (see `docker-compose.yml`); wins over `OPENCHAMBER_UI_PASSWORD`. |
| `OPENCHAMBER_PORT` | no | Entrypoint env (repo-local): translated to `--port` by `docker-entrypoint.sh`. Explicit `--port` flag wins. Upstream has no port env. |
| `OPENCHAMBER_HOST` | no | Upstream env: bind address (bare IP). Explicit `--host` wins. Entrypoint defaults empty to `0.0.0.0` (upstream default `127.0.0.1` would block mapped ports). |
| `OPENCHAMBER_LAN_URL` | LAN pairing | Address pairing links offer, e.g. `http://192.168.1.20:3000` |
| `OPENCHAMBER_DATA_DIR` | no | Override data dir (default `~/.config/openchamber`) |
| `OPENCODE_HOST` + `OPENCODE_SKIP_START=true` | no | Use an external OpenCode server instead of the managed one |
| `OPENCODE_PORT` | no | Port of external OpenCode server |
| `GH_TOKEN` | no | GitHub CLI auth (runtime only, never baked into the image). Warning: available to every `gh` call in the container — use a minimally-scoped token. |
| `OPENCHAMBER_TUNNEL_*` | no | Tunnel via the bundled cloudflared (provider, mode, hostname, token, config — see `.env.example`). |
| `UI_PASSWORD` | no | Legacy alias of `OPENCHAMBER_UI_PASSWORD` |

Port/host can be overridden per run: `docker run ... <image> serve --foreground --host 0.0.0.0 --port 8080`.

## Docker socket (opt-in)

The image ships `docker` CLI (pinned via `DOCKER_CLI_VERSION` in
`versions.env`). The `docker compose` V2 plugin is also installed
(pinned via `DOCKER_COMPOSE_VERSION`). Without a socket mount neither
can reach any daemon.

To let agents run ephemeral test containers (e.g.
`docker run --rm python:3.12-slim python -m pytest`), uncomment the
`/var/run/docker.sock` mount in `docker-compose.yml`. No GID setup needed:
the server runs as root.

## Security model

The server runs as root inside the container so agents can install
packages at runtime (`gitleaks`) without image bloat. The upstream
base image ships non-root (UID 1000); this image deliberately sets
`USER root` back. See [Volume ownership](#volume-ownership) before
switching either way.

> [!WARNING]
> Root in container + `/var/run/docker.sock` mount = root on the host.
> Any process with socket write access can start privileged containers,
> mount any host path, and take over the host. Only enable the socket
> mount on a trusted single-user host, keep `OPENCHAMBER_UI_PASSWORD`
> strong, and never expose the UI to untrusted networks while mounted.

## Volume ownership

The image runs as root, so everything written into the volumes is
root-owned. The upstream base image runs as UID 1000 — if a future release
switches this image to non-root, root-owned volumes would block it. Run
the one-shot helper before the first start of such an image (`0:0`
switches back to root).

From a repo clone (works from any subdirectory):

```bash
./scripts/fix-volume-ownership.sh        # chown the five volumes to 1000:1000
./scripts/fix-volume-ownership.sh 0:0    # back to root
```

Compose-only deploys need no clone — run from the directory containing
your `docker-compose.yml`:

```bash
curl -fsSL https://raw.githubusercontent.com/AmirGHaghighi/openchamber-docker-builder/main/scripts/fix-volume-ownership.sh | sh
# with an argument (e.g. back to root):
curl -fsSL https://raw.githubusercontent.com/AmirGHaghighi/openchamber-docker-builder/main/scripts/fix-volume-ownership.sh | sh -s -- 0:0
```

The bind-mounted `./workspaces` holds host-side files and is not touched.
Volumes created by the upstream image (UID 1000) are harmless while this
image stays root.

## Volumes

| Volume | Mount | Stored | Safe to delete? | Why back up? |
|---|---|---|---|---|
| `openchamber-config` | `/home/openchamber/.config/openchamber` | Projects, sessions index, device tokens, UI settings | No — lose projects, sessions, pairings | Yes — only copy of session/project state |
| `opencode-share` | `/home/openchamber/.local/share/opencode` | Provider auth, session history, message cache | No — lose auth + agent history | Yes — avoids re-login, keeps history |
| `opencode-state` | `/home/openchamber/.local/state/opencode` | Logs, temp files, crash recovery | Yes — debug logs only | No — ephemeral |
| `opencode-config` | `/home/openchamber/.config/opencode` | `opencode.json`, rules, permissions | No — resets agent config | Yes — your tuned agent setup |
| `ssh-keys` | `/home/openchamber/.ssh` | ed25519 keypair, known_hosts | Key rotates — re-authorize in git hosts | Yes — avoids re-authorizing key |
| `./workspaces` | `/home/openchamber/workspaces` | User code — the only volume holding user value | Must keep | Yes — irreplaceable user work |

## Versions

Pinned in `versions.env` (single source of truth): `OPENCHAMBER_VERSION`
(the upstream image tag), `UPSTREAM_IMAGE_DIGEST` (that tag's multi-arch
index digest), `OPENCODE_VERSION`, `GH_VERSION`, `DOCKER_CLI_VERSION`,
`DOCKER_COMPOSE_VERSION`, `UV_VERSION`, `BUILDER_VERSION`. The image is amd64-only; the
GitHub CLI and Docker apt sources are pinned to `arch=amd64`. An arm64
build is a planned follow-up — the upstream base is already multi-arch.

- Upstream bump: edit the upstream pin(s) only.
- Builder/infra change: bump `BUILDER_VERSION` only.
- Any `versions.env` value change on `main` = release. Comment/whitespace-only
  edits are skipped by the value-diff gate.

```bash
set -a; . ./versions.env; set +a
docker build \
  --build-arg UPSTREAM_IMAGE_DIGEST="$UPSTREAM_IMAGE_DIGEST" \
  --build-arg OPENCHAMBER_VERSION="$OPENCHAMBER_VERSION" \
  --build-arg OPENCODE_VERSION="$OPENCODE_VERSION" \
  --build-arg GH_VERSION="$GH_VERSION" \
  --build-arg UV_VERSION="$UV_VERSION" \
  --build-arg BUILDER_VERSION="$BUILDER_VERSION" \
  -t openchamber:dev .
```

Published tags: `latest`, `<openchamber>`, `<openchamber>-<opencode>`,
`<openchamber>-<opencode>-<builder>` (e.g. `2.2.0-2.0.25-0.0.1`). Only the
4-part tag is immutable — the rest float and get overwritten on later
releases, so pin the 4-part tag. All tags cosign-signed with SBOM +
provenance attestation.

Infra-only fixes (Dockerfile, entrypoint, workflows) get a no-push
validation build via `docker-validate`. A daily `upstream-check` workflow
queries GHCR for a new `ghcr.io/openchamber/openchamber` tag + index
digest, npm for new `@opencode/cli` releases, GitHub for new `cli/cli`
releases, GitHub for new `astral-sh/uv` releases, and download.docker.com
for new `docker-ce-cli` /
`docker-compose-plugin` releases, and opens a bump PR only when a pin
actually changed; merging it publishes.
Quiet days produce no PR. Dependabot covers GitHub Action pins only
(`github-actions` ecosystem, weekly grouped); image pins stay on
`upstream-check` since Dependabot cannot parse `versions.env`.
