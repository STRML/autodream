#!/bin/bash

set -u

HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=/dev/null
. "$HERE/lib-flock.sh"

PR_LIST_LIMIT=1000
HEAD_PR_LIMIT=30

NL=$(printf '\n.'); NL=${NL%.}
usage(){ echo "usage: triage-inflight.sh [[--proceed BRANCH]... --] REPO BRANCH KEYWORD..." >&2; exit 2; }
PROCEED_BRANCHES=""
PROCEED_SEEN=0
SAW_SEP=0
while [ $# -gt 0 ]; do
  case "$1" in
    --proceed)
      [ $# -ge 2 ] || usage
      case "$2" in ""|-*|*"$NL"*) usage ;; esac
      PROCEED_SEEN=1
      PROCEED_BRANCHES="$PROCEED_BRANCHES$2$NL"
      shift 2
      ;;
    --proceed=*) usage ;;
    --) SAW_SEP=1; shift; break ;;
    *) break ;;
  esac
done
[ "$PROCEED_SEEN" = 0 ] || [ "$SAW_SEP" = 1 ] || usage
[ $# -ge 3 ] || usage
REPO=$1; BRANCH=$2; shift 2
KEYWORDS=$(printf '%s' "$*" | tr '[:upper:]' '[:lower:]')

not_performed(){ printf 'check-not-performed\t%s\n' "$1"; exit 2; }

for tool in git gh jq python3; do
  command -v "$tool" >/dev/null 2>&1 || not_performed "$tool is not installed"
done
if [ -n "$PROCEED_BRANCHES" ]; then
  while IFS= read -r pb; do
    [ -n "$pb" ] || continue
    git check-ref-format --branch "$pb" >/dev/null 2>&1 || not_performed "$pb is not a valid --proceed branch name"
  done <<EOF
$PROCEED_BRANCHES
EOF
fi
git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1 || not_performed "$REPO is not a git repository"
REPO=$(cd "$REPO" && pwd) || not_performed "cannot resolve $REPO"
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
reservation_file(){ printf '%s/%s' "$RESERVATIONS" "$(printf '%s' "$1" | sed 's/_/_u/g; s#/#_s#g')"; }

reservation_field(){ # $1=branch $2=line number; empty when the branch has no reservation
  local file
  file=$(reservation_file "$1")
  [ -f "$file" ] || return 0
  sed -n "$2p" "$file"
}

shares_keyword(){ # $1=branch: does the reservation recorded for it share a keyword with this session
  local file stored k
  file=$(reservation_file "$1")
  [ -f "$file" ] || return 1
  stored=$(sed -n 1p "$file") || not_performed "cannot read the reservation for $1"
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
  local prs base
  base=$(reservation_field "$1" 2) || not_performed "cannot read the reservation for $1"
  prs=$(cd "$REPO" && gh pr list --head "$1" --state all --limit "$HEAD_PR_LIMIT" --json state,headRefOid,isCrossRepository 2>/dev/null) || not_performed "gh pr list --head $1 failed"
  printf '%s' "$prs" | jq -e 'type == "array"' >/dev/null 2>&1 || not_performed "gh pr list --head $1 returned no list"
  [ "$(printf '%s' "$prs" | jq length)" -lt "$HEAD_PR_LIMIT" ] || not_performed "more than $HEAD_PR_LIMIT PRs on $1: the list may be cut short"
  [ "$(printf '%s' "$prs" | jq 'any(.[]; .state == "OPEN")')" = false ] || return 1
  [ "$(printf '%s' "$prs" | jq --arg t "$2" 'any(.[]; (.state == "MERGED" or .state == "CLOSED") and .headRefOid == $t and .headRefOid != $b and .isCrossRepository == false)' --arg b "$base")" = true ] && return 0
  [ "$3" = 1 ] && git -C "$REPO" merge-base --is-ancestor "$2" "$DEFAULT" 2>/dev/null && return 0
  return 1
}

ROWS=""
OTHERS=""
PROCEED_HINT=""
SEEN="|"
add_row(){ ROWS="$ROWS$1"; SEEN="$SEEN$2|"; }
is_proceeded(){
  local target="$1" b
  [ -n "$target" ] && [ -n "$PROCEED_BRANCHES" ] || return 1
  while IFS= read -r b; do
    [ "$b" = "$target" ] && return 0
  done <<EOF
$PROCEED_BRANCHES
EOF
  return 1
}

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
worktree_name(){ case "$1" in */.claude/worktrees/*) printf '%s' "${1##*/.claude/worktrees/}" ;; *) printf '%s' "${1##*/}" ;; esac; }
flush_worktree(){
  [ -n "$wt_path" ] || return 0
  wt_name=$(worktree_name "$wt_path")
  wt_key=${wt_branch:-$wt_name}
  if [ "$wt_index" -gt 0 ] && { names_item "$wt_name $wt_branch" || shares_keyword "$wt_key"; }; then
    if [ -z "$wt_branch" ] || ! finished "$wt_branch" "$wt_head" 0; then
      add_row "$(printf 'worktree\t%s\t%s\tregistered' "$wt_path" "${wt_branch:-detached}")
" "$wt_branch"
    fi
  elif [ "$wt_index" -gt 0 ] && [ -f "$(reservation_file "$wt_key")" ] && { [ -z "$wt_branch" ] || ! finished "$wt_branch" "$wt_head" 0; }; then
    other_keywords=$(reservation_field "$wt_key" 1) || not_performed "cannot read the reservation for $wt_key"
    PROCEED_HINT="${PROCEED_HINT:+$PROCEED_HINT }--proceed $(printf '%q' "$wt_key")"
    if ! is_proceeded "$wt_key"; then
      OTHERS="$OTHERS$(printf 'other\t%s\t%s\t%s' "$wt_path" "$wt_key" "$other_keywords")
"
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
if [ -n "$OTHERS" ]; then
  printf '%s' "$OTHERS"
  printf 'proceed\t%s --\n' "$PROCEED_HINT"
  exit 3
fi

TARGET="$REPO/.claude/worktrees/$BRANCH"
mkdir -p "$RESERVATIONS" || not_performed "cannot create $RESERVATIONS"
BASE=$(git -C "$REPO" rev-parse "$DEFAULT") || not_performed "cannot resolve $DEFAULT"
HELD_AT=$(printf '%s\n' "$WORKTREES" | awk -v ref="branch refs/heads/$BRANCH" '/^worktree /{p=substr($0,10)} $0==ref{print p}')
[ -z "$HELD_AT" ] || not_performed "branch $BRANCH is checked out at $HELD_AT: pick another fix branch name, or, if that is a linked worktree whose work is done, remove it"
! git -C "$REPO" show-ref -q --verify "refs/heads/$BRANCH" || not_performed "branch $BRANCH already exists with no worktree, likely left by an earlier failed run: delete it if it holds no commits of its own, then run again"
printf '%s\n%s\n' "$KEYWORDS" "$BASE" > "$(reservation_file "$BRANCH")" || not_performed "cannot record the reservation in $RESERVATIONS"
drop_reservation(){ rm -f "$(reservation_file "$BRANCH")" 2>/dev/null || printf '; the reservation file %s could not be removed' "$(reservation_file "$BRANCH")"; }
NOHOOKS="core.hooksPath=/dev/null"
ADD_OUT=$(git -c "$NOHOOKS" -C "$REPO" worktree add --detach "$TARGET" "$DEFAULT" 2>&1) || not_performed "git worktree add failed for $BRANCH: $(printf '%s' "$ADD_OUT" | tr '\n' ' ')$(drop_reservation)"
BRANCH_OUT=$(git -c "$NOHOOKS" -C "$TARGET" checkout -q -b "$BRANCH" 2>&1) || {
  REMOVE_OUT=$(git -c "$NOHOOKS" -C "$REPO" worktree remove "$TARGET" 2>&1) || not_performed "could not create $BRANCH in the new worktree ($(printf '%s' "$BRANCH_OUT" | tr '\n' ' ')), and removing the detached worktree at $TARGET failed ($(printf '%s' "$REMOVE_OUT" | tr '\n' ' ')): remove it with git worktree remove; its reservation is kept so the next run lists it"
  not_performed "could not create $BRANCH in the new worktree: $(printf '%s' "$BRANCH_OUT" | tr '\n' ' ')$(drop_reservation)"
}
printf 'reserved\t%s\t%s\n' "$TARGET" "$BRANCH"
