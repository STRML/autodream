#!/bin/bash

set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
# shellcheck source=/dev/null
. "$HERE/lib-tmp.sh"; suite_tmp ccinflight
INFLIGHT="$REPO/bin/triage-inflight.sh"
REAL_GIT=$(command -v git)

pass=0; fail=0
# shellcheck source=/dev/null
. "$HERE/lib-assert.sh"

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

new_env(){ # prints the root; $root/work is a clone of $root/origin.git, $root/bin/gh serves $root/prs.json
  local root; root=$(mktemp -d "${TMPDIR:-/tmp}/ccinflight.XXXXXX")
  mkdir -p "$root/bin" "$root/seed"
  git init -q --bare -b main "$root/origin.git"
  ( cd "$root/seed" && git init -q -b main && printf 'a\n' > a && git add a && git commit -qm base \
    && git remote add origin "$root/origin.git" && git push -q origin main ) >/dev/null 2>&1
  git clone -q "$root/origin.git" "$root/work" >/dev/null 2>&1
  printf '[]' > "$root/prs.json"
  cat > "$root/bin/gh" <<'STUB'
#!/bin/bash
[ -z "${GH_FAIL:-}" ] || exit 1
head=""; state=all
while [ $# -gt 0 ]; do
  case "$1" in --head) head=$2; shift ;; --state) state=$2; shift ;; esac
  shift
done
jq -c --arg h "$head" --arg s "$state" '[.[] | select(($h == "" or .headRefName == $h) and ($s == "all" or (.state | ascii_downcase) == $s))]' "$PRS_JSON"
STUB
  cat > "$root/bin/git" <<STUB
#!/bin/bash
[ -z "\${GIT_FAIL_ON:-}" ] || case " \$* " in *" \$GIT_FAIL_ON "*) exit 1 ;; esac
exec "$REAL_GIT" "\$@"
STUB
  chmod +x "$root/bin/gh" "$root/bin/git"
  printf '%s' "$root"
}

inflight(){ # $1=root $2=branch, rest=keywords; the repo is $REPO_ARG or $root/work
  local root="$1" branch="$2"; shift 2
  PATH="$root/bin:$PATH" PRS_JSON="$root/prs.json" bash "$INFLIGHT" "${REPO_ARG:-$root/work}" "$branch" "$@" 2>&1
}

pr_json(){ # number title state branch [oid]
  printf '[{"number":%s,"title":"%s","state":"%s","headRefName":"%s","headRefOid":"%s","isCrossRepository":false,"url":"https://example.test/pull/%s"}]' "$1" "$2" "$3" "$4" "${5:-}" "$1"
}

tip(){ git -C "$1/work" rev-parse "$2"; }

commit_on_branch(){ # $1=root $2=branch: a commit that is not on main
  ( cd "$1/work" && git switch -q -c "$2" && printf '%s\n' "$2" > "f-${2//\//-}" && git add . && git commit -qm "$2" && git switch -q main ) >/dev/null 2>&1
}

branch_count(){ git -C "$1/work" branch --list "$2" | wc -l | tr -d ' '; }

echo "# work in flight is reported and nothing is created"
r=$(new_env); pr_json 7 "Walk the X Bookmarks queryId" OPEN fix/xb > "$r/prs.json"
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "1" "an open PR that names the item"
case "$out" in pr*https://example.test/pull/7*) ok "and its URL is printed" ;; *) no "no PR row in: $out" ;; esac
assert_eq "$(branch_count "$r" fix/queryid-new)" "0" "no reservation was made"

r=$(new_env)
git -C "$r/work" worktree add -q --no-track -b fix/queryid-walk "$r/work/.claude/worktrees/fix-queryid" origin/main >/dev/null 2>&1
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "1" "a registered worktree with no commits and no PR"
case "$out" in worktree*fix-queryid*) ok "and the worktree is named" ;; *) no "no worktree row in: $out" ;; esac

r=$(new_env); commit_on_branch "$r" fix/queryid-walk
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "1" "a local branch with commits not on main and no PR"
case "$out" in branch*fix/queryid-walk*) ok "and the branch is named" ;; *) no "no branch row in: $out" ;; esac

r=$(new_env); commit_on_branch "$r" fix/queryid-walk; git -C "$r/work" push -q origin fix/queryid-walk >/dev/null 2>&1; git -C "$r/work" branch -q -D fix/queryid-walk >/dev/null 2>&1
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "1" "a remote-only branch with commits not on main"

r=$(new_env); commit_on_branch "$r" fix/queryid-walk; git -C "$r/work" push -q origin fix/queryid-walk >/dev/null 2>&1; git -C "$r/work" branch -q -f fix/queryid-walk main >/dev/null 2>&1
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "1" "a local branch that is an ancestor of main does not hide newer commits on the remote branch of the same name"

r=$(new_env); pr_json 7 "walk" OPEN fix/xb > "$r/prs.json"
out=$(inflight "$r" fix/queryid-new QUERYID walk); rc=$?
assert_eq "$rc" "1" "keywords match case-insensitively, any one of them"

echo "# finished work and other items do not block"
r=$(new_env); ( cd "$r/work" && git switch -q -c fix/queryid-walk && git switch -q main ) >/dev/null 2>&1
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "0" "a branch already merged into main, no PR"
case "$out" in reserved*fix/queryid-new*) ok "it reserves a worktree" ;; *) no "no reserved row in: $out" ;; esac
if [ -d "$r/work/.claude/worktrees/fix/queryid-new" ]; then ok "and the worktree exists"; else no "the worktree directory is missing"; fi

r=$(new_env); commit_on_branch "$r" fix/queryid-walk; pr_json 7 "queryid" MERGED fix/queryid-walk "$(tip "$r" fix/queryid-walk)" > "$r/prs.json"
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "0" "a squash-merged branch (commits off main, PR merged at that tip)"

r=$(new_env); commit_on_branch "$r" fix/queryid-walk; pr_json 7 "queryid" CLOSED fix/queryid-walk "$(tip "$r" fix/queryid-walk)" > "$r/prs.json"
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "0" "a branch whose only PR was closed at that tip"

r=$(new_env); git -C "$r/work" worktree add -q --no-track -b fix/queryid-walk "$r/work/.claude/worktrees/fix-queryid" origin/main >/dev/null 2>&1
pr_json 7 "queryid" MERGED fix/queryid-walk "$(tip "$r" fix/queryid-walk)" > "$r/prs.json"
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "0" "a leftover worktree whose branch has a merged PR at its tip"

r=$(new_env); git -C "$r/work" worktree add -q --no-track -b fix/queryid-walk "$r/work/.claude/worktrees/fix-queryid" origin/main >/dev/null 2>&1
pr_json 7 "queryid" MERGED fix/queryid-walk 0000000000000000000000000000000000000000 > "$r/prs.json"
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "1" "a new worktree on a reused branch name is not finished by an old PR at another tip"

r=$(new_env); pr_json 9 "Something else entirely" OPEN fix/other > "$r/prs.json"; commit_on_branch "$r" fix/unrelated
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "0" "an open PR and a branch that name another item"

r=$(new_env); commit_on_branch "$r" fix/queryid-walk; git -C "$r/work" push -q origin fix/queryid-walk >/dev/null 2>&1; git -C "$r/work" branch -q -D fix/queryid-walk >/dev/null 2>&1
git --git-dir="$r/origin.git" branch -q -D fix/queryid-walk >/dev/null 2>&1
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "0" "a remote branch deleted on origin is not evidence of work"

echo "# a reservation is recognised by the next session"
r=$(new_env)
out=$(inflight "$r" fix/walk-thing queryid walk); rc=$?
assert_eq "$rc" "0" "the first session reserves"
out=$(inflight "$r" fix/bookmarks-thing queryid bookmarks); rc=$?
assert_eq "$rc" "1" "a second session sharing one keyword, with a branch name that shares none, sees it"
REPO_ARG="$r/work/.claude/worktrees/fix/walk-thing"
out=$(inflight "$r" fix/queryid-third queryid); rc=$?
assert_eq "$rc" "1" "a check launched from inside the reserved linked worktree still sees it"
unset REPO_ARG

echo "# a reservation with other words is shown to the session, which judges it"
r=$(new_env)
out=$(inflight "$r" fix/walk queryid walk); rc=$?
assert_eq "$rc" "0" "the first session reserves"
out=$(inflight "$r" fix/bookmarks bookmarks crawler); rc=$?
assert_eq "$rc" "3" "a second session sharing no keyword is shown the other reservation"
case "$out" in other*fix/walk*queryid\ walk*) ok "with its branch and its keywords" ;; *) no "no other row in: $out" ;; esac
case "$out" in *"proceed	--proceed fix/walk --"*) ok "and prints the exact --proceed flag with -- separator" ;; *) no "no proceed hint in: $out" ;; esac
assert_eq "$(branch_count "$r" fix/bookmarks)" "0" "and nothing was reserved"
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed fix/walk -- "$r/work" fix/bookmarks bookmarks crawler 2>&1); rc=$?
assert_eq "$rc" "0" "--proceed <branch> -- reserves after the session judged the other reservation to be a different item"
r=$(new_env)
out=$(inflight "$r" fix/walk queryid walk); rc=$?
out=$(inflight "$r" fix/bookmarks bookmarks crawler); rc=$?
assert_eq "$rc" "3" "first check exits 3 for fix/walk"
out=$(inflight "$r" fix/second second beta); rc=$?
assert_eq "$rc" "3" "a third session sees fix/walk"
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed fix/walk -- "$r/work" fix/second second beta 2>&1); rc=$?
assert_eq "$rc" "0" "session C reserves under unrelated keywords before B retries"
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed fix/walk -- "$r/work" fix/bookmarks bookmarks crawler 2>&1); rc=$?
assert_eq "$rc" "3" "a new reservation created after exit 3 is not suppressed by --proceed for only the checked branch"
if printf '%s\n' "$out" | grep -Eq '^other	.*	fix/second	second beta$'; then ok "the new unmatched reservation is printed"; else no "missing fix/second in: $out"; fi
if printf '%s\n' "$out" | grep -Eq '^other	.*	fix/walk	'; then no "already-judged fix/walk should not be printed as unmatched: $out"; else ok "already-judged fix/walk is omitted from unmatched rows"; fi
case "$out" in *"proceed	--proceed fix/second --proceed fix/walk --"*) ok "the proceed hint keeps the checked branch and adds the new one" ;; *) no "unexpected proceed hint in: $out" ;; esac
assert_eq "$(branch_count "$r" fix/bookmarks)" "0" "and nothing was reserved on the second exit 3"
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed fix/walk --proceed fix/second -- "$r/work" fix/bookmarks bookmarks crawler 2>&1); rc=$?
assert_eq "$rc" "0" "retrying with both checked branches named reserves"
r=$(new_env)
out=$(inflight "$r" fix/walk queryid walk); rc=$?
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed fix/walk -- "$r/work" fix/walk_two walk_two other 2>&1); rc=$?
assert_eq "$rc" "0" "setup second reservation whose name extends the first"
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed fix/walk -- "$r/work" fix/bookmarks bookmarks crawler 2>&1); rc=$?
assert_eq "$rc" "3" "--proceed matches branch names exactly, not by prefix"
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed fix/walk -- "$r/work" fix/queryid-dup queryid 2>&1); rc=$?
assert_eq "$rc" "1" "--proceed never suppresses a reservation that shares a keyword"
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed fix/walk "$r/work" fix/bookmarks bookmarks crawler 2>&1); rc=$?
assert_eq "$rc" "2" "--proceed without -- separator fails closed"
case "$out" in usage:*) ok "with usage error when -- is missing" ;; *) no "no usage error in: $out" ;; esac
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed "$r/work" fix/bookmarks bookmarks crawler 2>&1); rc=$?
assert_eq "$rc" "2" "legacy bare --proceed before repo path fails closed"
assert_eq "$(branch_count "$r" fix/bookmarks)" "0" "and reserves nothing"
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed /abs/path -- "$r/work" fix/bookmarks bookmarks crawler 2>&1); rc=$?
assert_eq "$rc" "2" "invalid --proceed branch name fails closed after --"
case "$out" in *"is not a valid --proceed branch name"*) ok "and explains why the --proceed branch was rejected" ;; *) no "no branch validation error in: $out" ;; esac
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed 2>&1); rc=$?
assert_eq "$rc" "2" "bare --proceed with no arguments fails closed"
case "$out" in usage:*) ok "with usage error" ;; *) no "no usage error in: $out" ;; esac
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed -- "$r/work" fix/bookmarks bookmarks crawler 2>&1); rc=$?
assert_eq "$rc" "2" "--proceed followed directly by -- fails closed"
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed "" -- "$r/work" fix/bookmarks bookmarks crawler 2>&1); rc=$?
assert_eq "$rc" "2" "empty --proceed value fails closed"
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed --proceed fix/walk -- "$r/work" fix/bookmarks bookmarks crawler 2>&1); rc=$?
assert_eq "$rc" "2" "--proceed followed by another flag fails closed"
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed=fix/walk -- "$r/work" fix/bookmarks bookmarks crawler 2>&1); rc=$?
assert_eq "$rc" "2" "--proceed=BRANCH form fails closed with usage"
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed $'fix/walk\nfix/walk_two' -- "$r/work" fix/bookmarks bookmarks crawler 2>&1); rc=$?
assert_eq "$rc" "2" "newline in --proceed branch name fails closed"
r=$(new_env)
out=$(inflight "$r" "fix/a'b" "a'b" alpha); rc=$?
assert_eq "$rc" "0" "a branch name containing a quote reserves"
out=$(inflight "$r" fix/bookmarks bookmarks crawler); rc=$?
assert_eq "$rc" "3" "and shows up on exit 3"
case "$out" in *"proceed	--proceed fix/a\\'b --"*) ok "proceed hint shell-escapes branch punctuation" ;; *) no "unescaped proceed hint in: $out" ;; esac
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed "fix/a'b" -- "$r/work" fix/bookmarks bookmarks crawler 2>&1); rc=$?
assert_eq "$rc" "0" "repeatable --proceed matches punctuated branch names"
r=$(new_env)
out=$(inflight "$r" fix/a,b a,b alpha); rc=$?
assert_eq "$rc" "0" "a branch name containing a comma reserves"
out=$(inflight "$r" fix/bookmarks bookmarks crawler); rc=$?
assert_eq "$rc" "3" "and shows up on exit 3"
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed fix/a,b -- "$r/work" fix/bookmarks bookmarks crawler 2>&1); rc=$?
assert_eq "$rc" "0" "repeatable --proceed preserves commas inside branch names"
r=$(new_env)
out=$(inflight "$r" fix/walk queryid walk); rc=$?
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed fix/walk -- "$r/work" fix/second second beta 2>&1); rc=$?
git -C "$r/work" worktree remove --force "$r/work/.claude/worktrees/fix/walk" >/dev/null 2>&1
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed fix/walk -- "$r/work" fix/bookmarks bookmarks crawler 2>&1); rc=$?
assert_eq "$rc" "3" "a removed judged branch drops out of the proceed hint while the active one stays"
case "$out" in *"proceed	--proceed fix/second --"*) ok "proceed hint lists only the active branch" ;; *) no "stale branch in proceed hint: $out" ;; esac
case "$out" in *fix/walk*) no "removed branch leaked into exit 3 output: $out" ;; *) ok "removed branch is absent from exit 3 output" ;; esac
r=$(new_env)
mkdir -p "$r/rel"
git clone -q "$r/origin.git" "$r/rel/frontend" >/dev/null 2>&1
git clone -q "$r/origin.git" "$r/rel/search-index" >/dev/null 2>&1
out=$(cd "$r/rel" && PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" frontend fix/walk walk crawl 2>&1); rc=$?
assert_eq "$rc" "0" "setup relative frontend reservation"
out=$(cd "$r/rel" && PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" frontend search-index reindex index catalog 2>&1); rc=$?
assert_eq "$rc" "3" "relative frontend check exits 3 for fix/walk"
out=$(cd "$r/rel" && PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed frontend search-index reindex index catalog 2>&1); rc=$?
assert_eq "$rc" "2" "legacy bare --proceed with a relative repo name fails closed instead of shifting into the next repo"
assert_eq "$(git -C "$r/rel/frontend" branch --list search-index reindex | wc -l | tr -d ' ')" "0" "no branch was created in frontend"
assert_eq "$(git -C "$r/rel/search-index" branch --list reindex | wc -l | tr -d ' ')" "0" "no branch was created in search-index"
r=$(new_env)
out=$(inflight "$r" fix/walk queryid walk); rc=$?
git -C "$r/work" worktree remove --force "$r/work/.claude/worktrees/fix/walk" >/dev/null 2>&1
out=$(inflight "$r" fix/bookmarks bookmarks crawler); rc=$?
assert_eq "$rc" "0" "a reservation whose worktree was removed shows nothing"

echo "# a reused branch name that starts at the tip of an old PR is still a fresh reservation"
r=$(new_env)
old=$(tip "$r" main)
pr_json 7 "queryid" CLOSED fix/queryid-walk "$old" > "$r/prs.json"
out=$(inflight "$r" fix/queryid-walk queryid); rc=$?
assert_eq "$rc" "0" "the first session reserves although an old closed PR has the default tip as its head"
out=$(inflight "$r" fix/queryid-other queryid); rc=$?
assert_eq "$rc" "1" "and the second session sees that reservation instead of treating the old PR as finishing it"

echo "# branch names that differ only by _ and / do not share a reservation file"
r=$(new_env)
out=$(inflight "$r" fix/walk_thing/x walk_thing queryid); rc=$?
assert_eq "$rc" "0" "the first session reserves"
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed fix/walk_thing/x -- "$r/work" fix/walk/thing_x thing_x bookmarks 2>&1); rc=$?
assert_eq "$rc" "0" "a second branch whose old file name would have been the same reserves too"
assert_eq "$(ls "$r/work/.git/triage-reservations" | wc -l | tr -d ' ')" "2" "each keeps its own reservation file"
out=$(inflight "$r" fix/queryid-third queryid); rc=$?
assert_eq "$rc" "1" "so a later session still finds the first through its recorded keywords"

echo "# a reservation that cannot be read is not a non-match"
r=$(new_env)
out=$(inflight "$r" fix/walk-x walk queryid); rc=$?
chmod 000 "$r/work/.git/triage-reservations/fix_swalk-x"
out=$(inflight "$r" fix/bookmarks-y bookmarks queryid); rc=$?
chmod 644 "$r/work/.git/triage-reservations/fix_swalk-x"
assert_eq "$rc" "2" "an unreadable reservation exits 2"
chmod 000 "$r/work/.git/triage-reservations/fix_swalk-x"
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed fix/walk-x -- "$r/work" fix/other-y other 2>&1); rc=$?
chmod 644 "$r/work/.git/triage-reservations/fix_swalk-x"
assert_eq "$rc" "2" "an unreadable reservation still exits 2 when named in --proceed"

echo "# a check that could not run is not an empty result"
r=$(new_env)
out=$(GH_FAIL=1 inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "2" "gh fails"
case "$out" in check-not-performed*) ok "it says the check was not performed" ;; *) no "no reason in: $out" ;; esac
assert_eq "$(branch_count "$r" fix/queryid-new)" "0" "and nothing was reserved"
out=$(GIT_FAIL_ON="worktree list" inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "2" "git worktree list fails"
out=$(GIT_FAIL_ON="for-each-ref" inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "2" "git for-each-ref fails"
assert_eq "$(branch_count "$r" fix/queryid-new)" "0" "and still nothing was reserved"
jq -n '[range(0;1000) | {number: ., title: "x", state: "OPEN", headRefName: "b\(.)", headRefOid: "", isCrossRepository: false, url: "u"}]' > "$r/prs.json"
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "2" "a PR list that fills its limit may be cut short"
assert_eq "$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" "$r/nowhere" b k >/dev/null 2>&1; echo $?)" "2" "a directory that is not a repo"
assert_eq "$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" "$r/work" "bad branch" k >/dev/null 2>&1; echo $?)" "2" "a branch name git rejects"
assert_eq "$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" "$r/work" b >/dev/null 2>&1; echo $?)" "2" "missing keywords"
out=$(inflight "$r" fix/unrelated-name queryid); rc=$?
assert_eq "$rc" "2" "a branch name that carries no keyword is refused"
r=$(new_env); git -C "$r/work" remote remove origin >/dev/null 2>&1
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "2" "a repository with no origin cannot have its remote checked"
r=$(new_env); git -C "$r/work" branch fix/queryid-new >/dev/null 2>&1
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "2" "a leftover branch with the fix name stops the reservation"
case "$out" in *"already exists with no worktree"*) ok "it names the leftover branch" ;; *) no "no leftover-branch reason in: $out" ;; esac
r=$(new_env); mkdir -p "$r/work/.claude/worktrees/fix/queryid-new"; printf 'x\n' > "$r/work/.claude/worktrees/fix/queryid-new/keep"
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "2" "a worktree add that git refuses"
case "$out" in *"failed for fix/queryid-new: "*[a-z]*) ok "it prints the error git gave" ;; *) no "no git error in: $out" ;; esac
out=$(inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "2" "a re-run after a refused add still stops"
assert_eq "$(branch_count "$r" fix/queryid-new)" "0" "a refused add leaves no branch behind"
case "$out" in *"failed for fix/queryid-new: "*) ok "and still says why" ;; *) no "no reason on re-run: $out" ;; esac
r=$(new_env)
out=$(GIT_FAIL_ON='checkout -q -b' inflight "$r" fix/queryid-new queryid); rc=$?
assert_eq "$rc" "2" "a branch step that fails after a detached add stops the reservation"
case "$out" in *"could not create fix/queryid-new in the new worktree"*) ok "and says the branch step failed" ;; *) no "no branch-step reason: $out" ;; esac
[ ! -e "$r/work/.claude/worktrees/fix/queryid-new" ] && ok "and removes the detached worktree" || no "the detached worktree was left at $r/work/.claude/worktrees/fix/queryid-new"
assert_eq "$(branch_count "$r" fix/queryid-new)" "0" "and leaves no branch"
[ ! -e "$r/work/.git/triage-reservations/fix_squeryid-new" ] && ok "and leaves no reservation" || no "a reservation was left behind"

echo "# repo hooks do not run during a reservation"
r=$(new_env); mkdir -p "$r/work/.git/hooks"
printf '#!/bin/sh\ntouch "%s/hook-ran"\nexit 1\n' "$r" > "$r/work/.git/hooks/post-checkout"; chmod +x "$r/work/.git/hooks/post-checkout"
out=$(inflight "$r" fix/queryid-hook queryid); rc=$?
assert_eq "$rc" "0" "a failing post-checkout hook does not stop the reservation"
[ ! -e "$r/hook-ran" ] && ok "and the hook never ran" || no "the post-checkout hook ran"

echo "# a run killed after the detached add stays visible"
r=$(new_env)
git -C "$r/work" worktree add -q --detach "$r/work/.claude/worktrees/fix/walk" origin/main >/dev/null 2>&1
mkdir -p "$r/work/.git/triage-reservations"; printf 'walk queryid\n%s\n' "$(git -C "$r/work" rev-parse origin/main)" > "$r/work/.git/triage-reservations/fix_swalk"
out=$(inflight "$r" fix/queryid-two queryid); rc=$?
assert_eq "$rc" "1" "a detached worktree whose reservation shares a keyword is in flight"
out=$(inflight "$r" fix/other-thing other); rc=$?
assert_eq "$rc" "3" "and one with unrelated words is listed beside it"
case "$out" in *"other	"*"/work/.claude/worktrees/fix/walk	fix/walk	walk queryid"*) ok "with its reservation key in column 3" ;; *) no "detached reservation key missing in: $out" ;; esac
case "$out" in *"proceed	--proceed fix/walk --"*) ok "and its exact --proceed flag" ;; *) no "detached proceed hint missing in: $out" ;; esac
out=$(PATH="$r/bin:$PATH" PRS_JSON="$r/prs.json" bash "$INFLIGHT" --proceed fix/walk -- "$r/work" fix/other-thing other 2>&1); rc=$?
assert_eq "$rc" "0" "passing the detached reservation's key to --proceed reserves"

echo "# a worktree outside .claude/worktrees matches on its own name only"
r=$(new_env); mkdir -p "$r/dotfiles"
git -C "$r/work" worktree add -q --detach "$r/dotfiles/held-wt" origin/main >/dev/null 2>&1
out=$(inflight "$r" fix/dotfiles-x dotfiles); rc=$?
assert_eq "$rc" "0" "a keyword in the parent directory of an outside worktree is not in flight"

echo "# a bare repo with an outside work tree, like ~/.dotfiles"
r=$(new_env)
git clone -q --bare "$r/origin.git" "$r/dot.git" >/dev/null 2>&1
git -C "$r/dot.git" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
git -C "$r/dot.git" fetch -q origin >/dev/null 2>&1
out=$(REPO_ARG="$r/dot.git" inflight "$r" fix/queryid-dot queryid); rc=$?
assert_eq "$rc" "0" "a bare repo can be reserved in"
case "$out" in "reserved	$r/dot.git/.claude/worktrees/fix/queryid-dot	fix/queryid-dot"*) ok "inside its git directory" ;; *) no "unexpected reservation: $out" ;; esac
[ -f "$r/dot.git/.claude/worktrees/fix/queryid-dot/a" ] && ok "and the worktree holds the tracked file" || no "the tracked file is missing from the bare repo's worktree"
assert_eq "$(git -C "$r/dot.git/.claude/worktrees/fix/queryid-dot" symbolic-ref --short HEAD)" "fix/queryid-dot" "and is on the fix branch"
out=$(REPO_ARG="$r/dot.git" inflight "$r" fix/queryid-other queryid); rc=$?
assert_eq "$rc" "1" "a second item with the same keyword in the bare repo is in flight"
out=$(REPO_ARG="$r/dot.git" inflight "$r" fix/dotfiles-thing dotfiles); rc=$?
assert_eq "$rc" "3" "a keyword that only the repo path carries is not in flight, only listed beside the other reservation"
r=$(new_env); git -C "$r/work" worktree add -q --no-track -b fix/queryid-held "$r/held-wt" origin/main >/dev/null 2>&1
pr_json 7 "queryid" MERGED fix/queryid-held "$(tip "$r" fix/queryid-held)" > "$r/prs.json"
out=$(inflight "$r" fix/queryid-held queryid); rc=$?
assert_eq "$rc" "2" "a merged branch still checked out in a worktree stops the reservation"
case "$out" in *"is checked out at"*) ok "and names that worktree" ;; *) no "no worktree named: $out" ;; esac

echo "# two sessions on one repo cannot both reserve"
r=$(new_env)
( inflight "$r" fix/queryid-one queryid > "$r/out1"; echo $? > "$r/rc1" ) &
( inflight "$r" fix/queryid-two queryid > "$r/out2"; echo $? > "$r/rc2" ) &
wait
assert_eq "$(sort "$r/rc1" "$r/rc2" | tr '\n' ' ')" "0 1 " "one reserves and the other sees it"

printf '\npassed: %s   failed: %s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
