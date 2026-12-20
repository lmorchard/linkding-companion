#!/usr/bin/env bash
set -uo pipefail

PROJECT_DIR="${HOST_STACK_DIR:?HOST_STACK_DIR must be set}"
STATE_DIR="/state"
COUNTER_FILE="$STATE_DIR/tick-count"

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

run_step() {
    local name="$1"
    shift
    echo "--- step: $name ---"
    if docker compose "${COMPOSE_FILES[@]}" "${ENV_ARGS[@]}" --project-directory "$PROJECT_DIR" run --rm --no-deps "$name" "$@"; then
        echo "--- step $name: ok ---"
        return 0
    else
        echo "--- step $name: FAILED (exit $?) ---" >&2
        failures=$((failures + 1))
        return 1
    fi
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
    run_step linkding-ssg || true
fi

# 4. Publish built sites
if [ "${ENABLE_PUBLISH:-false}" = "true" ]; then
    run_step outpost-publish publish --all --verbose || true
fi

# 5. Social/forum syndication (reads Linkding + blog RSS; runs after site publish)
lemmy_every_n="${LEMMY_EVERY_N:-1}"
if [ "${ENABLE_LEMMY:-false}" = "true" ] && [ "$((tick % lemmy_every_n))" -eq 1 -o "$lemmy_every_n" -le 1 ]; then
    run_step linkding-to-lemmy || true
fi

echo "=== linkding-companion pipeline finished (failures=$failures): $(date -u '+%Y-%m-%dT%H:%M:%SZ') ==="
[ "$failures" -eq 0 ]
