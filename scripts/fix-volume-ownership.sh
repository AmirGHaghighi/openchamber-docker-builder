#!/bin/sh
# One-shot: chown the compose volumes to UID:GID (default 1000:1000).
#
# Why: this image runs as root, so everything written into the volumes is
# root-owned. The upstream base image runs as UID 1000 — a non-root image
# cannot write root-owned volumes. Run this BEFORE the first start of a
# non-root image; pass 0:0 to switch ownership back to root.
#
# Usage:
#   ./scripts/fix-volume-ownership.sh            # -> 1000:1000 (for non-root)
#   ./scripts/fix-volume-ownership.sh 0:0        # -> root (for this image)
#
# Notes:
# - Run with the stack stopped (docker compose down) for a clean pass.
# - Needs the root image: chown requires root. Once the stack runs
#   non-root, this script cannot run anymore — plan the switch carefully.
# - Covers the five named volumes. The bind-mounted ./workspaces holds
#   host-side user files and is NOT touched; fix its ownership on the host
#   if needed.
set -eu
cd "$(dirname "$0")/.."

OWNER="${1:-1000:1000}"
if ! printf '%s' "$OWNER" | grep -Eq '^[0-9]+:[0-9]+$'; then
  echo "usage: $0 [UID:GID]  (e.g. 1000:1000 or 0:0)" >&2
  exit 1
fi

VOLUME_PATHS="/home/openchamber/.config/openchamber \
/home/openchamber/.local/share/opencode \
/home/openchamber/.local/state/opencode \
/home/openchamber/.config/opencode \
/home/openchamber/.ssh"

echo "chown -R ${OWNER} in the compose volumes (image must run as root)..."
# The compose service requires OPENCHAMBER_UI_PASSWORD at config time; the
# value is unused because the entrypoint is replaced below.
OPENCHAMBER_UI_PASSWORD="${OPENCHAMBER_UI_PASSWORD:-ownership-migration}" \
  docker compose run --rm --entrypoint sh openchamber \
    -c "chown -R ${OWNER} ${VOLUME_PATHS} && ls -ldn ${VOLUME_PATHS}"
echo "done."