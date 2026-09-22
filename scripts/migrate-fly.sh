#!/usr/bin/env bash
# Runs Alembic migrations against the production database, using a one-off
# Fly Machine (the same "create it, run it, it exits and is destroyed"
# pattern as a scan-runner Machine — see scripts/entrypoint.sh's `migrate`
# role) instead of a long-lived box. Requires flyctl; no Docker needed.
#
# Usage: FLY_APP_NAME=veritech-scan ./scripts/migrate-fly.sh
set -euo pipefail

: "${FLY_APP_NAME:?Set FLY_APP_NAME (see docs/fly-deployment.md)}"
REGION="${FLY_PRIMARY_REGION:-iad}"

if ! command -v flyctl >/dev/null 2>&1 && ! command -v fly >/dev/null 2>&1; then
  echo "flyctl is required (https://fly.io/docs/flyctl/install/) — no Docker needed." >&2
  exit 1
fi
FLY_BIN="$(command -v flyctl || command -v fly)"

if ! command -v jq >/dev/null 2>&1; then
  echo "jq is required to read the currently deployed image reference." >&2
  exit 1
fi

echo "Looking up the currently deployed image for $FLY_APP_NAME..."
IMAGE="$("$FLY_BIN" machine list --app "$FLY_APP_NAME" --json | jq -r '.[0].config.image // empty')"
if [ -z "$IMAGE" ]; then
  echo "Could not determine the deployed image from 'fly machine list --json'." >&2
  echo "Make sure at least one Machine exists (run 'make fly-deploy' first)." >&2
  exit 1
fi
echo "Using image: $IMAGE"

echo "Running migrations in a one-off Machine (region: $REGION)..."
# The image's ENTRYPOINT is already /app/scripts/entrypoint.sh (see
# Dockerfile) — "migrate" becomes its argument, not a second copy of the
# script path.
#
# `flyctl machine run`'s default behavior blocks waiting to *observe* the
# Machine reach "started" via polling. `alembic upgrade head` against an
# already-current schema exits almost immediately, and with --rm the
# Machine self-destructs right after — the whole create->start->exit->
# destroy lifecycle can finish in ~15s. That's often faster than flyctl's
# poll interval, so it never catches the transient "started" state and
# times out after its full 5-minute default wait, reporting a false
# failure even though the migration already succeeded (verified in
# production on 2026-09-02: exit_code=0 in the Machine's own event log
# while flyctl reported "timeout ... to reach 'started'").
#
# --detach is meant to skip that wait, but it doesn't always: on
# 2026-09-22 `machine run --detach` itself still polled for "started" and
# timed out after 5 minutes — even though the Machine it launched had
# already run the migration (exit_code=0) and been destroyed within 17
# seconds. That's the same api.machines.dev polling flakiness
# .github/workflows/deploy.yml's `verify_deployed()` already works around
# for the app Machine, just hitting this one-off Machine instead. So we
# don't trust this command's exit code — we capture its output (which
# prints the Machine ID before any such timeout), then verify the
# Machine's *actual* state below regardless of how this call exited.
set +e
RUN_OUTPUT="$("$FLY_BIN" machine run "$IMAGE" "migrate" \
  --app "$FLY_APP_NAME" \
  --region "$REGION" \
  --rm \
  --detach 2>&1)"
set -e
echo "$RUN_OUTPUT"

MACHINE_ID="$(echo "$RUN_OUTPUT" | grep -oE 'Machine ID: [0-9a-f]+' | head -1 | awk '{print $NF}')"
if [ -z "$MACHINE_ID" ]; then
  echo "Could not determine the migration Machine's ID from 'flyctl machine run' output — the launch itself appears to have failed." >&2
  exit 1
fi

# Try the cheap path first: this returns immediately if the Machine is
# already destroyed, and usually is. Its own failure (including the false
# negative described above) isn't fatal — the retry loop below checks
# real state regardless of whether this observed it correctly.
echo "Waiting for migration Machine $MACHINE_ID to finish (up to 5m)..."
"$FLY_BIN" machine wait "$MACHINE_ID" --app "$FLY_APP_NAME" --state destroyed --wait-timeout 5m || \
  echo "machine wait didn't confirm completion (possibly the same polling flakiness) — verifying real state directly instead."

# Verify against the Machine's actual state/event log rather than trusting
# any single flyctl call, retrying the check itself with backoff since
# it hits the same API that was already flaky (mirrors verify_deployed()
# in .github/workflows/deploy.yml).
STATUS_OUTPUT=""
EXIT_CODE=""
TRIES=0
while [ "$TRIES" -lt 6 ]; do
  TRIES=$((TRIES + 1))
  STATUS_OUTPUT="$("$FLY_BIN" machine status "$MACHINE_ID" --app "$FLY_APP_NAME" 2>&1 || true)"
  if echo "$STATUS_OUTPUT" | grep -qE '^State: *destroyed'; then
    EXIT_CODE="$(echo "$STATUS_OUTPUT" | grep -oE 'exit_code=-?[0-9]+' | head -1 | cut -d= -f2)"
    break
  fi
  sleep 10
done
echo "$STATUS_OUTPUT"

if [ -z "$EXIT_CODE" ]; then
  echo "Migration Machine $MACHINE_ID never reached a confirmed 'destroyed' state after $TRIES checks — see output above." >&2
  exit 1
fi
if [ "$EXIT_CODE" != "0" ]; then
  echo "Migration Machine exited with code $EXIT_CODE — see output above." >&2
  exit 1
fi

echo "Migrations complete."
