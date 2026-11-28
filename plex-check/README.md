# plex-check

Run from any container that can reach Plex:

    docker build -t plex-check plex-check
    docker run --rm --network <plex-network> -e PLEX_URL=http://plex:32400 -e PLEX_TOKEN=xxxx plex-check

Per library it lists, resolves one item, checks the file exists/is readable (`checkFiles=1`), then streams the first 1 KB.
Each FAIL line names the likely cause (DNS, refused, timeout, bad token, empty library, missing mount, permissions, empty stream). Exit 1 on any failure.

Pass `--all` (optionally `-e SAMPLE_SIZE=10`, default 5) to check several items per library, picked at random (no repeats) instead of just one.

`--json` prints one line, e.g. `{"ok":false,"exit":1,"checks":[{"status":"fail","check":"lib[Movies]","detail":"..."}]}`, for monitoring. Exit code is unchanged.

For continuous monitoring see `docker-compose.example.yml`: a sidecar whose health status is this script's result. Each result is stored as one line of `--json` output: `docker inspect plex-check | jq -r '.[0].State.Health.Log[-1].Output' | jq .`
