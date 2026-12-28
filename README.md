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

Concurrent linkding-ssg runs would render into the same output tree, so the
image holds a `flock` in its data volume (`/data/.linkding-ssg.lock`) for the
life of the process; another run waits up to `LINKDING_SSG_LOCK_TIMEOUT` seconds
(default 1800) and exits 75 if it never gets it. Set `LINKDING_SSG_LOCK_FILE` to
move the lock, or to an empty value to skip locking. The orchestrator adds its
own read-mostly lock at `data/orchestrator/linkding-ssg.lock` so a busy build
fails the step fast instead of starting a container that waits:

```sh
flock -w 1800 ./data/orchestrator/linkding-ssg.lock \
  docker compose run --rm linkding-ssg sync
```

A publish rsyncs `/out/<site>` to its remote host, so two at once would fight
over the same tree. `outpost-publish --lock` serializes them on
`data/orchestrator/publish.lock`, which the orchestrator passes for every tick;
a manual publish takes the same lock and waits up to `PUBLISH_LOCK_WAIT`
(default `30m`):

```sh
docker compose run --rm outpost-publish publish links.lmorchard.com \
  --lock /state/publish.lock --lock-wait 30m
```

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
