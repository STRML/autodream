#!/bin/bash

set -u
set -o pipefail

usage() { echo "usage: procedures.sh <findings-root> <date> [<days>]" >&2; exit 2; }

ROOT=${1:-}
REPORT_DATE=${2:-}
DAYS=${3:-14}
[ "$#" -ge 2 ] && [ "$#" -le 3 ] || usage
case "$DAYS" in ''|*[!0-9]*) usage ;; esac
DAYS=$((10#$DAYS))
[ "$DAYS" -gt 0 ] || usage

BIN_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=/dev/null
. "$BIN_DIR/portable.sh"
START_DATE=$(pdate_shift "$REPORT_DATE" "-$((DAYS - 1))" d) || usage
[ -d "$ROOT" ] || { echo "procedures.sh: no findings root: $ROOT" >&2; exit 2; }
[ -r "$ROOT" ] && [ -x "$ROOT" ] || { echo "procedures.sh: cannot list $ROOT" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "procedures.sh: jq not found" >&2; exit 1; }

OUT_DIR="$ROOT/$REPORT_DATE"
OUT="$OUT_DIR/procedures.tsv"
HEADER=$(printf 'date\thash\tproject\tsource\tparent\tname\ttimes\tgoal\tsteps\tquote')
[ -d "$OUT_DIR" ] || { echo "procedures.sh: no output directory: $OUT_DIR" >&2; exit 1; }
tmp=$(mktemp "$OUT.tmp.XXXXXX" 2>/dev/null) || { echo "procedures.sh: cannot create output temp in $OUT_DIR" >&2; exit 1; }
trap 'rm -f "$tmp"' EXIT

# shellcheck disable=SC2016
SESSION_JQ='
  def clean: gsub("[[:cntrl:]]"; " ") | gsub(" +"; " ") | gsub("^ +| +$"; "");
  def text: type == "string" and (clean | length > 0);
  def valid: type == "object"
    and (.name | type == "string" and length <= 48 and test("^[a-z0-9]+(-[a-z0-9]+)*$"))
    and (.goal | text) and (.quote | text)
    and (.steps | type == "array" and length >= 2 and length <= 6 and all(.[]; text))
    and (.times | type == "number" and floor == . and . >= 1);
  if length == 1 and (.[0] | type) == "object" then .[0] else error("not one object") end
  | if has("error") or .skipped == "below_noise_gate" then empty
    elif (.findings | type) != "array" then (["S", $h, "unmeasured"] | @tsv)
    else
      (["S", $h, (if (.procedures | type) == "array" and .procedures_partial != true then "measured" else "unmeasured" end)] | @tsv),
      (.project as $p
       | if (.procedures | type) == "array" then [.procedures[] | select(valid)][0:5][] else empty end
       | ["R", $h, ($p | if type == "string" then clean else "" end), (.name), (.times | tostring),
          (.goal | clean | .[0:140]), ([.steps[] | clean | .[0:120]] | join(" ; ")), (.quote | clean | .[0:200])] | @tsv)
    end'

sessions_of() {
  local file hash raw record
  [ -r "$1" ] && [ -x "$1" ] || return 1
  for file in "$1"/*.json; do
    [ -f "$file" ] || continue
    hash=${file##*/}; hash=${hash%.json}
    case "$hash" in *[!0-9a-f]*) continue ;; esac
    [ "${#hash}" -eq 12 ] || continue
    raw=$(cat "$file") || return 1
    record=$(printf '%s' "$raw" | jq -rs --arg h "$hash" "$SESSION_JQ" 2>/dev/null)
    case "$?" in
      0) [ -z "$record" ] || printf '%s\n' "$record" ;;
      2|5) printf 'S\t%s\tunmeasured\n' "$hash" ;;
      *) return 1 ;;
    esac
  done
}

join_trusted() {
  local slim=""
  [ ! -e "$1/l1-slimmed.txt" ] || slim="$1/l1-slimmed.txt"
  awk -F'\t' -v OFS='\t' -v date="$2" -v roll="$1/rollup.tsv" -v slim="$slim" '
    BEGIN {
      while ((got = (getline line < roll)) > 0) {
        split(line, a, "\t")
        if (a[6] == "true" || a[20] == "yes") skip[a[1]] = 1
        if ((a[6] == "true" || a[6] == "false") && (a[20] == "yes" || a[20] == "no")) known[a[1]] = 1
        source[a[1]] = a[4]; parent[a[1]] = a[7]
      }
      if (got < 0) exit 1
      if (slim != "") {
        while ((got = (getline line < slim)) > 0) slimmed[line] = 1
        if (got < 0) exit 1
      }
    }
    ($2 in skip) { next }
    !($2 in known) { if ($1 == "S") print "S", date, "unmeasured"; next }
    $1 == "S" { print "S", date, ($2 in slimmed) ? "unmeasured" : $3 }
    $1 == "R" { print "R", date, $2, $3, source[$2], parent[$2], $4, $5, $6, $7, $8 }'
}

ALL=$(
  for date_dir in "$ROOT"/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]; do
    [ -d "$date_dir" ] || continue
    date=${date_dir##*/}
    [ "$(pdate_shift "$date" 0 d 2>/dev/null)" = "$date" ] || continue
    [ "$date" \> "$REPORT_DATE" ] && continue
    [ "$date" \< "$START_DATE" ] && continue
    if [ ! -s "$date_dir/rollup.tsv" ] || [ ! -r "$date_dir/rollup.tsv" ] || ! grep -q '^rollup_rows: ' "$date_dir/run-stats.txt" 2>/dev/null; then
      printf 'D\t%s\tunfiltered\n' "$date"
      sessions_of "$date_dir" | awk -F'\t' -v OFS='\t' -v date="$date" '$1 == "S" { print "S", date, "unmeasured" }' || exit 1
      continue
    fi
    printf 'D\t%s\tmeasured\n' "$date"
    sessions_of "$date_dir" | join_trusted "$date_dir" "$date" || exit 1
  done
) || { echo "procedures.sh: collecting procedures failed" >&2; exit 1; }
summary=$(printf '%s\n' "$ALL" | awk -F'\t' -v today="$REPORT_DATE" '
  $1 == "D" { dates++; if ($3 == "unfiltered") unfiltered++ }
  $1 == "S" { sessions++; if ($3 == "unmeasured") { window_unmeasured++; if ($2 == today) unmeasured++ } }
  $1 == "R" { rows++ }
  END { printf "procedures: rows=%d sessions=%d unmeasured=%d dates=%d unfiltered=%d window_unmeasured=%d", rows, sessions, unmeasured, dates, unfiltered, window_unmeasured }')

if { printf '%s\n' "$HEADER"; printf '%s\n' "$ALL" | awk '/^R\t/ { print substr($0, 3) }'; } > "$tmp" && mv -f "$tmp" "$OUT"; then
  printf '%s\n' "$summary"
  exit 0
fi
echo "procedures.sh: could not write $OUT" >&2
exit 1
