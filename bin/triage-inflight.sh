#!/bin/bash

set -u

HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=/dev/null
. "$HERE/lib-flock.sh"

PR_LIST_LIMIT=1000
HEAD_PR_LIMIT=30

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
git -C "$REPO" remote get-url origin >/dev/null 2>&1 || not_performed "$REPO has no origin remote, so work on the remote cannot be checked"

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

RESERVATIONS="$COMMON/triage-reservations"
reservation_file(){ printf '%s/%s' "$RESERVATIONS" "$(printf '%s' "$1" | tr '/' '_')"; }

shares_keyword(){ # $1=branch: does the reservation recorded for it share a keyword with this session
  local file stored k
  file=$(reservation_file "$1")
  [ -f "$file" ] || return 1
  stored=$(cat "$file") || return 1
  set -f
  for k in $KEYWORDS; do
    case " $stored " in *" $k "*) set +f; return 0 ;; esac
  done
  set +f
  return 1
}

flock_acquire "$COMMON/triage-claim.lock" 120 || not_performed "another session holds the triage claim for $REPO"

git -C "$REPO" fetch --quiet --prune origin >/dev/null 2>&1 || not_performed "git fetch origin failed"

DEFAULT=$(git -C "$REPO" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null) || DEFAULT=""
if [ -z "$DEFAULT" ]; then
  for candidate in origin/main origin/master; do
    git -C "$REPO" rev-parse -q --verify "$candidate" >/dev/null 2>&1 && { DEFAULT=$candidate; break; }
  done
fi
[ -n "$DEFAULT" ] || not_performed "no default branch found in $REPO"

OPEN_PRS=$(cd "$REPO" && gh pr list --state open --limit "$PR_LIST_LIMIT" --json number,title,headRefName,url 2>/dev/null) || not_performed "gh pr list failed"
printf '%s' "$OPEN_PRS" | jq -e 'type == "array"' >/dev/null 2>&1 || not_performed "gh pr list returned no list"
[ "$(printf '%s' "$OPEN_PRS" | jq length)" -lt "$PR_LIST_LIMIT" ] || not_performed "more than $PR_LIST_LIMIT open PRs: the list may be cut short"

finished(){ # $1=branch $2=tip $3=1 when an ancestor of the default branch counts as finished
  local prs
  prs=$(cd "$REPO" && gh pr list --head "$1" --state all --limit "$HEAD_PR_LIMIT" --json state,headRefOid,isCrossRepository 2>/dev/null) || not_performed "gh pr list --head $1 failed"
  printf '%s' "$prs" | jq -e 'type == "array"' >/dev/null 2>&1 || not_performed "gh pr list --head $1 returned no list"
  [ "$(printf '%s' "$prs" | jq length)" -lt "$HEAD_PR_LIMIT" ] || not_performed "more than $HEAD_PR_LIMIT PRs on $1: the list may be cut short"
  [ "$(printf '%s' "$prs" | jq --arg t "$2" 'any(.[]; .state == "OPEN")')" = false ] || return 1
  [ "$(printf '%s' "$prs" | jq --arg t "$2" 'any(.[]; (.state == "MERGED" or .state == "CLOSED") and .headRefOid == $t and .isCrossRepository == false)')" = true ] && return 0
  [ "$3" = 1 ] && git -C "$REPO" merge-base --is-ancestor "$2" "$DEFAULT" 2>/dev/null && return 0
  return 1
}

ROWS=""
SEEN="|"
add_row(){ ROWS="$ROWS$1"; SEEN="$SEEN$2|"; }

OPEN_ROWS=$(printf '%s' "$OPEN_PRS" | jq -r '.[] | [.url, .headRefName, .title] | @tsv') || not_performed "jq could not read the open PRs"
while IFS="$(printf '\t')" read -r url head title; do
  [ -n "$url" ] || continue
  names_item "$head $title" || shares_keyword "$head" || continue
  add_row "$(printf 'pr\t%s\t%s\topen' "$url" "$head")
" "$head"
done <<EOF
$OPEN_ROWS
EOF

WORKTREES=$(git -C "$REPO" worktree list --porcelain 2>/dev/null) || not_performed "git worktree list failed"
wt_index=-1; wt_path=""; wt_branch=""; wt_head=""
flush_worktree(){
  [ -n "$wt_path" ] || return 0
  if [ "$wt_index" -gt 0 ] && { names_item "$wt_path $wt_branch" || { [ -n "$wt_branch" ] && shares_keyword "$wt_branch"; }; }; then
    if [ -z "$wt_branch" ] || ! finished "$wt_branch" "$wt_head" 0; then
      add_row "$(printf 'worktree\t%s\t%s\tregistered' "$wt_path" "${wt_branch:-detached}")
" "$wt_branch"
    fi
  fi
  wt_path=""; wt_branch=""; wt_head=""
}
while IFS= read -r line; do
  case "$line" in
    "worktree "*) flush_worktree; wt_index=$((wt_index + 1)); wt_path=${line#worktree } ;;
    "HEAD "*) wt_head=${line#HEAD } ;;
    "branch refs/heads/"*) wt_branch=${line#branch refs/heads/} ;;
  esac
done <<EOF
$WORKTREES
EOF
flush_worktree

REFS=$(git -C "$REPO" for-each-ref --format='%(refname)%09%(objectname)' refs/heads refs/remotes/origin 2>/dev/null) || not_performed "git for-each-ref failed"
while IFS="$(printf '\t')" read -r ref tip; do
  [ -n "$ref" ] || continue
  case "$ref" in
    refs/heads/*) name=${ref#refs/heads/} ;;
    refs/remotes/origin/HEAD) continue ;;
    refs/remotes/origin/*) name=${ref#refs/remotes/origin/} ;;
  esac
  [ "$name" != "${DEFAULT#origin/}" ] || continue
  case "$SEEN" in *"|$name|"*) continue ;; esac
  names_item "$name" || shares_keyword "$name" || continue
  finished "$name" "$tip" 1 && continue
  add_row "$(printf 'branch\t%s\tunmerged' "$name")
" "$name"
done <<EOF
$REFS
EOF

if [ -n "$ROWS" ]; then
  printf '%s' "$ROWS"
  exit 1
fi

TARGET="$REPO/.claude/worktrees/$BRANCH"
mkdir -p "$RESERVATIONS" || not_performed "cannot create $RESERVATIONS"
printf '%s\n' "$KEYWORDS" > "$(reservation_file "$BRANCH")" || not_performed "cannot record the reservation in $RESERVATIONS"
git -C "$REPO" worktree add --no-track -b "$BRANCH" "$TARGET" "$DEFAULT" >/dev/null 2>&1 || not_performed "git worktree add failed for $BRANCH"
printf 'reserved\t%s\t%s\n' "$TARGET" "$BRANCH"
