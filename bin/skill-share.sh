#!/bin/bash

set -u

usage() { echo "usage: skill-share.sh <name> | --check" >&2; exit 2; }

AGENTS_DIR=${AGENTS_SKILLS_DIR:-$HOME/.agents/skills}
CLAUDE_DIR=${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}

state_of() {
  if [ -f "$1/SKILL.md" ]; then echo present
  elif [ -e "$1" ] || [ -L "$1" ]; then echo broken
  else echo missing; fi
}

check_all() {
  local names path name agents claude status=0
  for path in "$AGENTS_DIR" "$CLAUDE_DIR"; do
    [ -d "$path" ] && [ -r "$path" ] && [ -x "$path" ] || { echo "skill-share: cannot read $path" >&2; return 2; }
  done
  names=$(
    for path in "$AGENTS_DIR"/* "$CLAUDE_DIR"/*; do
      [ -d "$path" ] || [ -L "$path" ] || continue
      basename "$path"
    done | LC_ALL=C sort -u
  )
  [ -n "$names" ] || { echo "no skills found"; return 0; }
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    agents=$(state_of "$AGENTS_DIR/$name")
    claude=$(state_of "$CLAUDE_DIR/$name")
    if [ "$agents" = present ] && [ "$claude" = present ] \
      && [ "$(cd -P "$AGENTS_DIR/$name" && pwd)" != "$(cd -P "$CLAUDE_DIR/$name" && pwd)" ]; then claude=different; fi
    printf '%s agents=%s claude=%s\n' "$name" "$agents" "$claude"
    [ "$agents" = present ] && [ "$claude" = present ] || status=1
  done <<EOF
$names
EOF
  return "$status"
}

if [ "${1:-}" = --check ]; then
  [ "$#" -eq 1 ] || usage
  check_all
  exit $?
fi

[ "$#" -eq 1 ] || usage
name=$1
case "$name" in
  ""|.*|*..*|*/*|*[!A-Za-z0-9_-]*) usage ;;
esac

skill_dir="$AGENTS_DIR/$name"
skill_file="$skill_dir/SKILL.md"
[ -f "$skill_file" ] || { echo "skill-share: missing $skill_file" >&2; exit 1; }

frontmatter=$(awk '
  NR == 1 && $0 == "---" { open = 1; next }
  open && $0 == "---" { closed = 1; exit }
  open && /^name:[[:space:]]*/ { name = $0; sub(/^name:[[:space:]]*/, "", name) }
  open && /^description:[[:space:]]*/ { description = $0; sub(/^description:[[:space:]]*/, "", description) }
  END { if (open && closed) print name "\t" description }
' "$skill_file")
front_name=${frontmatter%%$'\t'*}
front_description=${frontmatter#*$'\t'}
front_description=" $front_description"
front_description=${front_description%%[[:space:]]#*}
front_name=${front_name%%[[:space:]]#*}
front_name=${front_name%\"}; front_name=${front_name#\"}
front_name=${front_name%\'}; front_name=${front_name#\'}
[ "$front_name" != "$frontmatter" ] || { echo "skill-share: $skill_file has no frontmatter name" >&2; exit 1; }
[ -n "$front_name" ] || { echo "skill-share: $skill_file has no frontmatter name" >&2; exit 1; }
letters=$(printf '%s' "$front_description" | tr -cd 'A-Za-z')
case "$letters" in ''|null|Null|NULL) front_description="" ;; esac
[ -n "$front_description" ] || { echo "skill-share: $skill_file has no frontmatter description" >&2; exit 1; }
[ "$front_name" = "$name" ] || { echo "skill-share: frontmatter name '$front_name' does not match '$name'" >&2; exit 1; }

mkdir -p "$CLAUDE_DIR" || { echo "skill-share: cannot create $CLAUDE_DIR" >&2; exit 1; }
target="$CLAUDE_DIR/$name"
link_target=$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$skill_dir" "$CLAUDE_DIR") || {
  echo "skill-share: cannot resolve relative link target" >&2
  exit 1
}
if [ -e "$target" ] || [ -L "$target" ]; then
  if [ -L "$target" ] && [ "$(cd -P "$target" 2>/dev/null && pwd)" = "$(cd -P "$skill_dir" && pwd)" ]; then
    echo "already shared: $name"
    exit 0
  fi
  echo "skill-share: $target already exists and is not the shared skill link" >&2
  exit 1
fi
if ln -s "$link_target" "$target"; then
  echo "shared: $name"
  exit 0
fi
echo "skill-share: could not link $target" >&2
exit 1
