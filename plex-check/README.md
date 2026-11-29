# plex-check

Run from any container that can reach Plex:

    docker run --rm --network <plex-network> -e PLEX_URL=http://plex:32400 -e PLEX_TOKEN=xxxx ghcr.io/jubblin/plex-check/plex-check:0.1

Or from source: `docker build -t plex-check plex-check`, then run `plex-check` instead of the ghcr image. `0.1` follows patch releases; use `0.1.0` to pin exactly, or verify by digest (see Container pipeline).

**Where do I see results?** With the compose example the container just sleeps and the check runs as its Docker healthcheck every 5 minutes, and each run writes to the container log:

    docker logs --tail 20 plex-check

A passing run is one line (`2026-11-29T14:16:16Z plex-check ok libs=2 checked=10 skipped=1 seed=123 took=1s`); a failing run logs `plex-check FAIL seed=...` followed by every FAIL line. Tokens are redacted. `LOG_STDOUT=0` in `.env` turns this off, and the log is rotated (1 MB x 3 files). **Run a check right now** and read the result on your terminal: `docker exec plex-check /plex-check.sh --all`. `docker ps` shows `starting` until the first check has run, then `healthy`, or `unhealthy` after 2 failed checks in a row (failures in the first 3 minutes are ignored). Latest health result as JSON: `docker inspect plex-check | jq -r '.[0].State.Health.Log[-1].Output' | jq .`. With `PROM_FILE` set, metrics are also in the `promtext` volume and, with the monitoring overlay, in Prometheus. The healthcheck writes to the container log through `/proc/1/fd/1`; that and the log rotation are *(untested in real Docker: if `docker logs` stays empty, use the commands above)*.

Per library it lists, resolves one item, checks the file exists/is readable (`checkFiles=1`), then streams the first 1 KB.
Each FAIL line names the likely cause (DNS, refused, timeout, bad token, empty library, missing mount, permissions, empty stream). Exit 1 on any failure.

Photo libraries are skipped (printed as `SKIP`, not counted in `plex_check_scope_*`, never a failure). Pass `--photos` or `-e PLEX_INCLUDE_PHOTOS=1` to check them too.

Pass `--all` (optionally `-e SAMPLE_SIZE=10`, default 5) to check several items per library, picked at random (no repeats) instead of just one.

`--json` prints one line, e.g. `{"ok":false,"exit":1,"checks":[{"status":"fail","check":"lib[Movies]","detail":"..."}]}`, for monitoring. Exit code is unchanged.

For continuous monitoring see `docker-compose.example.yml`: a sidecar whose health status is this script's result. Each result is stored as one line of `--json` output: `docker inspect plex-check | jq -r '.[0].State.Health.Log[-1].Output' | jq .`

Set `PROM_FILE=/dir/plex_check.prom` to also write Prometheus metrics for node_exporter's textfile collector (written atomically on every run): `plex_check_up`, `plex_check_exit_code`, `plex_check_last_run_timestamp_seconds`, `plex_check_duration_seconds`, and per-library `plex_check_scope_ok{scope="lib[Movies]"}` / `plex_check_scope_samples`, `plex_check_scope_failures` (failing sampled items; a ratio of failures to samples estimates how widespread the problem is). Stages before the libraries appear as scopes `reach`, `auth`, `sections`. Alert on `plex_check_up == 0` and on `time() - plex_check_last_run_timestamp_seconds > 900` (check stopped running).

The compose example also has `plex-autoheal` (opt-in: it only starts with `docker compose --profile autoheal up -d`; a plain `up -d` runs just the check), which restarts the `plex` container when `plex-check` is unhealthy, at most once per `COOLDOWN` seconds of Plex uptime and at most `MAX_RESTARTS` (3) per rolling 24h. After that it logs once and stops until `plex-check` recovers; the count is kept on the `autoheal-state` volume, so it survives recreating the container (`docker compose down -v` clears it). It reaches Docker through `docker-proxy` (tecnativa/docker-socket-proxy), which allows only reading containers and restart/stop/kill, on a private network; the raw socket is mounted only into the proxy. A restart fixes hangs, not bad mounts or permissions: if a restart doesn't clear the failure, read the FAIL reason.

Every run prints its seed (`seed=123` in text, `"seed"` in `--json`, `plex_check_seed` in Prometheus). To re-check the same items: `-e SEED=123`. Only reproducible while the library contents are unchanged.

Set `WEBHOOK_URL` (e.g. in `.env`) to get one POST when `plex-autoheal` hits its restart cap. The body is `{"text": "...", "content": "..."}`, which Slack, Mattermost and Discord incoming webhooks accept. It installs `curl` on first use, so the container needs internet access at that moment.

Recheck one item: `plex-check.sh --file "/data/Movies/X (2020)/X.mkv"` (path as Plex sees it) or `--item <ratingKey>`. `--file` relies on Plex's `file` filter and says so if it finds nothing; `--item` always works (the ratingKey is in Plex's URLs, `.../metadata/<key>`).

`DRY_RUN=1` (in `.env`) makes `plex-autoheal` only log `DRY RUN: ... would restart plex` once per unhealthy spell: nothing is restarted and nothing counts toward the cap. If `WEBHOOK_URL` is set it sends one test message at startup, so you can confirm the webhook works before it matters. Use it to see the check's behaviour before trusting it with restarts.

## Run against a real Plex

Commands marked *(untested)* have not been run against a real Plex or Docker yet; remove the label after your first successful run.

1. **Get a token.** Sign in to Plex Web, open any item, "Get Info" → "View XML"; copy `X-Plex-Token` from the URL. *(untested)*
2. **Find Plex's Docker network and name.** `docker inspect plex -f '{{json .NetworkSettings.Networks}}'` *(untested)*
3. **First run (one-off).** Use the network and container name from step 2: *(untested)*

       docker run --rm --network <plex-network> -e PLEX_URL=http://plex:32400 -e PLEX_TOKEN=xxxx ghcr.io/jubblin/plex-check/plex-check:0.1

   Expect exit 0 and one `ok lib[...]` line per library (photo libraries show `SKIP`). Then try `--all` for 5 items per library. *(untested)*
4. **Read FAIL lines.** `FAIL lib[X]: file missing on disk` = volume unmounted or path mismatch; `file not readable` = permissions/PUID,PGID; `library empty` = not mounted in the Plex container or not scanned; `token rejected` = wrong or expired `PLEX_TOKEN`; `connection refused` / `DNS` = wrong `PLEX_URL` or network.
5. **Reproduce a failure.** Every run prints `seed=N`; rerun with `-e SEED=N` for the same items, or `--item <ratingKey>` (the number in the `[recheck: ...]` hint). *(untested)*
6. **Continuous check.** Copy `docker-compose.example.yml`, put `PLEX_TOKEN` in `.env`, set the Plex network, then `docker compose up -d`. It pulls `ghcr.io/jubblin/plex-check/plex-check:${PLEX_CHECK_VERSION:-0.1}`; to build from source use `-f docker-compose.example.yml -f docker-compose.build.yml up -d --build`. *(untested)*
7. **Autoheal, safely.** Start with `DRY_RUN=1` in `.env`, then `docker compose --profile autoheal up -d` and watch for `DRY RUN: ... would restart plex`. Remove `DRY_RUN` to allow real restarts. *(untested)*
8. **Monitoring.** `docker compose -f docker-compose.example.yml -f docker-compose.monitoring.yml up -d` (see below). *(untested)*

## Example Prometheus alerts

For use with `PROM_FILE` + node_exporter (check runs every 5 min in the compose example, so `for` spans at least two runs):

```yaml
groups:
  - name: plex-check
    rules:
      - alert: PlexNotServing
        expr: plex_check_up == 0
        for: 10m
        annotations:
          summary: "Plex is not serving content (see the check's FAIL lines for the cause)"

      - alert: PlexLibraryFailing
        expr: plex_check_scope_ok{scope=~"lib\\[.*\\]"} == 0
        for: 10m
        annotations:
          summary: "Plex library {{ $labels.scope }} failing sampled items"

      - alert: PlexLibraryMostlyFailing
        expr: plex_check_scope_failures / plex_check_scope_samples >= 0.5
        for: 10m
        annotations:
          summary: "Half or more of sampled items fail in {{ $labels.scope }}: likely a mount or permissions problem"

      - alert: PlexAutohealCapReached
        expr: plex_autoheal_restarts_24h >= plex_autoheal_restart_cap and on() plex_check_up == 0
        annotations:
          summary: "plex-autoheal used all its restarts in 24h and Plex is still down: fix it manually"

      - alert: PlexCheckStale
        expr: time() - plex_check_last_run_timestamp_seconds > 900
        annotations:
          summary: "plex-check has not written metrics for 15 minutes (the check itself stopped)"
```

`PlexNotServing` fires for any failure, so `PlexLibraryFailing` mainly adds the library name; drop one if you only want a single page. Libraries are sampled randomly, so a single flaky file can make `PlexLibraryFailing` flap: the `for: 10m` smooths that, and `PlexLibraryMostlyFailing` is the stricter signal. `PlexAutohealCapReached` needs `plex-autoheal` (it writes `plex_autoheal.prom` next to the check's file) and only fires while Plex is still down, so it clears once Plex recovers even though the restart count takes 24h to age out.

## Smoke test

`plex-check/smoke/smoke.sh` runs the check against a fake Plex (`smoke/mock_plex.py`) in healthy, missing-file, empty-library, bad-token, server-down and bad-argument cases, and asserts exit codes, `FAIL` reasons, `--json`, Prometheus output, `--file`/`--item`, `--all` and `SEED` behaviour. Needs `python3`, `curl`, `jq`. `smoke/smoke.sh --docker` tests the built image instead and lints the compose file (needs Docker). It does not start autoheal or a real Plex.

## Grafana dashboard

Import `grafana-dashboard.json` (Dashboards → Import) and pick your Prometheus data source. The `Instance` variable filters by the `instance` label (default: all). Panels: serving now, seconds since last check, autoheal restarts vs cap, check duration, serving timeline, failing share per library, per-scope status table. The autoheal panels stay empty unless `plex-autoheal` is running. Written by hand against the metric names, not exercised in a live Grafana.

### One-command monitoring stack

`docker-compose.monitoring.yml` adds node_exporter (reading the shared `promtext` volume), Prometheus (with the alert rules from `monitoring/alerts.yml`, a copy of the rules above) and Grafana with the data source and this dashboard provisioned, so nothing needs importing:

    echo GRAFANA_PASSWORD=choose-one >> .env
    docker compose -f docker-compose.example.yml -f docker-compose.monitoring.yml up -d

Needs `PROM_FILE` set on `plex-check` (it is in the example). Ports are bound to localhost. Alerts go to Alertmanager, which POSTs to `ALERT_WEBHOOK_URL` (set it in `.env`; read from a Compose secret, so it isn't in any file) when an alert fires and when it resolves, repeating every 4h while firing. Alertmanager sends **its own JSON format**, not Slack/Discord's `{"text":...}`: point it at something that accepts generic webhooks (n8n, Home Assistant, a small relay) or a Slack/Discord adapter. Requires Compose v2.23+ for the env-based secret. Not run against Docker yet. (`WEBHOOK_URL` for `plex-autoheal` is separate and uses the simple text format.)

## Container pipeline (GitHub Actions)

`.github/workflows/plex-check-image.yml` builds, validates, scans, publishes and signs the image:

1. **lint:** shellcheck, hadolint, compose files parse, Trivy secret + misconfiguration scan of the repo.
2. **test:** `smoke/smoke.sh` for the script and `smoke/smoke.sh --docker` for the built image, against a fake Plex.
3. **build:** build once and scan it with Trivy **and** Grype (either one finding a fixable HIGH/CRITICAL vulnerability fails the run; both reports go to the Security tab). Two scanners use different databases, so each can catch what the other misses, and they will sometimes disagree. Only then, on `main` (never PRs): push multi-arch to `ghcr.io/jubblin/plex-check/plex-check` with an SBOM and max-detail provenance, sign the digest with cosign keyless (GitHub OIDC, no keys to manage), and verify the signature before finishing.

Use it by digest and verify first:

    cosign verify ghcr.io/jubblin/plex-check/plex-check@sha256:<digest> \
      --certificate-oidc-issuer https://token.actions.githubusercontent.com \
      --certificate-identity-regexp '^https://github.com/Jubblin/plex-check/\.github/workflows/plex-check-image\.yml@'

Actions are pinned to commit SHAs (Dependabot keeps them current). The image runs as a non-root user. One-time setup on GitHub: enable code scanning, set the package's visibility, and protect `main` and `v*` tags. Accepting a known vulnerability is a reviewed, time-limited exception: see [`docs/vulnerability-exceptions.md`](../docs/vulnerability-exceptions.md). Not run yet: it has never executed on GitHub.

### Releases

`main` only takes squash merges, so the **PR title** becomes the commit message and decides the version. Use a Conventional Commit title (a PR-title check enforces `type: subject`):

| PR title | Bump | Example (from 0.2.0) |
|---|---|---|
| `version: ...` or any `!` / `BREAKING CHANGE` | major | `version: first stable release` -> 1.0.0 |
| `feat: ...` | minor | `feat: add --photos` -> 0.3.0 |
| anything else (`fix`, `docs`, `ci`, `chore`, `test`, `refactor`, ...) | patch | `docs: fix typo` -> 0.2.1 |

Major is major, including while the version is 0.x: the first `version:` merge takes 0.x to 1.0.0. Every merge that runs the pipeline releases at least a patch, docs-only changes under `plex-check/` included; changes outside `plex-check/**` and the workflow do not run the pipeline and release nothing. After the image is scanned, pushed, signed and verified, the pipeline creates the `vX.Y.Z` tag and GitHub release and tags the image `X.Y.Z`, `X.Y` and `latest`. A failed scan creates no tag. The rules are in `.releaserc.json`. The package's visibility (public or private) is set in the GitHub UI under the package settings, not by the pipeline.
