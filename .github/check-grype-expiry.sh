#!/bin/sh
# Every "- vulnerability:" rule in .grype.yaml needs a preceding "# expires: YYYY-MM-DD" comment that is not in the past.
f=${1:-.grype.yaml}; today=${TODAY:-$(date +%F)}
awk -v today="$today" '
  /^[[:space:]]*#[[:space:]]*expires:[[:space:]]*[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/ { match($0,/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/); ex=substr($0,RSTART,10); next }
  /^[[:space:]]*-[[:space:]]*vulnerability:/ {
    if (ex=="") { print FILENAME ":" NR ": rule without a preceding \"# expires: YYYY-MM-DD\" comment"; bad=1 }
    else if (ex < today) { print FILENAME ":" NR ": exception expired on " ex; bad=1 }
    ex=""
  }
  END { exit bad }' "$f"
