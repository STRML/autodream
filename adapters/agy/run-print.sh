#!/bin/bash
# Bridge stdin prompts into `agy --print=<prompt>` for cc-autodream.
# agy 1.6+ requires --print to receive the prompt as its flag value rather than
# reading stdin; oversized prompts (>120 KB) spill to a temp file to stay safely
# under ARG_MAX.
set -euo pipefail

agy_bin="${1:?run-print.sh: missing agy binary}"
shift

prompt="$(cat)"
if [ -z "$prompt" ]; then
  printf 'run-print.sh: empty prompt on stdin\n' >&2
  exit 2
fi

if [ "${#prompt}" -le 120000 ]; then
  exec "$agy_bin" "$@" --print="$prompt" </dev/null
fi

tmpfile="$(mktemp "${TMPDIR:-/tmp}/autodream-agy-prompt.XXXXXX")"
trap 'rm -f "$tmpfile"' EXIT INT TERM HUP
printf '%s' "$prompt" > "$tmpfile"
"$agy_bin" "$@" --print="Read and follow the complete instructions in the file at $tmpfile (literal absolute path)." </dev/null
