# fix-up

A new project created with Intent.

## Plex library check

[`plex-check/`](plex-check/) tests that a Plex server really serves content from each library, and names the likely cause when it doesn't.

```
plex-check.sh ──► Plex API: reach → token → per library: list, file exists/readable, stream first 1 KB
      │
      ├─ text / --json / PROM_FILE (Prometheus textfile)   exit 0 = all serving
      │
      └─ compose healthcheck (plex-check) ─► plex-autoheal ─► docker-proxy ─► restart plex
                                              (cooldown, max 3 per 24h, webhook at the cap)
```

- **One-off:** `docker run --rm --network <net> -e PLEX_URL=... -e PLEX_TOKEN=... ghcr.io/jubblin/plex-check/plex-check:0.1 [--all] [--json]` (or `docker build -t plex-check plex-check` to build from source)
- **Continuous:** copy `plex-check/docker-compose.example.yml` and set `PLEX_TOKEN` (and optionally `WEBHOOK_URL`). Add `--profile autoheal` to also run the auto-restart (opt-in; try `DRY_RUN=1` first).
- **Results:** the compose container's `docker logs` are empty by design; use `docker inspect plex-check | jq -r '.[0].State.Health.Log[-1].Output' | jq .` or `docker exec plex-check /plex-check.sh --all` (details in [plex-check/README.md](plex-check/README.md)).
- **Reproduce a failure:** every run prints its `seed`; rerun with `SEED=<n>`.

Details and limits: [plex-check/README.md](plex-check/README.md). Self-test: `plex-check/smoke/smoke.sh` (runs against a fake Plex). Not yet run against a live Plex server.
