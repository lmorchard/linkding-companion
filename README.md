# linkding-companion

A Docker Compose companion stack for an existing [Linkding](https://linkding.link/) instance, uniting its inbound syncs, OPML export, static-site generators, and static-site publisher without bundling or managing Linkding itself.

Every companion container follows one normalized one-shot interface:
- **Env:** `LINKDING_URL`, `LINKDING_TOKEN` (and optional `CDP_URL`)
- **Mounts:** `/data` for persistent state/cache/DBs, `/out` for generated artifacts
- **Execution:** Runs its job once and exits (no embedded `crond` per container)

## Included Services

| Service | Direction | Purpose |
|---|---|---|
| `orchestrator` | Control | Runs enabled jobs sequentially on `ORCHESTRATOR_SCHEDULE` |
| `github-stars-linkding-sync` | Inbound | Syncs GitHub stars with `starred_at` backdating |
| `printables-linkding-sync` | Inbound | Syncs Printables collections into Linkding |
| `youtube-to-linkding` | Inbound | Scrapes signed-in YouTube subscriptions via `agent-browser` CDP |
| `youtube-watchlater` | Outbound | Pushes Linkding `watch-later` bookmarks into a playlist the account owns |
| `linkding-to-opml` | Outbound | Exports tagged bookmarks into `/out/opml/feeds.opml` |
| `tools-ssg` | Outbound | Builds `tools.lmorchard.com` into `/out/tools.lmorchard.com` |
| `linkding-wishlist-ssg` | Outbound | Scrapes prices & builds wishlist into `/out/wishlist.lmorchard.com` |
| `linkding-ssg` | Outbound | Builds searchable archive + Pagefind into `/out/links.lmorchard.com` |
| `outpost-publish` | Publish | Publishes `/out/<site>` to static hosting via key-isolated `rsync` |
| `linkding-to-lemmy` | Outbound | Posts shared Linkding notes & blog RSS entries to Lemmy |

## Mode 1: Sequential Orchestrator (Recommended)

Running the jobs one after another avoids overlapping CPU/I/O spikes and keeps your peer Linkding instance responsive:

```sh
cp .env.example .env
# Set HOST_STACK_DIR=$PWD, LINKDING_URL, LINKDING_TOKEN, GITHUB_TOKEN, etc.

docker compose --profile jobs pull   # or --profile jobs build from sibling checkouts
docker compose up -d
```

Trigger a single manual pipeline run:

```sh
docker compose run --rm --no-deps orchestrator once
```

Run an individual tool ad-hoc:

```sh
docker compose run --rm linkding-to-opml
```

linkding-ssg writes into a shared output tree, so a manual run must take the
lock the orchestrator holds while a tick renders:

```sh
flock -w 1800 ./data/orchestrator/linkding-ssg.lock \
  docker compose run --rm linkding-ssg sync
```

The tick waits up to `LINKDING_SSG_LOCK_TIMEOUT` seconds (default 1800) for that
lock and fails the step only if it stays held, so a long manual build delays a
tick instead of being overwritten by one.

## Mode 2: External Cron (Without the Orchestrator)

If you prefer host cron or systemd timers over giving an orchestrator container access to `/var/run/docker.sock`, skip `docker compose up -d` and drive the one-shot jobs directly against your Linkding instance:

```cron
15 * * * * cd /path/to/linkding-companion && docker compose run --rm github-stars-linkding-sync
20 * * * * cd /path/to/linkding-companion && docker compose run --rm printables-linkding-sync
25 */2 * * * cd /path/to/linkding-companion && flock -w 1800 ./data/orchestrator/linkding-ssg.lock docker compose run --rm linkding-ssg
45 * * * * cd /path/to/linkding-companion && docker compose run --rm linkding-wishlist-ssg
53 * * * * cd /path/to/linkding-companion && docker compose run --rm tools-ssg
55 * * * * cd /path/to/linkding-companion && docker compose run --rm linkding-to-opml
```
