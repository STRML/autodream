#!/bin/bash
set -u

ADIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)
BIN=$(cd -P "$ADIR/../../bin" && pwd)

codex_bin() {
  local c
  if [ -n "${CODEX_BIN:-}" ]; then printf '%s' "$CODEX_BIN"; return 0; fi
  c=$(command -v codex 2>/dev/null || true)
  if [ -n "$c" ]; then printf '%s' "$c"; return 0; fi
  for c in "$HOME/.local/bin/codex" /opt/homebrew/bin/codex /usr/local/bin/codex; do
    if [ -x "$c" ]; then printf '%s' "$c"; return 0; fi
  done
  printf '%s' codex
}

publish_staged() {
  mv -f "$1" "$2" 2>/dev/null || { rm -f "$1"; exit 1; }
  [ -f "$2" ] || { rm -f "$2/$(basename "$1")" 2>/dev/null; exit 1; }
}

cmd="${1:-}"
[ "$#" -gt 0 ] && shift

case "$cmd" in

  enumerate)
    [ "$#" -ge 3 ] || exit 2
    find "$1" -type f -name '*.jsonl' \
         -newermt "$2 00:00:00" \
         ! -newermt "$3 00:00:00" \
         -print0
    ;;

  normalize)
    [ "$#" -ge 2 ] || exit 2
    [ -r "$1" ] || exit 1
    [ -n "$2" ] && [ ! -d "$2" ] || exit 1
    t=$(mktemp "$2.tmp.XXXXXX" 2>/dev/null) || exit 1
    cp "$1" "$t" 2>/dev/null || { rm -f "$t"; exit 1; }
    publish_staged "$t" "$2"
    ;;

  project)
    [ "$#" -ge 1 ] || exit 2
    [ -r "$1" ] || exit 1
    cwd=$(jq -re 'select((.type == "session_meta" or .type == "turn_context") and (.payload.cwd | type) == "string" and (.payload.cwd | length) > 0) | .payload.cwd' "$1" 2>/dev/null | head -1)
    if [ -z "$cwd" ]; then
      cwd=$(jq -re 'select((.cwd | type) == "string" and (.cwd | length) > 0) | .cwd' "$1" 2>/dev/null | head -1)
    fi
    [ -n "$cwd" ] || exit 1
    realpath "$cwd" 2>/dev/null || exit 1
    ;;

  stats|slim)
    [ "$#" -ge 2 ] || exit 2
    case "$cmd" in
      stats) delegate="$ADIR/stats.sh" ;;
      slim)  delegate="$BIN/slim-transcript.sh" ;;
    esac
    [ -n "$2" ] && [ ! -d "$2" ] || exit 1
    t=$(mktemp "$2.tmp.XXXXXX" 2>/dev/null) || exit 1
    "$delegate" "$1" "$t" || { rm -f "$t"; exit 1; }
    publish_staged "$t" "$2"
    ;;

  is-self)
    [ "$#" -ge 1 ] || exit 2
    [ -f "$1" ] && [ -r "$1" ] || exit 3
    jq -R -s -e '
      def user_item_text:
        if (.payload.content | type) == "string" then .payload.content
        elif (.payload.content | type) == "array" then
          ([.payload.content[]? | if type == "string" then . elif type == "object" and (.text? | type) == "string" then .text else empty end] | join("\n"))
        else "" end;
      def is_boilerplate:
        test("^\\s*(<permissions|<environment_context>|# AGENTS\\.md|<INSTRUCTIONS>|<collaboration_mode>|<turn_aborted([ />]|$))");
      [split("\n")[] | fromjson? | select(type == "object")] as $lines
      | (
          [
            $lines[]
            | select(.type == "response_item" and .payload.type? == "message" and .payload.role? == "user")
            | user_item_text
            | select(length > 0 and (is_boilerplate | not))
          ]
          | if length > 0 then . else [
              $lines[]
              | select(.type == "event_msg" and .payload.type? == "user_message")
              | (.payload.message? // .payload.text? // "")
              | select(type == "string" and length > 0 and (is_boilerplate | not))
            ] end
          | first // ""
        )
      | test("Session transcript to analyze \\(literal absolute path\\)|Findings directory to aggregate \\(literal absolute path\\)|SESSION_PATH=|FINDINGS_DIR=")
    ' "$1" >/dev/null 2>&1
    ;;

  engine-bin)
    printf '%s\n' "$(codex_bin)"
    ;;

  l1-argv)
    [ "$#" -ge 1 ] && [ -n "$1" ] || exit 2
    printf '%s\0' "$(codex_bin)" \
      exec \
      --model "$1" \
      --ephemeral \
      --skip-git-repo-check \
      --dangerously-bypass-approvals-and-sandbox \
      --color never \
      -
    ;;

  threads-argv|warmup-argv)
    [ "$#" -ge 1 ] && [ -n "$1" ] || exit 2
    printf '%s\0' "$(codex_bin)" \
      exec \
      --model "$1" \
      --ephemeral \
      --skip-git-repo-check \
      --sandbox read-only \
      --color never \
      -
    ;;

  l2-argv)
    if [ -n "${1:-}" ]; then
      printf '%s\0' "$(codex_bin)" \
        exec \
        --model "$1" \
        --ephemeral \
        --skip-git-repo-check \
        --sandbox read-only \
        --color never \
        -
    else
      printf '%s\0' "$(codex_bin)" \
        exec \
        --ephemeral \
        --skip-git-repo-check \
        --sandbox read-only \
        --color never \
        -
    fi
    ;;

  l1-env)
    :
    ;;

  l1-writes)
    nl_refuse() { case "$1" in *"
"*) printf 'l1-writes: refusing a path that holds a newline\n' >&2; exit 3 ;; esac; printf '%s\n' "$1"; }
    nl_refuse "$HOME/.codex"
    old_ifs=$IFS; IFS=:; set -f
    for extra in ${AUTODREAM_L1_WRITES_EXTRA:-}; do [ -n "$extra" ] && nl_refuse "$extra"; done
    set +f; IFS=$old_ifs
    ;;

  skills-inventory)
    {
      for d in "$HOME"/.codex/skills/*/ "$HOME"/.agents/skills/*/; do
        [ -f "${d%/}/SKILL.md" ] || continue
        printf '%s\n' "$(basename "${d%/}")"
      done
    } | LC_ALL=C sort -u
    ;;

  *)
    printf 'codex adapter: unknown subcommand: %s\n' "$cmd" >&2
    exit 2
    ;;
esac
