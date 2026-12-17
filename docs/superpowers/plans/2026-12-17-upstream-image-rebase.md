# Rebase onto the upstream image — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Base the image on the official `ghcr.io/openchamber/openchamber` (digest-pinned) instead of a clean-room node+npm build, keeping the agent toolchain (gh, docker CLI + compose plugin, `@opencode/cli`), the root user, the fail-fast entrypoint, and cosign signing. Gains: upstream-maintained web runtime, a smaller pin surface (no node digest, no npm-install build step for the web app), and a clear path to arm64 (phase 2, NOT in this change).

**Architecture:** The Dockerfile becomes a thin layer on the upstream image: `FROM ghcr.io/openchamber/openchamber:<tag>@<digest>`, `USER root`, an apt layer for curl/gh/docker-ce-cli/compose-plugin, and `npm -g @opencode/cli`. The entrypoint keeps its fail-fast/port/SSH logic but execs the upstream CLI location (`bun /home/openchamber/packages/web/build/bin/cli.js`) — the upstream image has no `openchamber` bin on PATH. `versions.env` swaps `NODE_IMAGE_DIGEST` for `UPSTREAM_IMAGE_DIGEST`; tag and digest move together and `upstream-check` resolves both from GHCR (anonymous token, newest semver tag, `Docker-Content-Digest` header for the index digest).

**Tech Stack:** Dockerfile/BuildKit, bash, GitHub Actions YAML, GHCR registry API.

**Spec:** No spec file — design approved in conversation on 2026-12-17. Chosen option: "Rebase + keep toolset + stay root" from the rendered comparison (upstream 674 MB vs ours 756 MB compressed; arm64 and maintenance were the real wins, not size). User note: include a volume-permission migration plan. Alternatives rejected: go non-root now (volume-ownership migration for existing users; contradicts the documented root model — deferred, helper shipped instead), slim rebase (drops the tooling that differentiates this repo), do nothing (keeps every pin and the npm-install step).

## Global Constraints

- Keep `USER root` (README security model: agents install `uv`/`gitleaks` at runtime).
- Keep the fail-fast password entrypoint, `OPENCHAMBER_PORT` translation, SSH-key generation, and curl-based HEALTHCHECK.
- Keep the 4-part tag scheme `<openchamber>-<opencode>-<builder>` and cosign/SBOM/provenance on the published image.
- amd64-only in this change; the apt `arch=amd64` pins stay. arm64 is a follow-up.
- `@opencode/cli` stays an independent npm pin installed on top (the web app keeps using its bundled OpenCode server, as today).
- The upstream base is pinned by digest; `upstream-check` updates tag + digest together.
- Pinned actions stay pinned (`actions/checkout@v7`, `peter-evans/create-pull-request@v8`, docker actions).

## Review Focus

1. **Exec target:** the upstream image has no `openchamber` binary; the entrypoint must exec `bun /home/openchamber/packages/web/build/bin/cli.js`. Verified by the build's version check and a runtime smoke test.
2. **Base pull in CI:** the build pulls a public package from another org (`openchamber/openchamber`) with `GITHUB_TOKEN` — public packages allow this, but the first Actions run is the real proof.
3. **Digest pinning:** `UPSTREAM_IMAGE_DIGEST` must be the multi-arch **index** digest (what `docker buildx imagetools create` tagged), not a platform manifest.
4. **upstream-check env contract:** the check step must set every `CURRENT_*`/`LATEST_*` the report script reads (fixture E pins this; a missing export broke it once before).
5. **fail-fast still fires:** `docker run` without `OPENCHAMBER_UI_PASSWORD` must exit 1 with the entrypoint error, before the app starts.

---

### Task 1: Pins, Dockerfile, entrypoint

**Files:**
- Modify: `versions.env` (drop `NODE_IMAGE_DIGEST`, add `UPSTREAM_IMAGE_DIGEST`, bump `BUILDER_VERSION` to 0.1.0)
- Modify: `Dockerfile` (FROM upstream + toolchain layer)
- Modify: `docker-entrypoint.sh` (exec target)

- [x] Resolve and pin the 2.10.2 index digest (`sha256:f2351b46...90749e`)
- [x] Rewrite the Dockerfile: fail-fast args, base labels, `USER root`, apt layer (curl + gh + docker-ce-cli + compose-plugin), `npm -g @opencode/cli`, version checks incl. `bun .../cli.js --version`, HEALTHCHECK/ENTRYPOINT/CMD unchanged
- [x] Entrypoint exec: `bun /home/openchamber/packages/web/build/bin/cli.js "$@"`
- [x] Two bugs found during the first verification build, both fixed:
  - `ARG UPSTREAM_IMAGE_DIGEST` was not re-declared after `FROM` (build args don't cross the stage boundary without a declaration) → the fail-fast test saw it empty and the `base.digest` LABEL rendered empty. Fixed by re-declaring it; verified with a mini build (both args → pass; missing arg → abort exit 2).
  - The pre-existing fail-fast pattern `test -n ... || (echo; exit 1)` never aborted — `exit 1` ran in a subshell, so only the *last* check could ever fail the step (pre-existing in the clean-room Dockerfile; harmless there because args were always set). Replaced with `: "${VAR:?msg}"`, which aborts the shell. Verified with a mini build.

### Task 2: Automation (upstream-check, publish, validate)

**Files:**
- Modify: `.github/workflows/upstream-check.yml` (GHCR tag + digest check replaces npm-web + node-digest checks)
- Modify: `scripts/upstream-report.sh` (image digest component replaces node; branch suffix `-img<12hex>`)
- Modify: `scripts/test-upstream-report.sh` (fixtures renamed/updated; new contract assert for the digest pins)
- Modify: `.github/workflows/docker-publish.yml`, `.github/workflows/docker-validate.yml` (build-arg key swap)

- [x] `bash scripts/test-upstream-report.sh` → all ok (21 asserts)

### Task 3: Docs + migration helper

**Files:**
- Modify: `README.md` (base description, quickstart tag, security-model note, new "Volume ownership" section, versions/build-command/upstream-check updates)
- Modify: `.env.example` (IMAGE_TAG example)
- Create: `scripts/fix-volume-ownership.sh` (one-shot chown of the five named volumes; default 1000:1000, `0:0` reverts)

- [x] Helper syntax-checked; covers the five named volumes, skips the `./workspaces` bind

### Task 4: Verification

- [x] Local build with versions.env args (amd64) — first attempt built all layers but died at export (`no space left on device`, host disk 100% full); after `docker buildx prune` freed 5.63 GB, the rebuild with the fixed Dockerfile went green end-to-end (`openchamber:rebase-test`, manifest `4cb8cb078c31`; labels verified: `base.name`/`base.digest` set, `user=root`), and the full smoke battery was re-run against the final image (fail-fast exit 1, `/health` ok ~10s, gh/opencode/CLI versions). Only remaining build warning: benign `InvalidDefaultArgInFrom` (pre-FROM ARGs have no default; CI always passes both).
- [x] Smoke (on the first, layer-identical build): fail-fast without password → exit 1 with the entrypoint error; `gh 2.108.0` / `opencode v2.6.0` / `Docker 29.10.2` / `Compose v5.8.1` / bun CLI `2.10.2` all run as root; server start with `OPENCHAMBER_PORT=3111` translation ("listening on 0.0.0.0:3111"), `/health` → `{"status":"ok","openchamberVersion":"2.10.2","runtime":"web",...}` in ~12s; SSH key generated; "UI password protection enabled". Isolation: container `oc-rebase-test`, loopback-only port, no volumes, removed after; live `openchamber` deployment untouched (Up, healthy).
- [x] Migration helper dry pass: `COMPOSE_PROJECT_NAME=oc-mig-test IMAGE_TAG=rebase-test ./scripts/fix-volume-ownership.sh 0:0` — all five volumes created under the `oc-mig-test_` prefix (env override beats the compose file's `name:`), chown applied, temp volumes + temp tag removed afterwards.
- [ ] First Actions run after merge: docker-validate + upstream-check (CI-only, noted for the reviewer)

### Environment notes (this host, not the repo)

- The Docker CLI here has no buildx plugin by default and falls back to the legacy builder, which rejects `--mount=type=cache`. Installed `docker-buildx` v0.39.1 at user level (`~/.docker/cli-plugins/`). CI is unaffected (`docker/build-push-action` brings its own buildx).
- The active buildx builder is the `docker-container` driver (its `default` is context-bound and not removable), so local builds need `--load` to land in the daemon store; buildkitd pulls the base from the registry instead of reusing the local copy.
- `DOCKER_HOST=tcp://127.0.0.1:2375` goes through a socket proxy that rejects some endpoints (`/system/df` → 403).
- Host disk hit 100% during the first build's export; `docker buildx prune -f` freed 5.63 GB. Old dangling images (7 days–3 weeks old, 1.3–2.9 GB each) predate this change and were left for the owner to decide on.