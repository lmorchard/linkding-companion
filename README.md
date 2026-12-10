# linkding-companion

A Docker Compose stack uniting [Linkding](https://linkding.link/) with its companion ingest, OPML export, static-site-generator, and publishing containers.

Every companion container follows one normalized one-shot interface:
- **Env:** `LINKDING_URL`, `LINKDING_TOKEN` (and optional `CDP_URL`)
- **Mounts:** `/data` for persistent state/cache/DBs, `/out` for generated artifacts
- **Execution:** Runs its job once and exits (no embedded `crond` per container)

## Included Services

| Service | Direction | Purpose |
|---|---|---|
| `linkding` | Hub | Linkding bookmark server |
| `orchestrator` | Control | Runs enabled jobs sequentially on `ORCHESTRATOR_SCHEDULE` |
| `github-stars-linkding-sync` | Inbound | Syncs GitHub stars with `starred_at` backdating |
| `printables-linkding-sync` | Inbound | Syncs Printables collections into Linkding |
| `youtube-to-linkding` | Inbound | Scrapes signed-in YouTube subscriptions via `agent-browser` CDP |
| `linkding-to-opml` | Outbound | Exports tagged bookmarks into `/out/opml/feeds.opml` |
| `tools-ssg` | Outbound | Builds `tools.lmorchard.com` into `/out/tools.lmorchard.com` |
| `linkding-wishlist-ssg` | Outbound | Scrapes prices & builds wishlist into `/out/wishlist.lmorchard.com` |
| `linkding-ssg` | Outbound | Builds searchable archive + Pagefind into `/out/links.lmorchard.com` |
| `outpost-publish` | Publish | Publishes `/out/<site>` to static hosting via key-isolated `rsync` |

## Mode 1: Sequential Orchestrator (Recommended)

Running the jobs one after another avoids overlapping CPU/I/O spikes and keeps Linkding responsive:

```sh
cp .env.example .env
# Set HOST_STACK_DIR=$PWD, LINKDING_TOKEN, GITHUB_TOKEN, etc.

docker compose --profile jobs build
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

## Mode 2: External Cron (Without the Orchestrator)

If you prefer host cron or systemd timers over giving an orchestrator container access to `/var/run/docker.sock`, start only `linkding` and schedule the one-shot jobs externally:

```sh
docker compose up -d linkding
```

Example host crontab entries:

```cron
15 * * * * cd /path/to/linkding-companion && docker compose run --rm github-stars-linkding-sync
20 * * * * cd /path/to/linkding-companion && docker compose run --rm printables-linkding-sync
25 */2 * * * cd /path/to/linkding-companion && docker compose run --rm linkding-ssg
45 * * * * cd /path/to/linkding-companion && docker compose run --rm linkding-wishlist-ssg
53 * * * * cd /path/to/linkding-companion && docker compose run --rm tools-ssg
55 * * * * cd /path/to/linkding-companion && docker compose run --rm linkding-to-opml
```
