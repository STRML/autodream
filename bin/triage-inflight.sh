#!/bin/bash

set -u

HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=/dev/null
. "$HERE/lib-flock.sh"

[ $# -ge 3 ] || { echo "usage: triage-inflight.sh REPO BRANCH KEYWORD..." >&2; exit 2; }
REPO=$1; BRANCH=$2; shift 2
KEYWORDS=$(printf '%s' "$*" | tr '[:upper:]' '[:lower:]')

not_performed(){ printf 'check-not-performed\t%s\n' "$1"; exit 2; }

for tool in git gh jq python3; do
  command -v "$tool" >/dev/null 2>&1 || not_performed "$tool is not installed"
done
git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1 || not_performed "$REPO is not a git repository"
git check-ref-format --branch "$BRANCH" >/dev/null 2>&1 || not_performed "$BRANCH is not a valid branch name"
COMMON=$(cd "$REPO" && cd "$(git rev-parse --git-common-dir)" && pwd) || not_performed "cannot resolve the git directory of $REPO"

flock_acquire "$COMMON/triage-claim.lock" 120 || not_performed "another session holds the triage claim for $REPO"

HAS_ORIGIN=0
git -C "$REPO" remote get-url origin >/dev/null 2>&1 && HAS_ORIGIN=1
if [ "$HAS_ORIGIN" = 1 ]; then
  git -C "$REPO" fetch --quiet origin >/dev/null 2>&1 || not_performed "git fetch origin failed"
fi

DEFAULT=$(git -C "$REPO" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null) || DEFAULT=""
if [ -z "$DEFAULT" ]; then
  for candidate in origin/main origin/master main master; do
    git -C "$REPO" rev-parse -q --verify "$candidate" >/dev/null 2>&1 && { DEFAULT=$candidate; break; }
  done
fi
[ -n "$DEFAULT" ] || not_performed "no default branch found in $REPO"

PRS='[]'
if [ "$HAS_ORIGIN" = 1 ]; then
  PRS=$(cd "$REPO" && gh pr list --state all --limit 200 --json number,title,state,headRefName,url 2>/dev/null) || not_performed "gh pr list failed"
  printf '%s' "$PRS" | jq -e 'type == "array"' >/dev/null 2>&1 || not_performed "gh pr list returned no list"
fi

names_item(){
  local text k
  text=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  set -f
  for k in $KEYWORDS; do
    case "$text" in *"$k"*) set +f; return 0 ;; esac
  done
  set +f
  return 1
}

names_item "$BRANCH" || not_performed "the branch name must carry one of the keywords, or the next session cannot see this reservation"

pr_states(){ printf '%s' "$PRS" | jq -r --arg b "$1" '[.[] | select(.headRefName == $b) | .state] | join(",")'; }

work_in_flight(){ # $1=branch $2=ancestor-counts-as-finished
  local states
  states=$(pr_states "$1")
  case ",$states," in *,OPEN,*) return 0 ;; esac
  [ -z "$states" ] || return 1
  [ "$2" = 1 ] || return 0
  git -C "$REPO" merge-base --is-ancestor "$1" "$DEFAULT" 2>/dev/null && return 1
  return 0
}

ROWS=""
SEEN="|"
add_row(){ ROWS="$ROWS$1"; }

while IFS="$(printf '\t')" read -r url head title; do
  names_item "$head $title" || continue
  add_row "$(printf 'pr\t%s\t%s\topen' "$url" "$head")
"
  SEEN="$SEEN$head|"
done <<EOF
$(printf '%s' "$PRS" | jq -r '.[] | select(.state == "OPEN") | [.url, .headRefName, .title] | @tsv')
EOF

MAIN_WORKTREE=$(git -C "$REPO" rev-parse --show-toplevel 2>/dev/null)
wt_path=""; wt_branch=""
flush_worktree(){
  [ -n "$wt_path" ] || return 0
  if [ "$wt_path" != "$MAIN_WORKTREE" ] && names_item "$wt_path $wt_branch"; then
    if [ -z "$wt_branch" ] || work_in_flight "$wt_branch" 0; then
      add_row "$(printf 'worktree\t%s\t%s\tregistered' "$wt_path" "${wt_branch:-detached}")
"
      SEEN="$SEEN$wt_branch|"
    fi
  fi
  wt_path=""; wt_branch=""
}
while IFS= read -r line; do
  case "$line" in
    "worktree "*) flush_worktree; wt_path=${line#worktree } ;;
    "branch refs/heads/"*) wt_branch=${line#branch refs/heads/} ;;
  esac
done <<EOF
$(git -C "$REPO" worktree list --porcelain 2>/dev/null)
EOF
flush_worktree

while IFS= read -r ref; do
  name=${ref#origin/}
  [ "$ref" != origin ] && [ "$ref" != origin/HEAD ] && [ "$ref" != "$DEFAULT" ] && [ "$name" != "${DEFAULT#origin/}" ] || continue
  case "$SEEN" in *"|$name|"*) continue ;; esac
  names_item "$name" || continue
  work_in_flight "$name" 1 || continue
  add_row "$(printf 'branch\t%s\tunmerged' "$name")
"
  SEEN="$SEEN$name|"
done <<EOF
$(git -C "$REPO" for-each-ref --format='%(refname:short)' refs/heads refs/remotes/origin)
EOF

if [ -n "$ROWS" ]; then
  printf '%s' "$ROWS"
  exit 1
fi

TARGET="$REPO/.claude/worktrees/$BRANCH"
git -C "$REPO" worktree add --no-track -b "$BRANCH" "$TARGET" "$DEFAULT" >/dev/null 2>&1 || not_performed "git worktree add failed for $BRANCH"
printf 'reserved\t%s\t%s\n' "$TARGET" "$BRANCH"
