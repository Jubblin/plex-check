#!/bin/sh
# Checks a Plex server can serve content from each library, and says why not.
# Usage: plex-check.sh [--all] [--json] [--photos] [--file PATH | --item RATINGKEY]   (PROM_FILE=path also writes Prometheus metrics; SEED=n repeats a sample)   (--all samples SAMPLE items per library, default 5; otherwise 1)
# Photo libraries are skipped (printed as SKIP) unless --photos or PLEX_INCLUDE_PHOTOS=1.
# Env: PLEX_URL (default http://plex:32400), PLEX_TOKEN (required), TIMEOUT (default 15s), LOG_STDOUT=1 (with --json/PROM_FILE: log each run to `docker logs`)
# Exit: 0 all libraries serve, 1 any failure.
PLEX_URL=${PLEX_URL:-http://plex:32400}
TIMEOUT=${TIMEOUT:-15}
SAMPLE=1; json=0; all=
while [ $# -gt 0 ]; do
  case $1 in
    --all) all=--all; SAMPLE=${SAMPLE_SIZE:-5};;
    --json) json=1;;
    --photos) PLEX_INCLUDE_PHOTOS=1;;
    --file) FILE_ARG=$2; shift;;   # path as Plex sees it
    --item) ITEM_ARG=$2; shift;;   # Plex ratingKey
    *) echo "unknown arg $1"; exit 2;;
  esac
  shift
done
case $ITEM_ARG in *[!0-9]*) echo "--item must be a ratingKey number"; exit 2;; esac
export FILE_ARG ITEM_ARG PLEX_INCLUDE_PHOTOS
# Same SEED + same library contents = same sample. Random if unset; always reported.
SEED=${SEED:-$(od -An -N4 -tu4 /dev/urandom | tr -d ' ')}; export SEED
# Prometheus textfile (node_exporter --collector.textfile.directory): set PROM_FILE=/dir/plex_check.prom
PROM_JQ='def esc: gsub("\\\\"; "\\\\") | gsub("\""; "\\\"");
def scopes: [.checks | group_by(.check)[] | {c: .[0].check, f: (map(select(.status=="fail")) | length), n: length}];
"# HELP plex_check_up 1 if every sampled item served.\n# TYPE plex_check_up gauge\nplex_check_up \(if .ok then 1 else 0 end)\n# TYPE plex_check_exit_code gauge\nplex_check_exit_code \(.exit)\n# TYPE plex_check_last_run_timestamp_seconds gauge\nplex_check_last_run_timestamp_seconds \($t0)\n# TYPE plex_check_duration_seconds gauge\nplex_check_duration_seconds \($d)\n# TYPE plex_check_seed gauge\nplex_check_seed \(.seed)\n# HELP plex_check_scope_ok 1 if all samples for a library (or check stage) passed.\n# TYPE plex_check_scope_ok gauge\n"
+ ([scopes[] | "plex_check_scope_ok{scope=\"\(.c | esc)\"} \(if .f == 0 then 1 else 0 end)"] | join("\n"))
+ "\n# TYPE plex_check_scope_samples gauge\n"
+ ([scopes[] | "plex_check_scope_samples{scope=\"\(.c | esc)\"} \(.n)"] | join("\n"))
+ "\n# HELP plex_check_scope_failures Sampled items that failed (not the library total).\n# TYPE plex_check_scope_failures gauge\n"
+ ([scopes[] | "plex_check_scope_failures{scope=\"\(.c | esc)\"} \(.f)"] | join("\n"))'
# LOG_STDOUT=1: one line per run (or the FAIL lines) to the container's stdout, i.e. `docker logs`.
# PLEX_LOG_TO is only changed by the smoke test; write failures are ignored. Token values are redacted.
log_run() {
  ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  {
    if [ "$rc" = 0 ]; then
      echo "$js" | jq -r --arg ts "$ts" --argjson d "$d" --argjson sk "$(echo "$out" | grep -c '^SKIP')" \
        '[.checks[] | select(.check | startswith("lib["))] as $l | "\($ts) plex-check ok libs=\($l | map(.check) | unique | length) checked=\($l | length) skipped=\($sk) seed=\(.seed) took=\($d)s"'
    else
      echo "$ts plex-check FAIL seed=$SEED took=${d}s"
      echo "$out" | grep '^FAIL' | sed "s/^/$ts /"
    fi
  } | awk 'BEGIN{t=ENVIRON["PLEX_TOKEN"]} {gsub(/X-Plex-Token=[^& \t]+/,"X-Plex-Token=REDACTED"); while(t!="" && (i=index($0,t))>0) $0=substr($0,1,i-1) "REDACTED" substr($0,i+length(t)); print}' \
    >> "${PLEX_LOG_TO:-/proc/1/fd/1}" 2>/dev/null || true
}
if [ -z "$PLEX_CHILD" ] && { [ $json = 1 ] || [ -n "$PROM_FILE" ]; }; then
  # rerun in text mode and convert its lines
  t0=$(date +%s)
  out=$(PLEX_CHILD=1 sh "$0" $all); rc=$?
  d=$(( $(date +%s) - t0 ))
  js=$(echo "$out" | jq -R -s -c --argjson rc $rc --argjson seed "$SEED" '{ok: ($rc==0), exit: $rc, seed: $seed, checks: [split("\n")[] | capture("^(?<status>ok|FAIL) +(?<check>.*?): (?<detail>.*)$")? | .status |= ascii_downcase]}')
  if [ -n "$PROM_FILE" ]; then  # write-then-rename so the scraper never reads a partial file
    echo "$js" | jq -r --argjson t0 "$t0" --argjson d "$d" "$PROM_JQ" > "$PROM_FILE.tmp" && mv "$PROM_FILE.tmp" "$PROM_FILE" || echo "warn: cannot write $PROM_FILE" >&2
  fi
  [ "${LOG_STDOUT:-0}" = 1 ] && log_run
  if [ $json = 1 ]; then echo "$js"; else echo "$out"; fi
  exit $rc
fi
echo "seed=$SEED"
[ -n "$PLEX_TOKEN" ] || { echo "FAIL config: PLEX_TOKEN not set"; exit 2; }
fails=0
fail() { echo "FAIL $1: $2"; fails=$((fails+1)); }
ok()   { echo "ok   $1: $2"; }

# get PATH -> body in $B, http code in $C, curl exit in $X, time in $T
get() {
  out=$(curl -sS -m "$TIMEOUT" -H 'Accept: application/json' -H "X-Plex-Token: $PLEX_TOKEN" \
    ${RANGE:+-H "Range: bytes=$RANGE"} -o /tmp/body -w '%{http_code} %{time_total}' "$PLEX_URL$1" 2>/tmp/err)
  X=$?; C=${out%% *}; T=${out##* }; B=$(head -c 1048576 /tmp/body 2>/dev/null)
}
curl_reason() {
  case $X in
    6)  echo "DNS: cannot resolve host in PLEX_URL (container network/name)";;
    7)  echo "connection refused: Plex not listening / wrong port / container down";;
    28) echo "timeout after ${TIMEOUT}s: Plex hung, overloaded, or firewalled";;
    35|60) echo "TLS error: wrong scheme/cert (try http or fix cert)";;
    52|56) echo "connection dropped mid-response: Plex crashing/restarting";;
    *)  echo "curl exit $X: $(cat /tmp/err)";;
  esac
}

# check_item NAME RATINGKEY TOTAL: file exists, readable, first 1 KB streams
check_item() {
  n=$1; rk=$2
  ff() { fail "$n" "$1 [recheck: --item $rk]"; }
  get "/library/metadata/$rk?checkFiles=1"
  part=$(echo "$B" | jq -r '.MediaContainer.Metadata[0].Media[0].Part[0] // empty')
  [ -n "$part" ] || { ff "item $rk has no media part (metadata only/corrupt)"; return; }
  key=$(echo "$part" | jq -r .key); file=$(echo "$part" | jq -r .file)
  [ "$(echo "$part" | jq -r '.exists != false')" = true ] || { ff "file missing on disk: $file (volume unmounted / path mismatch / deleted)"; return; }
  [ "$(echo "$part" | jq -r '.accessible != false')" = true ] || { ff "file not readable by Plex: $file (permissions / PUID,PGID)"; return; }
  # 3. actually stream bytes
  RANGE=0-1023 get "$key"
  size=$(wc -c </tmp/body)
  if [ "$C" = 200 ] || [ "$C" = 206 ]; then
    [ "$size" -gt 0 ] && ok "$n" "served $size bytes of $file in ${T}s (items: $3)" || ff "HTTP $C but empty body: $file (stale NFS/SMB handle?)"
  else
    ff "stream HTTP $C $(curl_reason) for $file"
  fi
}

# 1. reachable (unauthenticated endpoint)
curl_id=$(curl -sS -m "$TIMEOUT" -o /dev/null -w '%{http_code}' "$PLEX_URL/identity" 2>/tmp/err); X=$?
if [ $X -ne 0 ]; then fail reach "$(curl_reason)"; exit 1; fi
[ "$curl_id" = 200 ] && ok reach "/identity 200" || { fail reach "/identity HTTP $curl_id (proxy in front? Plex starting up if 503)"; exit 1; }

# 2. auth + library list
get /library/sections
case $C in
  200) ;;
  401) fail auth "token rejected (expired/wrong PLEX_TOKEN)"; exit 1;;
  *)   fail sections "HTTP $C $(curl_reason)"; exit 1;;
esac
ids=$(echo "$B" | jq -r '.MediaContainer.Directory[]? | "\(.type)|\(.key)|\(.title)"')
[ -n "$ids" ] || { fail sections "no libraries (fresh server, or token user has no access)"; exit 1; }

# scans in progress explain empty/slow libraries
get /activities
scans=$(echo "$B" | jq -r '[.MediaContainer.Activity[]? | select(.type|test("scan"))] | length' 2>/dev/null)

if [ -n "$ITEM_ARG$FILE_ARG" ]; then
  rk=$ITEM_ARG
  if [ -z "$rk" ]; then
    enc=$(jq -rn --arg p "$FILE_ARG" '$p|@uri')
    for l in $(echo "$ids" | cut -d'|' -f1,2 | tr '|' ':'); do
      ltype=${l%%:*}; id=${l##*:}
      case $ltype in show) q="&type=4";; artist) q="&type=10";; *) q=;; esac
      get "/library/sections/$id/all?file=$enc&X-Plex-Container-Size=1$q"
      rk=$(echo "$B" | jq -r '.MediaContainer.Metadata[0].ratingKey // empty' 2>/dev/null)
      [ -n "$rk" ] && break
    done
    [ -n "$rk" ] || { fail file "not found in Plex: $FILE_ARG (not scanned, path differs from Plex's view, or filter unsupported: try --item <ratingKey>)"; exit 1; }
  fi
  check_item "item[$rk]" "$rk" direct
  [ $fails -eq 0 ] && echo "file serving"
  exit $((fails > 0))
fi

echo "$ids" | while IFS='|' read -r ltype id title; do
  n="lib[$title]"
  if [ "$ltype" = photo ] && [ "${PLEX_INCLUDE_PHOTOS:-0}" != 1 ]; then echo "SKIP $n: photo library (use --photos or PLEX_INCLUDE_PHOTOS=1 to check it)"; continue; fi
  # sample episodes/tracks directly, not shows/artists
  case $ltype in show) q="&type=4";; artist) q="&type=10";; *) q=;; esac
  get "/library/sections/$id/all?X-Plex-Container-Start=0&X-Plex-Container-Size=1$q"
  [ "$C" = 200 ] || { fail "$n" "list HTTP $C ($(curl_reason))"; continue; }
  total=$(echo "$B" | jq -r '.MediaContainer.totalSize // .MediaContainer.size // 0')
  if [ "$total" = 0 ]; then
    fail "$n" "library empty${scans:+ ($scans scan(s) running, wait)}: path not mounted in Plex container, or not scanned"; continue
  fi
  cnt=$SAMPLE; [ "$cnt" -gt "$total" ] && cnt=$total
  offs=$(awk -v s=$((SEED + id)) -v t=$total -v c=$cnt 'BEGIN{srand(s); while(n<c){r=int(rand()*t); if(!(r in u)){u[r]; print r; n++}}}')
  i=0
  while [ $i -lt "$cnt" ]; do
    i=$((i+1)); off=$(echo "$offs" | sed -n "${i}p")   # distinct random offsets
    get "/library/sections/$id/all?X-Plex-Container-Start=$off&X-Plex-Container-Size=1$q"
    rk=$(echo "$B" | jq -r '.MediaContainer.Metadata[0].ratingKey')
    check_item "$n" "$rk" "$total"
  done
done > /tmp/results
cat /tmp/results
grep -q '^FAIL' /tmp/results && exit 1
[ -s /tmp/results ] || exit 1
echo "all libraries serving"
