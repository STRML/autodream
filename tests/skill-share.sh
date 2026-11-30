#!/bin/bash

set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
# shellcheck source=/dev/null
. "$HERE/lib-tmp.sh"; suite_tmp skill-share
T=$SUITE_TMP
BIN="$REPO/bin/skill-share.sh"
export AGENTS_SKILLS_DIR="$T/agents" CLAUDE_SKILLS_DIR="$T/claude"
pass=0; fail=0
# shellcheck source=/dev/null
. "$HERE/lib-assert.sh"
mkdir -p "$AGENTS_SKILLS_DIR" "$CLAUDE_SKILLS_DIR"

rc_of(){ /bin/bash "$BIN" "$@" >/dev/null 2> "$T/err"; printf '%s' "$?"; }
skill(){
  mkdir -p "$AGENTS_SKILLS_DIR/$1"
  printf '%s\n' '---' "name: $1" 'description: Reusable skill' '---' > "$AGENTS_SKILLS_DIR/$1/SKILL.md"
}

echo "# missing SKILL.md or frontmatter fields refuse the link"
mkdir -p "$AGENTS_SKILLS_DIR/missing" "$AGENTS_SKILLS_DIR/no-name" "$AGENTS_SKILLS_DIR/no-description"
printf '%s\n' '---' 'description: valid' '---' > "$AGENTS_SKILLS_DIR/no-name/SKILL.md"
printf '%s\n' '---' 'name: no-description' '---' > "$AGENTS_SKILLS_DIR/no-description/SKILL.md"
assert_eq "$(rc_of missing)" "1" "a missing SKILL.md fails"
assert_eq "$(rc_of no-name)" "1" "a missing frontmatter name fails"
assert_eq "$(rc_of no-description)" "1" "a missing description fails"
assert_no_file "$CLAUDE_SKILLS_DIR/missing" "invalid skill is never linked"

echo "# traversal, dot names and slashes fail with usage status"
assert_eq "$(rc_of ../escape)" "2" "parent traversal is rejected"
assert_eq "$(rc_of .hidden)" "2" "leading dot is rejected"
assert_eq "$(rc_of a/b)" "2" "slash is rejected"
assert_no_file "$T/escape" "invalid name cannot write outside skills"

echo "# an existing correct relative link is idempotent"
skill shared
assert_eq "$(rc_of shared)" "0" "the canonical relative link succeeds"
assert_eq "$(rc_of shared)" "0" "the existing correct relative link is idempotent"
assert_eq "$(readlink "$CLAUDE_SKILLS_DIR/shared")" "$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$AGENTS_SKILLS_DIR/shared" "$CLAUDE_SKILLS_DIR")" "the link targets the shared skill"

echo "# a denied ln is reported and leaves no claim or destination"
skill denied-link
mkdir -p "$T/no-ln"
printf '%s\n' '#!/bin/sh' 'echo "ln denied" >&2' 'exit 1' > "$T/no-ln/ln"
chmod +x "$T/no-ln/ln"
PATH="$T/no-ln:$PATH" /bin/bash "$BIN" denied-link > "$T/denied.out" 2> "$T/denied.err"; rc=$?
assert_eq "$rc" "1" "a failed link creation returns failure"
assert_grep "$T/denied.err" 'ln denied' "the underlying ln error is reported"
assert_no_file "$CLAUDE_SKILLS_DIR/denied-link" "failed link creation leaves no target"
assert_nogrep "$T/denied.out" 'shared' "failed link creation never claims success"

echo "# a real directory or a different link is left untouched"
skill real-target
mkdir -p "$CLAUDE_SKILLS_DIR/real-target"
assert_eq "$(rc_of real-target)" "1" "an existing directory is protected"
skill other-link
ln -s "$T/elsewhere" "$CLAUDE_SKILLS_DIR/other-link"
assert_eq "$(rc_of other-link)" "1" "a different link is protected"
assert_eq "$(readlink "$CLAUDE_SKILLS_DIR/other-link")" "$T/elsewhere" "protected link remains unchanged"

echo "# --check lists both sides and fails when either side is absent"
skill only-agents
mkdir -p "$CLAUDE_SKILLS_DIR/only-claude"
/bin/bash "$BIN" --check > "$T/check.out" 2> "$T/err"; rc=$?
assert_eq "$rc" "1" "check returns failure when a skill is missing from one harness"
assert_grep "$T/check.out" 'only-agents.*claude' "the missing Claude entry is named"
assert_grep "$T/check.out" 'only-claude.*agents' "the missing shared entry is named"
skill paired
ln -s ../../.agents/skills/paired "$CLAUDE_SKILLS_DIR/paired"
assert_eq "$(rc_of --check)" "1" "remaining missing skills still fail the inventory"

echo "# a comment-only or empty quoted description is empty"
mkdir -p "$T/c3/agents/nodesc" "$T/c3/claude"
printf -- '---\nname: nodesc\ndescription: "" # none\n---\n' > "$T/c3/agents/nodesc/SKILL.md"
AGENTS_SKILLS_DIR="$T/c3/agents" CLAUDE_SKILLS_DIR="$T/c3/claude" /bin/bash "$BIN" nodesc > "$T/c3.out" 2>&1; rc=$?
assert_eq "$rc" "1" "an empty description with a comment is refused"
for value in '""  # none' "''" '~' null '# only a comment' '"  "'; do
  printf -- '---\nname: nodesc\ndescription: %s\n---\n' "$value" > "$T/c3/agents/nodesc/SKILL.md"
  AGENTS_SKILLS_DIR="$T/c3/agents" CLAUDE_SKILLS_DIR="$T/c3/claude" /bin/bash "$BIN" nodesc > "$T/c3.out" 2>&1; rc=$?
  assert_eq "$rc" "1" "an empty description is refused: $value"
done

echo "# a broken link is not shared, and a quoted frontmatter name is accepted"
mkdir -p "$T/c2/agents/ok" "$T/c2/claude"
printf -- '---\nname: "ok"\ndescription: d\n---\n' > "$T/c2/agents/ok/SKILL.md"
ln -s "$T/c2/nowhere" "$T/c2/claude/ok"
AGENTS_SKILLS_DIR="$T/c2/agents" CLAUDE_SKILLS_DIR="$T/c2/claude" /bin/bash "$BIN" --check > "$T/c2.out" 2>&1; rc=$?
assert_eq "$rc" "1" "a dangling link fails the inventory"
assert_grep "$T/c2.out" 'ok agents=present claude=broken' "and is named broken"
rm "$T/c2/claude/ok"
AGENTS_SKILLS_DIR="$T/c2/agents" CLAUDE_SKILLS_DIR="$T/c2/claude" /bin/bash "$BIN" ok > "$T/c2.out" 2>&1; rc=$?
assert_eq "$rc" "0" "a quoted name matches its directory"
AGENTS_SKILLS_DIR="$T/c2/agents" CLAUDE_SKILLS_DIR="$T/c2/claude" /bin/bash "$BIN" --check > /dev/null 2>&1; rc=$?
assert_eq "$rc" "0" "a resolving link passes the inventory"

printf '\npassed: %s   failed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
