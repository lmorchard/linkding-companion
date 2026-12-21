# Deploying the feedspool freshness sidecar

Makes the published blogroll sort by recency and hide dormant feeds. Three
components, each optional, each degrading to previous behaviour when absent:

```
feedspool  --export --format json-->  feeds.json
linkding-to-opml  --feedspool-metadata-->  blogroll.opml  (feedspool:lastPost="…")
blog <blogroll-opml sort="freshness" dormant-days="730">  → sorted + filtered
```

## Two hard prerequisites — both are image builds, not config

Verified on `myriad-docker` 2026-12-20. **Neither is satisfied yet.**

| Component | PR | Running image | Status |
|---|---|---|---|
| `feedspool` | [#116](https://github.com/lmorchard/feedspool-go/pull/116) | 5 days old, `export --format` = `opml\|text` only | ❌ blocked |
| `linkding-to-opml` | [#10](https://github.com/lmorchard/linkding-to-opml/pull/10) | 22 h old, no `--feedspool-metadata` | ❌ blocked |

Probe either one directly rather than trusting image age:

```bash
docker exec feedspool feedspool export --help        # want: opml|text|json
docker compose run --rm --no-deps linkding-to-opml export --help | grep feedspool-metadata
```

Until both merge and CI republishes the images, everything below is inert.
Setting the env var early is *safe* — linkding-to-opml warns and exports
unannotated if the file is missing — but it produces nothing.

## Step 1 — generate the sidecar on feedspool's hourly build

feedspool already runs its own crontab (`CRON_SCHEDULE=0 * * * *`,
`docker-entrypoint.sh`), invoking `purge && build` in `/data`. PR #116 extends
that entrypoint with an opt-in env var — **the scheduled export is included in
the PR**, so this step is a one-line compose change rather than a host crontab:

```yaml
environment:
  CRON_SCHEDULE: "0 * * * *"
  FEEDSPOOL_JSON_SIDECAR: /data/feeds.json   # <- add
```

Unset, the generated crontab line is byte-identical to before (verified). Set,
the chain becomes:

```sh
purge && build; rc=$?; feedspool export --format json feeds.json; exit $rc
```

Notes:

- Price of entry: the host compose pins `lmorchard/feedspool@sha256:…` with
  `pull_policy: never`, so deploying this means **bumping the digest** after the
  image is republished. (Or `start.sh`, which pins `lmorchard/feedspool:v1.2.1`.)
- The export runs after `build` so it reports the freshness `build` just fetched.
  `;` rather than `&&` on purpose: it runs even when `build` exits non-zero on a
  partial feed-list fetch, then re-raises build's exit code so the documented
  failure policy still surfaces in `docker logs`. Verified for exit 0/1/3.
- `pubDate` truncates to midnight, equal at `:00` with the linkding-to-opml job
  at `:15`. That job reads the *previous* hour's file — up to 60 min of staleness,
  which the blogroll's relative-age labels simply absorb.
- Do **not** add an inline `docker exec` cron from the host instead: its cwd
  differs from the running container's, so it could resolve a different
  `feeds.db` via the default `-d ./feeds.db`.
- The write is atomic and chmod 0644 (see #116) — required, since a different
  container reads this file and `os.CreateTemp` would otherwise leave 0600.

## Step 2 — mount and consume it in linkding-companion

**Already prepared** in this repo (uncommitted):

- `compose.yml` — `LINKDING_TO_OPML_FEEDSPOOL_METADATA: ${…:-}` on the service.
- `compose.override.yml` — `- /home/lmorchard/docker/feedspool/data:/feedspool:ro`.
- `.env.example` — documented, commented out.

Activate by setting it in the host's `.env`:

```
LINKDING_TO_OPML_FEEDSPOOL_METADATA=/feedspool/feeds.json
```

The mount is `:ro` deliberately — this job must never write into feedspool's dir.

## Step 3 — verify

After the next `:15` run, confirm hints actually landed. The exporter logs a
ratio, and a zero-match pass warns (`No outline matched the feedspool metadata`)
— that warning is the drift signal, since a low fill rate is otherwise invisible:

```bash
curl -s https://links.lmorchard.com/blogroll.opml | grep -c 'feedspool:lastPost'
curl -s https://links.lmorchard.com/blogroll.opml | grep -o 'feedspool:[A-Za-z]*' | sort -u
```

Want: ~165 matches out of 166 outlines (one blogroll feed has no feedspool
record). Then the blog's `<blogroll-opml dormant-days="730">` drops ~23 and the
page sorts by recency.

## Ordering vs the blog change

The blog change (`sort="freshness" dormant-days="730"`) is **already committed**
and pushed *last* on purpose: it degrades safely, so it is live-but-inert until
the pipe lands. Confirmed by rendering the committed component against the
currently-published (unannotated) OPML — it falls back to **title order, 166
shown, 0 filtered**, i.e. a plain alphabetical list.

So the blog commit can go any time; it starts working the moment the sidecar does.
