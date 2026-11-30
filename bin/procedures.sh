#!/bin/bash

set -u
set -o pipefail

usage() { echo "usage: procedures.sh <findings-root> <date> [<days>]" >&2; exit 2; }

ROOT=${1:-}
REPORT_DATE=${2:-}
DAYS=${3:-14}
[ "$#" -ge 2 ] && [ "$#" -le 3 ] || usage
case "$DAYS" in ''|*[!0-9]*) usage ;; esac
[ "$DAYS" -gt 0 ] || usage

BIN_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=/dev/null
. "$BIN_DIR/portable.sh"
START_DATE=$(pdate_shift "$REPORT_DATE" "-$((DAYS - 1))" d) || usage
[ -d "$ROOT" ] || { echo "procedures.sh: no findings root: $ROOT" >&2; exit 2; }

OUT_DIR="$ROOT/$REPORT_DATE"
OUT="$OUT_DIR/procedures.tsv"
HEADER=$(printf 'date\thash\tproject\tsource\tname\ttimes\tgoal\tsteps\tquote')
BODY=""
ROWS=0
SESSIONS=0
UNMEASURED=0
DATES=0

source_for() {
  awk -F '\t' -v h="$1" '$1 == h { print $2; exit }' "$2/sessions-source.txt" 2>/dev/null
}

for date_dir in "$ROOT"/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]; do
  [ -d "$date_dir" ] || continue
  date=${date_dir##*/}
  [ "$(pdate_shift "$date" 0 d 2>/dev/null)" = "$date" ] || continue
  [ "$date" \> "$REPORT_DATE" ] && continue
  [ "$date" \< "$START_DATE" ] && continue
  DATES=$((DATES + 1))
  for file in "$date_dir"/*.json; do
    [ -f "$file" ] || continue
    hash=${file##*/}; hash=${hash%.json}
    case "$hash" in *[!0-9a-f]*) continue ;; esac
    [ "${#hash}" -eq 12 ] || continue
    record=$(jq -ce 'select(type == "object")' "$file" 2>/dev/null) || {
      SESSIONS=$((SESSIONS + 1))
      [ "$date" != "$REPORT_DATE" ] || UNMEASURED=$((UNMEASURED + 1))
      continue
    }
    status=$(jq -r 'if has("error") or .skipped == "below_noise_gate" or (.findings | type) != "array" then "skip" else "triaged" end' <<< "$record")
    [ "$status" = triaged ] || continue
    SESSIONS=$((SESSIONS + 1))
    has_procedures=$(jq -r '(.procedures | type) == "array"' <<< "$record")
    if [ "$has_procedures" != true ]; then
      [ "$date" != "$REPORT_DATE" ] || UNMEASURED=$((UNMEASURED + 1))
      continue
    fi
    project=$(jq -r 'if (.project | type) == "string" then .project else "" end' <<< "$record")
    source=$(source_for "$hash" "$date_dir")
    items=$(jq -r --arg date "$date" --arg hash "$hash" --arg project "$project" --arg source "$source" '
      def clean: tostring | gsub("[[:cntrl:]]"; " ") | gsub(" +"; " ") | gsub("^ +| +$"; "");
      .procedures[:5][]?
      | select(type == "object"
        and (.name | type == "string" and length > 0 and length <= 48 and test("^[a-z0-9]+(-[a-z0-9]+)*$"))
        and (.goal | type == "string" and length > 0)
        and (.steps | type == "array" and length >= 2 and length <= 6 and all(.[]; type == "string" and length > 0))
        and (.times | type == "number" and floor == . and . >= 1)
        and (.quote | type == "string" and length > 0))
      | [ $date, $hash, $project, $source, (.name | clean | .[0:48]), (.times | tostring),
          (.goal | clean | .[0:140]), ([.steps[] | clean | .[0:120]] | join(" ; ")),
          (.quote | clean | .[0:200]) ] | @tsv' <<< "$record" 2>/dev/null) || items=""
    [ -z "$items" ] && continue
    count=$(printf '%s\n' "$items" | awk 'NF { n++ } END { print n+0 }')
    ROWS=$((ROWS + count))
    BODY="${BODY}${items}
"
  done
done

[ -d "$OUT_DIR" ] || { echo "procedures.sh: no output directory: $OUT_DIR" >&2; exit 1; }
tmp=$(mktemp "$OUT.tmp.XXXXXX" 2>/dev/null) || { echo "procedures.sh: cannot create output temp in $OUT_DIR" >&2; exit 1; }
if { printf '%s\n' "$HEADER"; [ -z "$BODY" ] || printf '%s' "$BODY"; } > "$tmp" && mv -f "$tmp" "$OUT"; then
  printf 'procedures: rows=%s sessions=%s unmeasured=%s dates=%s\n' "$ROWS" "$SESSIONS" "$UNMEASURED" "$DATES"
  exit 0
fi
rm -f "$tmp"
echo "procedures.sh: could not write $OUT" >&2
exit 1
