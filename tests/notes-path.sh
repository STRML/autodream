#!/usr/bin/env bash

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
WRITER="$REPO/bin/autodream-note.sh"

PASS=0
FAIL=0
tmproot="${TMPDIR:-/tmp}"
SANDBOX="$(mktemp -d "${tmproot%/}/notes-path.XXXXXX")"

mkdir -p "$SANDBOX/fakehome"
export HOME="$SANDBOX/fakehome"
unset AUTODREAM_DIR AUTODREAM_NOTES_FILE
export AUTODREAM_CONFIG="$SANDBOX/nonexistent-config"
trap 'rm -rf "$SANDBOX"' EXIT

ok()   { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
nope() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n     %s\n' "$1" "$2"; }

printf 'notes-path\n'

INSTALL="$SANDBOX/install1/autodream"
mkdir -p "$INSTALL"
: > "$INSTALL/config"
mkdir -p "$SANDBOX/fakehome"
HOME="$SANDBOX/fakehome" AUTODREAM_DIR="$INSTALL" bash "$WRITER" "env-routed note" >/dev/null 2>&1
if [ -s "$INSTALL/notes.md" ] && grep -q "env-routed note" "$INSTALL/notes.md"; then
  ok "AUTODREAM_DIR from the environment routes the note there"
else
  nope "AUTODREAM_DIR from the environment routes the note there" "not in $INSTALL/notes.md"
fi
if [ -e "$SANDBOX/fakehome/.claude/autodream/notes.md" ]; then
  nope "the legacy path is not written when AUTODREAM_DIR is set" "legacy file exists"
else
  ok "the legacy path is not written when AUTODREAM_DIR is set"
fi

INSTALL2="$SANDBOX/install2/autodream"
mkdir -p "$INSTALL2"
: > "$INSTALL2/config"
ln -s "$WRITER" "$INSTALL2/autodream-note.sh"
( unset AUTODREAM_DIR; bash "$INSTALL2/autodream-note.sh" "symlink-routed note" ) >/dev/null 2>&1
if [ -s "$INSTALL2/notes.md" ] && grep -q "symlink-routed note" "$INSTALL2/notes.md"; then
  ok "an installed symlink routes the note to its own install dir"
else
  nope "an installed symlink routes the note to its own install dir" "not in $INSTALL2/notes.md"
fi

INSTALL3="$SANDBOX/install3/autodream"
mkdir -p "$INSTALL3"
: > "$INSTALL3/config"
ln -s "$WRITER" "$INSTALL3/autodream-note.sh"
ln -s "$REPO/bin/vault-notes.sh" "$INSTALL3/vault-notes.sh"

( unset AUTODREAM_DIR; bash "$INSTALL3/autodream-note.sh" "seam note" ) >/dev/null 2>&1
READER_SAYS="$( unset AUTODREAM_DIR; bash "$INSTALL3/vault-notes.sh" status 2>/dev/null | grep -m1 'notes file' )"

case "$READER_SAYS" in
  *"$INSTALL3/notes.md"*) ok "the reader names the same file the writer wrote, with no env set" ;;
  *) nope "the reader names the same file the writer wrote, with no env set" "reader said: ${READER_SAYS:-<no notes-file line>}" ;;
esac

if [ -s "$INSTALL3/notes.md" ] && grep -q "seam note" "$INSTALL3/notes.md"; then
  ok "the note landed in the install dir both halves resolve to"
else
  nope "the note landed in the install dir both halves resolve to" "missing from $INSTALL3/notes.md"
fi

NOTES_ARGS="$SANDBOX/args/notes.md"
TODAY="$(date +%F)"
write_note() { AUTODREAM_NOTES_FILE="$NOTES_ARGS" bash "$WRITER" "$@" >/dev/null 2>&1; }
last_note() { tail -n 1 "$NOTES_ARGS"; }

write_note "text first" --expires 2026-12-01
if [ "$(last_note)" = "- [$TODAY] (expires 2026-12-01) text first" ]; then ok "--expires after the text sets the expiry and leaves it out of the text"; else nope "--expires after the text sets the expiry and leaves it out of the text" "got: $(last_note)"; fi

write_note --expires 2026-12-02 "flag first"
if [ "$(last_note)" = "- [$TODAY] (expires 2026-12-02) flag first" ]; then ok "--expires before the text still works"; else nope "--expires before the text still works" "got: $(last_note)"; fi

write_note "no expiry"
if [ "$(last_note)" = "- [$TODAY] no expiry" ]; then ok "a note with no expiry carries none"; else nope "a note with no expiry carries none" "got: $(last_note)"; fi

write_note one two --expires 2026-12-03 three
if [ "$(last_note)" = "- [$TODAY] (expires 2026-12-03) one two three" ]; then ok "--expires between words is lifted out and the words are joined"; else nope "--expires between words is lifted out and the words are joined" "got: $(last_note)"; fi

write_note $'first line\nsecond line' --expires 2026-12-04
if [ "$(last_note)" = "- [$TODAY] (expires 2026-12-04) first line second line" ] && [ "$(grep -c 'second line' "$NOTES_ARGS")" = 1 ]; then ok "a newline in the text is joined so a note stays one line"; else nope "a newline in the text is joined so a note stays one line" "got: $(last_note)"; fi

write_note "equals form" --expires=2026-12-05
if [ "$(last_note)" = "- [$TODAY] (expires 2026-12-05) equals form" ]; then ok "--expires=DATE is parsed like --expires DATE"; else nope "--expires=DATE is parsed like --expires DATE" "got: $(last_note)"; fi
AUTODREAM_NOTES_FILE="$NOTES_ARGS" bash "$WRITER" "bad equals" --expires=soon >/dev/null 2>&1
if [ "$?" -eq 2 ]; then ok "--expires=soon exits 2"; else nope "--expires=soon exits 2" "did not exit 2"; fi

if grep -q -- '--expires' "$NOTES_ARGS"; then nope "no note keeps a literal --expires" "$(grep -- '--expires' "$NOTES_ARGS")"; else ok "no note keeps a literal --expires"; fi

LINES_BEFORE="$(wc -l < "$NOTES_ARGS" | tr -d ' ')"
for bad in "tomorrow" "2026-13" "2026-12-1" "20261201" ""; do
  AUTODREAM_NOTES_FILE="$NOTES_ARGS" bash "$WRITER" "bad date" --expires "$bad" >/dev/null 2>&1
  rc=$?
  if [ "$rc" -eq 2 ]; then ok "--expires '$bad' exits 2"; else nope "--expires '$bad' exits 2" "exit $rc"; fi
done
AUTODREAM_NOTES_FILE="$NOTES_ARGS" bash "$WRITER" "dangling" --expires >/dev/null 2>&1
if [ "$?" -eq 2 ]; then ok "--expires with no date exits 2"; else nope "--expires with no date exits 2" "did not exit 2"; fi
AUTODREAM_NOTES_FILE="$NOTES_ARGS" bash "$WRITER" --expires 2026-12-01 >/dev/null 2>&1
if [ "$?" -eq 2 ]; then ok "a date with no text exits 2"; else nope "a date with no text exits 2" "did not exit 2"; fi
USAGE_OUT="$(AUTODREAM_NOTES_FILE="$NOTES_ARGS" bash "$WRITER" "x" --expires nope 2>&1 >/dev/null)"
case "$USAGE_OUT" in *usage:*) ok "a bad date prints the usage message" ;; *) nope "a bad date prints the usage message" "got: $USAGE_OUT" ;; esac
if [ "$(wc -l < "$NOTES_ARGS" | tr -d ' ')" = "$LINES_BEFORE" ]; then ok "a rejected call writes nothing"; else nope "a rejected call writes nothing" "notes.md grew"; fi

STATUS_FILE="$SANDBOX/status/notes.md"
mkdir -p "$SANDBOX/status"
printf -- '- [2019-11-01] (expires 2019-12-01) stale\n- [2019-11-02] stale legacy --expires 2019-12-01\n- [2019-11-03] live\n' > "$STATUS_FILE"
STATUS_OUT="$(AUTODREAM_DIR="$SANDBOX/install1/autodream" AUTODREAM_NOTES_FILE="$STATUS_FILE" bash "$REPO/bin/vault-notes.sh" status 2>/dev/null | grep -m1 'notes file')"
STATUS_UNREADABLE="$SANDBOX/status/unreadable.md"
printf -- '- [2019-11-03] live\n' > "$STATUS_UNREADABLE"
chmod 000 "$STATUS_UNREADABLE"
STATUS_UNREADABLE_OUT="$(AUTODREAM_DIR="$SANDBOX/install1/autodream" AUTODREAM_NOTES_FILE="$STATUS_UNREADABLE" bash "$REPO/bin/vault-notes.sh" status 2>/dev/null | grep -m1 'notes file')"
if [ -r "$STATUS_UNREADABLE" ]; then
  ok "skipped: this user can read a mode 000 file"
else
  case "$STATUS_UNREADABLE_OUT" in *"(unreadable)"*) ok "status names an unreadable notes file" ;; *) nope "status names an unreadable notes file" "got: $STATUS_UNREADABLE_OUT" ;; esac
fi
chmod 600 "$STATUS_UNREADABLE"
case "$STATUS_OUT" in *"(1 line notes)"*) ok "status counts only the unexpired line notes" ;; *) nope "status counts only the unexpired line notes" "got: $STATUS_OUT" ;; esac

if [ -e "$SANDBOX/fakehome/.claude/autodream/notes.md" ]; then
  nope "no test in this suite wrote the legacy HOME path" "legacy file exists"
else
  ok "no test in this suite wrote the legacy HOME path"
fi

printf '\npassed: %d   failed: %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
