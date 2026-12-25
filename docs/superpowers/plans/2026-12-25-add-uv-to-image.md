# Add uv to the Image — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bake the `uv`/`uvx` binaries (currently installed by agents at runtime) into the published image via the official `ghcr.io/astral-sh/uv` image, pinned in `versions.env` like every other tool, so agents never install uv themselves.

**Architecture:** A named build stage `FROM ghcr.io/astral-sh/uv:${UV_VERSION} AS uv` before the upstream base; `COPY --from=uv /uv /uvx /usr/local/bin/` into the final image (+44 MB on 5.33 GB). `UV_VERSION` is a new pin in `versions.env` (tag-only, no digest), threaded through both docker workflows as a build-arg and fail-fast-checked like the other six pins. `upstream-check` resolves the latest uv from `astral-sh/uv` GitHub releases (same pattern as the `gh` check) and `upstream-report.sh` grows from six pins to seven.

**Tech Stack:** Dockerfile/BuildKit, bash, GitHub Actions YAML, GitHub releases API.

**Spec:** No spec file — design approved in conversation on 2026-12-25 (brainstorming + grilling rounds; all six decisions answered with the recommended option). Decisions: binaries-only scope (no baked Python, no `python`/`pip` shims, no `UV_*` env, ephemeral uv cache/managed Pythons, no new volume), pin + auto-bump in `versions.env` + `upstream-check`, `COPY --from` the official image, tag-only pin. Alternatives rejected: baked managed Python (duplicates the base image's system python3 3.13.5 and is the wrong version for version-pinned projects), curl installer script (TOFU shell script vs copy), floating `latest` (breaks the versions.env single-source rule), tag+digest pin (GHCR manifest resolution in the checker plus digest rows in the report, for marginal gain over the tag).

**Verified facts this plan relies on (checked 2026-12-25):**
- Latest uv is `0.14.0`; `ghcr.io/astral-sh/uv:0.14.0` pulls and `/uv --version` → `uv 0.14.0 (x86_64-unknown-linux-musl)`; the `/uv /uvx` copy layer is 44 MB.
- Base image `ghcr.io/openchamber/openchamber:2.10.2`: `/usr/bin/python3` is 3.13.5; `python`, `pip`, `pip3`, `uv`, `uvx` are absent; `PATH` includes `/usr/local/bin`.
- uv docs recommend `COPY --from=ghcr.io/astral-sh/uv` for Docker installs; bin dir is on the list `/bin` — this plan uses `/usr/local/bin/` to match the existing npm-global placement.

## Global Constraints

- Binaries only: no baked managed Python (`uv python install` at build time), no `python`/`pip` shims or symlinks, no `UV_*` environment variables, no new volume. uv cache and managed Pythons stay at their defaults (`~/.cache/uv`, `~/.local/share/uv/python`) in the ephemeral container layer.
- Tag-only pin: `UV_VERSION` in `versions.env`, consumed as `ghcr.io/astral-sh/uv:${UV_VERSION}`. No digest pin.
- Follow the existing pin pattern exactly: fail-fast `: "${UV_VERSION:?…}"` check, threaded through `docker-publish.yml` and `docker-validate.yml` build-args, auto-bumped by `upstream-check`, reported by `upstream-report.sh`.
- amd64-only ceiling unchanged (the `uv` stage resolves the amd64 variant under the existing `platforms: linux/amd64` builds; the multi-arch uv image keeps the future arm64 follow-up unblocked).
- Tag scheme unchanged: `<openchamber>-<opencode>-<builder>`; `UV_VERSION` does not enter the tag (same as `GH_VERSION`/`DOCKER_*` today).
- Ship as a release: `BUILDER_VERSION` 0.1.1 → 0.2.0 in the same change (new tool = minor bump, approved call), so merging to `main` triggers `docker-publish` once, via the normal value-diff gate.
- Env-var naming contract across files: `UV_VERSION` (versions.env / build-arg) and `CURRENT_UV` / `LATEST_UV` (upstream-check → report script). Every file must use these exact names.
- Comments/docs that say agents install `uv` at runtime must be updated (Dockerfile header + USER comment, `docker-entrypoint.sh` comment, README security model); `gitleaks` remains a runtime install and stays mentioned.

## Review Focus

1. **Project pinned to a non-3.13 Python (e.g. `.python-version` = 3.12) runs `uv run …` cold** — a reasonable person expects it to just work; with ephemeral defaults uv downloads a managed 3.12 on first use. Online: works. Offline/air-gapped: fails. This is accepted by design (Q5/Q6 decisions); Task 4 pins the online behaviour so the offline limitation is a known, documented trade-off, not a surprise regression.
2. **Script or agent calls bare `python` or `pip`** — expecting them to exist after "Python tooling added". They still will not (`python` missing, no pip); only `python3` (system 3.13.5) and `uv run python` exist. Task 4 asserts no `python` shim appeared, so this stays a deliberate non-goal.
3. **`UV_VERSION` missing/empty in `versions.env`** — a reasonable person expects the same clear build failure as the other pins, not a confusing pull error on a malformed image ref. Task 1 pins the fail-fast behaviour (mini-build without the arg must abort naming `UV_VERSION`).
4. **`upstream-check` GitHub API call for the latest uv returns empty/null (rate limit, outage)** — expecting the workflow to fail loudly and leave `versions.env` untouched, never sed an empty pin in (an empty `UV_VERSION` would then break every build via constraint 3). Task 2 mirrors the `gh` validation guard exactly.
5. **A uv-only bump while another bump PR is still open** — expecting no branch collision. The branch fingerprint includes every pin (now including `-uv<ver>`), so a uv-only branch is unique. Task 2's uv-only fixture pins this, same as the historical compose-only collision case (fixture B).

---

### Task 1: Pin + Dockerfile image layer

**Files:**
- Modify: `versions.env` (add `UV_VERSION=0.14.0`, bump `BUILDER_VERSION` to `0.2.0`, header comment lists)
- Modify: `Dockerfile` (uv stage, ARG redeclare + fail-fast, COPY, smoke checks, header/USER comments)
- Modify: `docker-entrypoint.sh` (line 76 comment: uv no longer runtime-installed)

**Interfaces:**
- Consumes: nothing.
- Produces: build-arg `UV_VERSION` (consumed by Tasks 3–4); image contains `/usr/local/bin/uv` and `/usr/local/bin/uvx` at exactly the pinned version.

- [ ] **Step 1: Add the pin to `versions.env`**

Add `UV_VERSION=0.14.0` after `DOCKER_COMPOSE_VERSION`, change `BUILDER_VERSION=0.1.1` → `0.2.0`, and append `/ UV_VERSION` to the header-comment list on line 3 (the "edit … only" enumeration, which ends `DOCKER_COMPOSE_VERSION only`).

- [ ] **Step 2: Add the uv stage and COPY to `Dockerfile`**

Before the existing first `FROM` (line 10), add `ARG UV_VERSION` (no default — same benign `InvalidDefaultArgInFrom` warning the existing pre-FROM ARGs produce) and the stage:

```dockerfile
FROM ghcr.io/astral-sh/uv:${UV_VERSION} AS uv
```

After the main `FROM`, add `ARG UV_VERSION` to the redeclared ARG block (lines 12–18), add the fail-fast line to the RUN block (after line 30):
`: "${UV_VERSION:?error: UV_VERSION build arg is empty (source versions.env)}"`, and add the COPY after the apt RUN block (before `COPY docker-entrypoint.sh`):

```dockerfile
COPY --from=uv /uv /uvx /usr/local/bin/
```

Update the header comment (lines 3–5) toolchain list to include uv, and the USER comment (line 41) from "agents install packages (uv, gitleaks) at runtime" to "agents install packages (gitleaks) at runtime".

- [ ] **Step 3: Add smoke checks + entrypoint comment**

In the version-check RUN (lines 76–83) add `&& uv --version && uvx --version`. In `docker-entrypoint.sh` line 76 change the comment to "agents install packages (gitleaks) at runtime".

- [ ] **Step 4: Verify fail-fast fires for the new pin (Review Focus 3)**

Mini-build outside the repo context (scratch dir, throwaway Dockerfile with just the `: "${UV_VERSION:?…}"` RUN): without the arg → build aborts naming `UV_VERSION`; with `--build-arg UV_VERSION=0.14.0` → passes. (Same technique used in the 2026-12-17 rebase.)

- [ ] **Step 5: Commit**

```bash
git add versions.env Dockerfile docker-entrypoint.sh
git commit -m "feat: bake uv/uvx binaries into the image (pinned UV_VERSION)"
```

### Task 2: upstream-check + report script (seventh pin)

**Files:**
- Modify: `.github/workflows/upstream-check.yml` (CURRENT_UV/LATEST_UV resolution, validation, sed update, header comment)
- Modify: `scripts/upstream-report.sh` (title part, branch fingerprint, body row, pin count)
- Test: `scripts/test-upstream-report.sh` (fixtures A–C get UV vars, counts 6 → 7, new uv-only fixture F, contract assert E extended)

**Interfaces:**
- Consumes: `UV_VERSION` pin name from Task 1.
- Produces: env vars `CURRENT_UV` / `LATEST_UV` set by the workflow before sourcing the report script (the script's existing env contract, extended); `build_pr_title` may emit `uv <ver>`; `build_branch_name` includes `-uv<ver>`; `build_pr_body` has a `| uv |` row and `N of 7 pins changed`.

- [ ] **Step 1: Write the failing tests first (TDD)**

In `scripts/test-upstream-report.sh`: export `CURRENT_UV`/`LATEST_UV` in fixtures A (unchanged: `0.13.0`/`0.13.0`), B (unchanged), C (unchanged); update expected strings ("4 of 7 pins changed", branch `…-uv0.13.0`, "1 of 7 pins changed"); add fixture F (uv-only: reset compose/gh to unchanged, `CURRENT_UV=0.13.0`, `LATEST_UV=0.14.0`) asserting title `chore: bump upstream (uv 0.14.0)`, a unique branch containing `-uv0.14.0`, and a `| uv |` row with `[GitHub](https://github.com/astral-sh/uv/releases)`. Extend fixture E with an assert that the workflow sets `CURRENT_UV` and `LATEST_UV` (same grep style as the existing asserts).

Run: `bash scripts/test-upstream-report.sh`
Expected: FAIL (title/branch/count mismatches, fixture F failures).

- [ ] **Step 2: Extend `scripts/upstream-report.sh`**

Mirror the existing per-component patterns exactly:
- `build_pr_title`: add `[ "$LATEST_UV" != "$CURRENT_UV" ] && parts+=("uv ${LATEST_UV}")`.
- `build_branch_name`: add `-uv%s` segment (keep it before `-img%s`).
- `build_pr_body`: add `ch_uv` flag, include it in `$n`, change "of 6 pins" → "of 7 pins", add `_report_row "uv" "$CURRENT_UV" "$LATEST_UV" "https://github.com/astral-sh/uv/releases" "GitHub" "$ch_uv"`.
- Header comments: branch format gains `-uv<uv>`, "ALL six pins" → "ALL seven pins", "of 6" references updated.

- [ ] **Step 3: Extend `.github/workflows/upstream-check.yml`**

Mirror the `gh` check (lines 52, 77–80, 91–94, 108–111) for uv:
- `CURRENT_UV="$(current UV_VERSION)"` alongside the other `CURRENT_*` reads.
- `LATEST_UV="$(curl -fsSL https://api.github.com/repos/astral-sh/uv/releases/latest | jq -r .tag_name | sed 's/^v//')"` alongside `LATEST_GH`.
- Validation guard (Review Focus 4): `[ -z "$LATEST_UV" ] || [ "$LATEST_UV" = "null" ]` → error exit, before any sed runs.
- Echo line `uv: current=$CURRENT_UV latest=$LATEST_UV`.
- Sed update block when changed.
- Header comment (lines 3–6) gains "and GitHub for new astral-sh/uv releases"; the "six pins" comment (lines 120–122) becomes seven.

- [ ] **Step 4: Run the self-check**

Run: `bash scripts/test-upstream-report.sh`
Expected: `all ok` (all fixtures A–F + contract asserts pass).

- [ ] **Step 5: Commit**

```bash
git add .github/workflows/upstream-check.yml scripts/upstream-report.sh scripts/test-upstream-report.sh
git commit -m "feat: upstream-check tracks uv as seventh pin"
```

### Task 3: Publish/validate workflows + README

**Files:**
- Modify: `.github/workflows/docker-publish.yml` (resolve loop line 38, build-args lines 98–105)
- Modify: `.github/workflows/docker-validate.yml` (resolve loop line 34, build-args lines 51–58)
- Modify: `README.md` (intro toolchain list lines 7–8, security-model line 97, Versions lines 150–155, build example lines 164–171, upstream-check paragraph lines 179–188)

**Interfaces:**
- Consumes: `UV_VERSION` build-arg from Task 1 (build now fails fast without it, so both workflows MUST pass it — this task closes that contract).
- Produces: no interface changes beyond wiring.

- [ ] **Step 1: Thread `UV_VERSION` through both workflows**

Add `UV_VERSION` to the key list in each "Resolve versions"/"Load versions.env" loop and `UV_VERSION=${{ env.UV_VERSION }}` to each build-args block, alphabetical-position consistent with the existing lists (after `UPSTREAM_IMAGE_DIGEST`, before `BUILDER_VERSION` to mirror `versions.env` order — pick one position and use it in both files).

- [ ] **Step 2: Update `README.md`**

- Intro (lines 7–8): toolchain list gains uv ("GitHub CLI, Docker CLI + compose plugin, `@opencode/cli`, and `uv`/`uvx`").
- Security model (line 97): "`uv`, `gitleaks`" → "`gitleaks`" as the runtime-install example.
- Versions (lines 150–152): pin list gains `UV_VERSION`.
- Build example (lines 164–171): add `--build-arg UV_VERSION="$UV_VERSION"`.
- Upstream-check paragraph (lines 179–185): enumeration gains "GitHub for new `astral-sh/uv` releases".

- [ ] **Step 3: Sanity-check the workflows**

Run: `grep -n UV_VERSION .github/workflows/docker-publish.yml .github/workflows/docker-validate.yml versions.env`
Expected: the key appears in both resolve loops and both build-args blocks; no other file references a differently-named variable.

- [ ] **Step 4: Commit**

```bash
git add .github/workflows/docker-publish.yml .github/workflows/docker-validate.yml README.md
git commit -m "feat: thread UV_VERSION through publish/validate workflows, docs"
```

### Task 4: End-to-end verification

**Files:** none modified — verification only. (Host quirks from the 2026-12-17 plan apply: buildx `docker-container` driver needs `--load`; prune if the host disk fills.)

**Interfaces:**
- Consumes: Tasks 1–3 complete.
- Produces: evidence the shipped image behaves per the Global Constraints.

- [ ] **Step 1: Local build with all pins**

```bash
set -a; . ./versions.env; set +a
docker build --load \
  --build-arg UPSTREAM_IMAGE_DIGEST="$UPSTREAM_IMAGE_DIGEST" \
  --build-arg OPENCHAMBER_VERSION="$OPENCHAMBER_VERSION" \
  --build-arg OPENCODE_VERSION="$OPENCODE_VERSION" \
  --build-arg UV_VERSION="$UV_VERSION" \
  --build-arg GH_VERSION="$GH_VERSION" \
  --build-arg DOCKER_CLI_VERSION="$DOCKER_CLI_VERSION" \
  --build-arg DOCKER_COMPOSE_VERSION="$DOCKER_COMPOSE_VERSION" \
  --build-arg BUILDER_VERSION="$BUILDER_VERSION" \
  -t openchamber:uv-test .
```

Expected: green; smoke RUN prints `uv 0.14.0` / `uvx 0.14.0` matching the pin. Note the image size delta vs the pre-change local image (~+44 MB).

- [ ] **Step 2: Isolated smoke battery (loopback port, no volumes, throwaway container name)**

- `docker run --rm openchamber:uv-test uv --version` → `uv 0.14.0 …` (equals `$UV_VERSION`); `uvx --version` likewise.
- Fail-fast intact: run without `OPENCHAMBER_UI_PASSWORD` → exit 1 with the entrypoint error.
- Server start → `/health` returns ok with the pinned `OPENCHAMBER_VERSION`.
- Review Focus 1 (online managed-Python path): in a temp workspace dir, `uv run python --version` succeeds (uv-managed download into the ephemeral layer — proves binaries-only scope works end to end).
- Review Focus 2 (intentional non-goals): `python3 --version` → system 3.13.5; `command -v python` → absent; `uv cache dir` under `$HOME` (ephemeral default, no `UV_*` env set: `printenv | grep ^UV_` empty).
- Remove the test container and image afterwards; the live deployment is untouched.

- [ ] **Step 3: CI confirmation (after merge)**

On the PR, `docker-validate` builds with the new arg (path triggers: `Dockerfile`, `versions.env`). On merge, the `versions.env` value change fires `docker-publish` (new `UV_VERSION` key + `BUILDER_VERSION` bump both count as value changes) publishing `2.10.2-2.6.0-0.2.0` etc., cosign-signed. First daily `upstream-check` run after merge is the real-world proof of the uv resolution step (resolution itself is CI-only; locally it was verified by direct API call during planning: latest tag `0.14.0`).

- [ ] **Step 4: Commit fixes (only if Step 2 found defects)**

Add only the exact files the fixes touched (name them in the `git add` explicitly — never `-A` in this repo, unrelated staged work must not ride along), then:

```bash
git commit -m "fix: uv image smoke corrections"
```
