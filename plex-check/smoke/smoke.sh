#!/bin/sh
# One-command smoke test: runs plex-check against a fake Plex in each success/failure mode.
#   smoke/smoke.sh            test ../plex-check.sh directly (needs python3, curl, jq)
#   smoke/smoke.sh --docker   build the image and test that instead (also lints the compose file)
# Covers the check only; autoheal/compose runtime needs a real Docker host and Plex.
cd "$(dirname "$0")" || exit 2
PORT=${PORT:-32499}; URL=http://127.0.0.1:$PORT; pass=0; failn=0; D=$(mktemp -d)
python3 mock_plex.py "$PORT" & MOCK=$!
trap 'kill $MOCK 2>/dev/null; rm -rf "$D"' EXIT
for _ in 1 2 3 4 5 6 7 8 9 10; do curl -fs "$URL/identity" >/dev/null 2>&1 && break; sleep 0.3; done

if [ "$1" = --docker ]; then
  docker build -q -t plex-check-smoke .. >/dev/null || exit 2
  chmod 777 "$D"   # the image runs as a non-root user and writes the prom file here
  run() { docker run --rm --network host -v "$D:/out" -e PLEX_URL -e PLEX_TOKEN -e SEED -e SAMPLE_SIZE -e PLEX_INCLUDE_PHOTOS -e LOG_STDOUT \
            ${PROM_FILE:+-e PROM_FILE=/out/p.prom} plex-check-smoke "$@"; }
else
  run() { sh ../plex-check.sh "$@"; }
fi
mode() { curl -fs "$URL/__mode/$1" >/dev/null; }

# t NAME EXPECTED_RC REGEX [args...]   (env: PLEX_URL, PLEX_TOKEN set by caller)
t() {
  name=$1; want=$2; re=$3; shift 3
  out=$(run "$@" 2>&1); rc=$?
  if [ "$rc" = "$want" ] && echo "$out" | grep -Eq "$re"; then pass=$((pass+1)); echo "PASS $name"
  else failn=$((failn+1)); echo "FAIL $name (rc=$rc, want $want, /$re/)"; echo "$out" | sed 's/^/     /'; fi
}
export PLEX_URL=$URL PLEX_TOKEN=good TIMEOUT=5

mode ok
t "healthy: all libraries serve"   0 'ok +lib\[Movies\]'
t "photo library skipped by default" 0 'SKIP +lib\[Photos\]|SKIP lib\[Photos\]'
t "photo skipped: not in --json checks" 0 '"ok":true' --json
[ "$(run --json | grep -c Photos)" = 0 ] && { pass=$((pass+1)); echo "PASS skipped photos not counted"; } || { failn=$((failn+1)); echo "FAIL skipped photos leaked into --json"; }
PLEX_INCLUDE_PHOTOS=1 t "PLEX_INCLUDE_PHOTOS=1 checks photos" 0 'ok +lib\[Photos\]'
t "--photos checks photos"         0 'ok +lib\[Photos\]' --photos
t "healthy: summary line"          0 'all libraries serving'
t "healthy --all: 5 per library"   0 'all libraries serving' --all
n=$(run --all 2>&1 | grep -c '^ok .*lib\[')
[ "$n" = 10 ] && { pass=$((pass+1)); echo "PASS --all samples 5 per library"; } || { failn=$((failn+1)); echo "FAIL --all sample count ($n, want 10)"; }
dup=$(SEED=1 run --all 2>&1 | grep -o '/data/[0-9]*' | sort | uniq -d)
[ -z "$dup" ] && { pass=$((pass+1)); echo "PASS no repeated items"; } || { failn=$((failn+1)); echo "FAIL repeated items: $dup"; }
a=$(SEED=42 run --all 2>&1 | sed 's/ in [0-9.]*s//'); b=$(SEED=42 run --all 2>&1 | sed 's/ in [0-9.]*s//')
[ "$a" = "$b" ] && { pass=$((pass+1)); echo "PASS same SEED, same sample"; } || { failn=$((failn+1)); echo "FAIL SEED not reproducible"; }
c=$(SEED=43 run --all 2>&1 | sed 's/ in [0-9.]*s//')
[ "$a" != "$c" ] && { pass=$((pass+1)); echo "PASS different SEED, different sample"; } || { failn=$((failn+1)); echo "FAIL SEED has no effect"; }
t "--file finds item"              0 'file serving' --file /data/101.mkv
t "--file unknown path"            1 'not found in Plex' --file /data/nope.mkv
t "--item"                         0 'file serving' --item 201
t "--item rejects junk"            2 'ratingKey number' --item 12x

mode missing
t "missing file: names cause+key"  1 'FAIL lib\[TV\]: file missing on disk: /data/2[0-9]+\.mkv .*\[recheck: --item 2[0-9]+\]' 
t "missing file: Movies still ok"  1 'ok +lib\[Movies\]'
t "--item reproduces failure"      1 'FAIL item\[201\]: file missing' --item 201
t "--json shape"                   1 '"ok":false.*"seed":[0-9]+.*"status":"fail"' --json
PROM_FILE=$D/p.prom t "prom file written" 1 'FAIL' 
grep -q 'plex_check_up 0' "$D/p.prom" && grep -q 'plex_check_scope_failures{scope="lib\[TV\]"} 1' "$D/p.prom" \
  && { pass=$((pass+1)); echo "PASS prometheus metrics"; } || { failn=$((failn+1)); echo "FAIL prometheus metrics"; cat "$D/p.prom" 2>&1 | sed 's/^/     /'; }

if [ "$1" != --docker ]; then  # the log target is a file here; /proc/1/fd/1 in a real container is untested
  L=$D/run.log; : > "$L"; export PLEX_LOG_TO=$L
  mode ok; run --json >/dev/null
  [ ! -s "$L" ] && { pass=$((pass+1)); echo "PASS no log line unless LOG_STDOUT=1"; } || { failn=$((failn+1)); echo "FAIL logged without LOG_STDOUT=1"; }
  LOG_STDOUT=1 run --json >/dev/null
  [ "$(wc -l < "$L")" = 1 ] && grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z plex-check ok libs=2 checked=2 skipped=1 seed=[0-9]+ took=[0-9]+s$' "$L" \
    && { pass=$((pass+1)); echo "PASS one ok log line"; } || { failn=$((failn+1)); echo "FAIL ok log line"; sed 's/^/     /' "$L"; }
  : > "$L"; mode missing; LOG_STDOUT=1 run --all --json >/dev/null
  grep -q 'plex-check FAIL seed=[0-9]' "$L" && grep -q 'FAIL lib\[TV\]: file missing on disk' "$L" \
    && { pass=$((pass+1)); echo "PASS failing run logs FAIL lines"; } || { failn=$((failn+1)); echo "FAIL failure log"; sed 's/^/     /' "$L"; }
  : > "$L"; LOG_STDOUT=1 PLEX_URL="http://127.0.0.1:1/?X-Plex-Token=good" run --json >/dev/null
  mode ok; LOG_STDOUT=1 run --all --json >/dev/null
  grep -q good "$L" && { failn=$((failn+1)); echo "FAIL token appears in log"; } || { pass=$((pass+1)); echo "PASS no token in any log line"; }
  unset PLEX_LOG_TO
fi

mode empty
t "empty library"                  1 'FAIL lib\[TV\]: library empty'

mode ok
PLEX_TOKEN=bad t "bad token"       1 'token rejected'
PLEX_URL=http://127.0.0.1:1 t "server down" 1 'connection refused'
t "unknown flag"                   2 'unknown arg' --nope
# shellcheck disable=SC1007
PLEX_TOKEN= t "missing token"      2 'PLEX_TOKEN not set'

if [ "$1" = --docker ] && docker compose version >/dev/null 2>&1; then
  PLEX_TOKEN=x docker compose -f ../docker-compose.example.yml --profile autoheal config -q \
    && { pass=$((pass+1)); echo "PASS compose file valid"; } || { failn=$((failn+1)); echo "FAIL compose file invalid"; }
fi
echo "$pass passed, $failn failed"; [ "$failn" = 0 ]
