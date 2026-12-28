#!/usr/bin/env bash
set -uo pipefail

PROJECT_DIR="${HOST_STACK_DIR:?HOST_STACK_DIR must be set}"
STATE_DIR="/state"
COUNTER_FILE="$STATE_DIR/tick-count"

# linkding-ssg renders into /out, and a manual run on the host can start at any
# time. Both sides take this one lock file, so a tick waits for the human
# instead of building on top of the same output. The host path is
# <stack>/data/orchestrator/linkding-ssg.lock; the manual command is documented
# next to the linkding-ssg service in compose.yml.
SSG_LOCK="$STATE_DIR/linkding-ssg.lock"
SSG_LOCK_TIMEOUT="${LINKDING_SSG_LOCK_TIMEOUT:-1800}"

# outpost-publish holds this lock for a whole publish, so a tick and a manual
# rsync cannot rewrite the same remote tree at once. Both are containers, so the
# path is the one they share through <stack>/data/orchestrator.
PUBLISH_LOCK="$STATE_DIR/publish.lock"
PUBLISH_LOCK_WAIT="${PUBLISH_LOCK_WAIT:-30m}"

mkdir -p "$STATE_DIR"
tick=0
if [ -f "$COUNTER_FILE" ]; then
    tick="$(cat "$COUNTER_FILE" 2>/dev/null || echo 0)"
fi
tick=$((tick + 1))
echo "$tick" > "$COUNTER_FILE"

echo "=== linkding-companion pipeline tick #$tick started: $(date -u '+%Y-%m-%dT%H:%M:%SZ') ==="

failures=0

COMPOSE_FILES=(-f /stack/compose.yml)
if [ -f /stack/compose.override.yml ]; then
    COMPOSE_FILES+=(-f /stack/compose.override.yml)
fi

ENV_ARGS=()
if [ -f /stack/.env ]; then
    ENV_ARGS=(--env-file /stack/.env)
fi

# run_step [--lock FILE SECONDS] NAME [ARGS...]
#
# Runs one compose service. With --lock, the step first waits up to SECONDS for
# FILE, so a manual host run holding the same lock makes the tick wait rather
# than collide. A lock that stays busy past the timeout fails the step loudly.
# BusyBox flock has no -w (only -n or wait forever), so the bound comes from
# timeout: it interrupts the blocking flock(2) with SIGTERM.
run_step() {
    local lock="" wait_seconds=0
    if [ "${1:-}" = "--lock" ]; then
        lock="$2"
        wait_seconds="$3"
        shift 3
    fi
    local name="$1"
    shift

    echo "--- step: $name ---"

    local fd
    if [ -n "$lock" ]; then
        exec {fd}>"$lock"
        if ! timeout "$wait_seconds" flock "$fd"; then
            exec {fd}>&-
            echo "--- step $name: FAILED (lock $lock still held after ${wait_seconds}s) ---" >&2
            failures=$((failures + 1))
            return 1
        fi
        echo "waiting done: holding $lock for $name"
    fi

    local rc=0
    docker compose "${COMPOSE_FILES[@]}" "${ENV_ARGS[@]}" --project-directory "$PROJECT_DIR" run --rm --no-deps "$name" "$@" || rc=$?

    if [ -n "$lock" ]; then
        exec {fd}>&-
    fi

    if [ "$rc" -eq 0 ]; then
        echo "--- step $name: ok ---"
        return 0
    fi
    echo "--- step $name: FAILED (exit $rc) ---" >&2
    failures=$((failures + 1))
    return 1
}

# 1. Inbound syncs (write to Linkding sequentially)
[ "${ENABLE_GITHUB_STARS:-true}" = "true" ] && run_step github-stars-linkding-sync || true
[ "${ENABLE_PRINTABLES:-true}" = "true" ] && run_step printables-linkding-sync || true

youtube_every_n="${YOUTUBE_EVERY_N:-24}"
if [ "${ENABLE_YOUTUBE:-false}" = "true" ] && [ "$((tick % youtube_every_n))" -eq 1 -o "$youtube_every_n" -le 1 ]; then
    run_step youtube-to-linkding || true
fi

# Push queued watch-later bookmarks into the YouTube playlist. Runs after the
# inbound syncs so a video queued this tick can go out this tick, and before
# the OPML export so the ordering of Linkding writes stays predictable.
#
# Default hourly (EVERY_N=1) because the queue is small and the job is cheap:
# one Linkding query plus one API call per new video. A dead OAuth grant makes
# the step exit 3 and fire an ntfy alert without touching the queue.
watchlater_every_n="${YOUTUBE_WATCHLATER_EVERY_N:-1}"
if [ "${ENABLE_YOUTUBE_WATCHLATER:-false}" = "true" ] && [ "$((tick % watchlater_every_n))" -eq 1 -o "$watchlater_every_n" -le 1 ]; then
    run_step youtube-watchlater || true
fi

# 2. OPML export
[ "${ENABLE_OPML:-true}" = "true" ] && run_step linkding-to-opml || true

# 3. Static site generators (sequential, never starving Linkding)
[ "${ENABLE_TOOLS_SSG:-true}" = "true" ] && run_step tools-ssg || true
[ "${ENABLE_WISHLIST_SSG:-true}" = "true" ] && run_step linkding-wishlist-ssg || true

every_n="${LINKDING_SSG_EVERY_N:-2}"
if [ "${ENABLE_LINKDING_SSG:-true}" = "true" ] && [ "$((tick % every_n))" -eq 1 -o "$every_n" -le 1 ]; then
    run_step --lock "$SSG_LOCK" "$SSG_LOCK_TIMEOUT" linkding-ssg || true
fi

# 4. Publish built sites
if [ "${ENABLE_PUBLISH:-false}" = "true" ]; then
    run_step outpost-publish publish --all --verbose \
        --lock "$PUBLISH_LOCK" --lock-wait "$PUBLISH_LOCK_WAIT" || true
fi

# 5. Social/forum syndication (reads Linkding + blog RSS; runs after site publish)
lemmy_every_n="${LEMMY_EVERY_N:-1}"
if [ "${ENABLE_LEMMY:-false}" = "true" ] && [ "$((tick % lemmy_every_n))" -eq 1 -o "$lemmy_every_n" -le 1 ]; then
    run_step linkding-to-lemmy || true
fi

echo "=== linkding-companion pipeline finished (failures=$failures): $(date -u '+%Y-%m-%dT%H:%M:%SZ') ==="
[ "$failures" -eq 0 ]
