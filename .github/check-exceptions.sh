#!/bin/sh
# Every scanner exception needs an expiry that is not past and at most MAX_DAYS (default 90) from today.
#   .trivyignore.yaml: each "- id:" item needs an "expired_at: YYYY-MM-DD" line
#   .grype.yaml:       each "- vulnerability:" rule needs a preceding "# expires: YYYY-MM-DD" comment (Grype has no expiry field)
# Uses GNU date. Env for tests: TODAY, MAX_DAYS, TRIVY_FILE, GRYPE_FILE.
today=${TODAY:-$(date +%F)}; max=$(date -d "$today +${MAX_DAYS:-90} days" +%F) || exit 2
rc=0
chk='
  function check(d, where) {
    if (d < today)    { print where ": exception expired on " d; bad=1 }
    else if (d > max) { print where ": expiry " d " is more than the allowed maximum (" max ")"; bad=1 }
  }
  function date_in(s) { if (match(s,/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/)) return substr(s,RSTART,10); return "" }
'
awk -v today="$today" -v max="$max" "$chk"'
  /^[[:space:]]*#/ { next }
  /^[[:space:]]*-[[:space:]]*id:/ { if (open) { print FILENAME ":" start ": item without expired_at"; bad=1 } open=1; start=NR; next }
  /^[[:space:]]*expired_at:/ { d=date_in($0); if (d=="") { print FILENAME ":" NR ": unreadable expired_at"; bad=1 } else check(d, FILENAME ":" NR); open=0 }
  END { if (open) { print FILENAME ":" start ": item without expired_at"; bad=1 } exit bad }' "${TRIVY_FILE:-.trivyignore.yaml}" || rc=1
awk -v today="$today" -v max="$max" "$chk"'
  /^[[:space:]]*#[[:space:]]*expires:/ { ex=date_in($0); next }
  /^[[:space:]]*-[[:space:]]*vulnerability:/ {
    if (ex=="") { print FILENAME ":" NR ": rule without a preceding \"# expires: YYYY-MM-DD\" comment"; bad=1 }
    else check(ex, FILENAME ":" NR)
    ex=""
  }
  END { exit bad }' "${GRYPE_FILE:-.grype.yaml}" || rc=1
exit $rc
