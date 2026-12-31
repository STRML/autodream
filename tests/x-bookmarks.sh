#!/bin/bash

set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)
# shellcheck source=/dev/null
. "$HERE/lib-tmp.sh"; suite_tmp xbmt
BIN="$REPO/bin/x-bookmarks.sh"

pass=0; fail=0
# shellcheck source=/dev/null
. "$HERE/lib-assert.sh"

fixture_page(){ cat <<'JSON'
{"data":{"bookmark_timeline_v2":{"timeline":{"instructions":[{"type":"TimelineAddEntries","entries":[
{"entryId":"tweet-100","content":{"itemContent":{"tweet_results":{"result":{
  "rest_id":"100",
  "core":{"user_results":{"result":{"core":{"screen_name":"olderauthor","name":"Older"}}}},
  "legacy":{"full_text":"the older post","created_at":"Mon Jul 28 10:00:00 +0000 2026","entities":{"urls":[]}}}}}}},
{"entryId":"tweet-200","content":{"itemContent":{"tweet_results":{"result":{
  "rest_id":"200",
  "core":{"user_results":{"result":{"core":{"screen_name":"newerauthor","name":"Newer"}}}},
  "legacy":{"full_text":"the newer post","created_at":"Fri Aug 01 10:00:00 +0000 2026","entities":{"urls":[{"expanded_url":"https://example.com/article"}]}}}}}}},
{"entryId":"cursor-bottom-0","content":{"cursorType":"Bottom","value":"CURSOR_END"}}
]}]}}}}
JSON
}

make_curl_shim(){ # $1=bindir
  mkdir -p "$1"
  cat > "$1/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do
  [ "$prev" = "-o" ] && out="$a"
  prev="$a"
done
[ -n "$out" ] && { if [ -n "${MOCK_BODY:-}" ] && [ -f "${MOCK_BODY}" ]; then cat "$MOCK_BODY" > "$out"; else printf '{}' > "$out"; fi; }
printf '%s' "${MOCK_CODE:-200}"
exit 0
SH
  chmod +x "$1/curl"
  cat > "$1/sleep" <<'SH'
#!/bin/bash
[ -n "${MOCK_SLEEP_LOG:-}" ] && printf '%s\n' "$*" >> "$MOCK_SLEEP_LOG"
exit 0
SH
  chmod +x "$1/sleep"
}

setup(){
  local root; root=$(mktemp -d "${TMPDIR:-/tmp}/xbmt.XXXXXX")
  mkdir -p "$root/state" "$root/findings" "$root/bin"
  printf 'X_AUTH_TOKEN=token\nX_CT0=csrf\n' > "$root/creds"; chmod 600 "$root/creds"
  printf 'CACHEDQUERYID' > "$root/state/query-id"
  make_curl_shim "$root/bin"
  fixture_page > "$root/page.json"
  printf '%s' "$root"
}
run_bm(){ # $1=root, rest = args ; MOCK_CODE/MOCK_BODY/X_CREDS_FILE inherited
  local root="$1"; shift
  PATH="$root/bin:$PATH" \
  AUTODREAM_DIR="$root" AUTODREAM_CONFIG="$root/no-such-config" \
  X_CREDS_FILE="${X_CREDS_FILE:-$root/creds}" X_STATE_DIR="$root/state" \
  X_MAX_PAGES="${X_MAX_PAGES:-1}" MOCK_BODY="${MOCK_BODY:-$root/page.json}" MOCK_SLEEP_LOG="${MOCK_SLEEP_LOG:-}" \
  bash "$BIN" "$@" > "$root/out.txt" 2>&1
}

test_pages_are_paced_and_the_last_one_is_not_waited_on(){
  echo "# pacing: two seconds between pages, and no wait after the last page the run will fetch"
  local root; root=$(setup)
  : > "$root/sleeps"
  X_MAX_PAGES=1 MOCK_SLEEP_LOG="$root/sleeps" run_bm "$root" collect "$root/findings"
  assert_eq "$(wc -l < "$root/sleeps" | tr -d ' ')" "0" "a one-page run never sleeps: nothing follows the page"
  rm -rf "$root"
  root=$(setup)
  : > "$root/sleeps"
  X_MAX_PAGES=2 MOCK_SLEEP_LOG="$root/sleeps" run_bm "$root" collect "$root/findings"
  assert_eq "$(cat "$root/sleeps")" "2" "a two-page run waits once, two seconds, between the pages"
  rm -rf "$root"
}

test_not_configured(){
  echo "# no credentials -> a not-configured stub, an empty manifest, exit 0"
  local root; root=$(setup)
  X_CREDS_FILE="$root/does-not-exist" run_bm "$root" collect "$root/findings"
  assert_eq "$?" "0" "exits 0 with no credentials"
  assert_file "$root/findings/x-bookmarks.md" "the output file is written anyway"
  assert_grep "$root/findings/x-bookmarks.md" "not configured" "it says the feature is not configured"
  assert_nogrep "$root/findings/x-bookmarks.md" "fetch failed" "an absent config is not reported as a failure"
  assert_eq "$(wc -c < "$root/findings/x-bookmarks-manifest.txt" | tr -d ' ')" "0" "the manifest is empty"
  rm -rf "$root"
}

test_auth_failure(){
  echo "# HTTP 401 -> the fetch-failed header names the re-paste remediation, exit 0"
  local root; root=$(setup)
  MOCK_CODE=401 run_bm "$root" collect "$root/findings"
  assert_eq "$?" "0" "exits 0 so the nightly run continues"
  assert_grep "$root/findings/x-bookmarks.md" "^# x-bookmarks: fetch failed" "the first line is the failure header"
  assert_grep "$root/findings/x-bookmarks.md" "auth_token" "the remediation names the cookies to re-paste"
  rm -rf "$root"
}

test_stale_queryid_clears_cache(){
  echo "# HTTP 400 -> the cached queryId is dropped so the next run re-scrapes it"
  local root; root=$(setup)
  MOCK_CODE=400 run_bm "$root" collect "$root/findings"
  [ ! -f "$root/state/query-id" ] && ok "the stale queryId cache was cleared" || no "the stale queryId cache survived"
  assert_grep "$root/findings/x-bookmarks.md" "400" "the report names the status code"
  rm -rf "$root"
}

test_queryid_source_is_recorded(){
  echo "# every collect records where the queryId came from, including when it never looked"
  local root; root=$(setup)
  run_bm "$root" collect "$root/findings"
  assert_grep "$root/findings/x-bookmarks-queryid.txt" "^cache$" "a reused id is recorded as cache, not as a working walk"
  rm -f "$root/state/query-id"
  run_bm "$root" collect "$root/findings2"
  assert_grep "$root/findings2/x-bookmarks-queryid.txt" "^layout_changed$" "a page that loaded but yielded no queryId is recorded as a layout change"
  X_CREDS_FILE="$root/does-not-exist" run_bm "$root" collect "$root/findings3"
  assert_grep "$root/findings3/x-bookmarks-queryid.txt" "^not_attempted$" "and an unconfigured run says the walk never ran"
  rm -rf "$root"
}

test_parse_and_emit(){
  echo "# a real-shaped response parses into markdown, a manifest, and state"
  local root; root=$(setup)
  run_bm "$root" collect "$root/findings"
  local md="$root/findings/x-bookmarks.md"
  assert_grep "$md" "@newerauthor"       "the author handle is read from user core"
  assert_grep "$md" "the newer post"     "the post text is present"
  assert_grep "$md" "x.com/newerauthor/status/200" "the permalink is built from handle and id"
  assert_grep "$md" "example.com/article" "the expanded link is included"
  assert_eq "$(wc -l < "$root/findings/x-bookmarks-manifest.txt" | tr -d ' ')" "2" "both bookmarks are in the manifest"
  assert_eq "$(wc -l < "$root/state/seen.jsonl" | tr -d ' ')" "2" "both bookmarks are recorded in state"
  rm -rf "$root"
}

test_newest_first(){
  echo "# emit order is by tweet id descending, not by position in the state file"
  local root; root=$(setup)
  run_bm "$root" collect "$root/findings"
  assert_eq "$(head -1 "$root/findings/x-bookmarks-manifest.txt")" "200" "the newer bookmark is listed first"
  rm -rf "$root"
}

test_mark_read_then_not_relisted(){
  echo "# once marked read, a bookmark is not offered again"
  local root; root=$(setup)
  run_bm "$root" collect "$root/findings"
  run_bm "$root" mark-read "$root/findings"
  assert_eq "$(grep -c '"read_on":null' "$root/state/seen.jsonl")" "0" "no bookmark is left unread"
  assert_eq "$(wc -l < "$root/state/seen.jsonl" | tr -d ' ')" "2" "marking read does not drop state rows"

  mkdir -p "$root/findings2"
  run_bm "$root" collect "$root/findings2"
  assert_nogrep "$root/findings2/x-bookmarks.md" "the newer post" "an already-read bookmark is not re-listed"
  assert_eq "$(wc -c < "$root/findings2/x-bookmarks-manifest.txt" | tr -d ' ')" "0" "the second manifest is empty"
  rm -rf "$root"
}

test_mark_read_idempotent(){
  echo "# mark-read runs twice without corrupting state"
  local root; root=$(setup)
  run_bm "$root" collect "$root/findings"
  run_bm "$root" mark-read "$root/findings"
  local before; before=$(cat "$root/state/seen.jsonl")
  run_bm "$root" mark-read "$root/findings"
  assert_eq "$(cat "$root/state/seen.jsonl")" "$before" "a second mark-read changes nothing"
  rm -rf "$root"
}

test_mark_read_no_manifest(){
  echo "# mark-read with no manifest is a no-op, not an error"
  local root; root=$(setup)
  run_bm "$root" collect "$root/findings"
  mkdir -p "$root/empty"
  run_bm "$root" mark-read "$root/empty"
  assert_eq "$?" "0" "exits 0 with no manifest"
  assert_eq "$(grep -c '"read_on":null' "$root/state/seen.jsonl")" "2" "state is untouched"
  rm -rf "$root"
}

test_unread_survive_a_failed_fetch(){
  echo "# a fetch failure still serves bookmarks captured earlier, with a banner"
  local root; root=$(setup)
  run_bm "$root" collect "$root/findings"          # populate state, leave unread
  mkdir -p "$root/findings2"
  MOCK_CODE=401 run_bm "$root" collect "$root/findings2"
  local md="$root/findings2/x-bookmarks.md"
  assert_grep "$md" "the newer post" "previously-captured unread bookmarks are still offered"
  assert_grep "$md" "could not reach X" "the staleness is disclosed"
  assert_eq "$(wc -l < "$root/findings2/x-bookmarks-manifest.txt" | tr -d ' ')" "2" "they are still manifested for mark-read"
  rm -rf "$root"
}

test_state_not_duplicated(){
  echo "# collecting the same page twice does not duplicate state rows"
  local root; root=$(setup)
  run_bm "$root" collect "$root/findings"
  mkdir -p "$root/findings2"
  run_bm "$root" collect "$root/findings2"
  assert_eq "$(wc -l < "$root/state/seen.jsonl" | tr -d ' ')" "2" "state still holds exactly two rows"
  rm -rf "$root"
}

test_text_is_capped(){
  echo "# an overlong post is truncated so a thread cannot blow the token budget"
  local root; root=$(setup)
  local long; long=$(printf 'x%.0s' $(seq 1 3000))
  jq --arg t "$long" '.data.bookmark_timeline_v2.timeline.instructions[0].entries[0].content.itemContent.tweet_results.result.legacy.full_text = $t' \
    "$root/page.json" > "$root/page-long.json"
  MOCK_BODY="$root/page-long.json" X_MAX_TEXT=100 run_bm "$root" collect "$root/findings"
  assert_grep "$root/findings/x-bookmarks.md" '\[…\]' "the truncation marker is present"
  [ "$(wc -c < "$root/findings/x-bookmarks.md")" -lt 2000 ] \
    && ok "the emitted file stayed small" || no "the emitted file was not truncated"
  rm -rf "$root"
}

test_duplicate_ids_within_one_fetch(){
  echo "# regression: the same id twice in one fetch produces one state row, not two"
  local root; root=$(setup)
  jq -c '.data.bookmark_timeline_v2.timeline.instructions[0].entries =
          [ .data.bookmark_timeline_v2.timeline.instructions[0].entries[0],
            .data.bookmark_timeline_v2.timeline.instructions[0].entries[0],
            .data.bookmark_timeline_v2.timeline.instructions[0].entries[1] ]' \
    "$root/page.json" > "$root/page-dup.json"
  MOCK_BODY="$root/page-dup.json" run_bm "$root" collect "$root/findings"
  assert_eq "$(wc -l < "$root/state/seen.jsonl" | tr -d ' ')" "2" "the duplicate produced one row, not two"
  assert_eq "$(wc -l < "$root/findings/x-bookmarks-manifest.txt" | tr -d ' ')" "2" "and is listed once in the manifest"
  rm -rf "$root"
}

test_auth_failure_reason_is_not_empty(){
  echo "# regression: the credential-expiry reason survives the subshell that produced it"
  local root; root=$(setup)
  MOCK_CODE=401 run_bm "$root" collect "$root/findings"
  local first; first=$(head -1 "$root/findings/x-bookmarks.md")
  case "$first" in
    *"— "?*) ok "the failure header carries an actual reason" ;;
    *) no "the failure header has an empty reason (got: $first)" ;;
  esac
  assert_grep "$root/findings/x-bookmarks.md" "auth_token" "and the reason names the fix"
  rm -rf "$root"
}

test_no_jq_still_writes_the_file(){
  echo "# regression: a missing jq reports itself instead of silently writing nothing"
  local root; root=$(setup)
  mkdir -p "$root/nojq"
  local b
  for b in date mktemp rm cat mkdir grep sed sort head tail wc stat sleep find basename cut tr awk; do
    [ -x "/usr/bin/$b" ] && ln -sf "/usr/bin/$b" "$root/nojq/$b"
    [ -x "/bin/$b" ]     && ln -sf "/bin/$b"     "$root/nojq/$b"
  done
  cp "$root/bin/curl" "$root/nojq/curl"
  env -i HOME="$HOME" PATH="$root/nojq" \
      AUTODREAM_DIR="$root" AUTODREAM_CONFIG="$root/no-such-config" \
      X_CREDS_FILE="$root/creds" X_STATE_DIR="$root/state" \
      /bin/bash "$BIN" collect "$root/findings" >/dev/null 2>&1
  assert_eq "$?" "0" "exits 0 with jq missing"
  assert_file "$root/findings/x-bookmarks.md" "the output file is still written"
  assert_grep "$root/findings/x-bookmarks.md" "^# x-bookmarks: fetch failed" "it reports a failure"
  assert_grep "$root/findings/x-bookmarks.md" "jq" "and names jq as the cause"
  rm -rf "$root"
}

deny_writes(){
  chmod 555 "$1"
  ( : > "$1/.probe" ) 2>/dev/null || return 0
  rm -f "$1/.probe"; chmod 755 "$1"; return 1
}

test_state_write_failure_is_not_no_unread(){
  echo "# regression: a seen.jsonl that cannot be written is reported, not read as an empty inbox (#108)"
  local root; root=$(setup)
  deny_writes "$root/state" || { ok "skipped: this user can write to a read-only directory"; rm -rf "$root"; return; }
  run_bm "$root" collect "$root/findings"
  local rc=$?
  chmod 755 "$root/state"
  assert_eq "$rc" "0" "exits 0 so the nightly run continues"
  assert_nogrep "$root/findings/x-bookmarks.md" "no unread bookmarks" "the report does not claim an empty inbox"
  assert_grep "$root/findings/x-bookmarks.md" "^# x-bookmarks: fetch failed" "it uses the failure header L2 already handles"
  assert_grep "$root/findings/x-bookmarks.md" "seen.jsonl" "and names the state file it could not write"
  rm -rf "$root"
}

test_state_write_failure_after_failed_fetch(){
  echo "# regression: the fetch-failed branch also checks the state write (#108)"
  local root; root=$(setup)
  deny_writes "$root/state" || { ok "skipped: this user can write to a read-only directory"; rm -rf "$root"; return; }
  MOCK_CODE=500 run_bm "$root" collect "$root/findings"
  chmod 755 "$root/state"
  assert_grep "$root/findings/x-bookmarks.md" "seen.jsonl" "the state-write failure is named even when the fetch failed too"
  rm -rf "$root"
}

test_state_write_failure_keeps_earlier_unread(){
  echo "# regression: with unread bookmarks already on disk, a failed state write still shows them and names the failure (#108)"
  local fetch_code
  for fetch_code in 200 500; do
    local root; root=$(setup)
    printf '{"id":"50","author":"earlier","url":"https://x.com/earlier/status/50","text":"earlier post","links":[],"read_on":null}\n' > "$root/state/seen.jsonl"
    deny_writes "$root/state" || { ok "skipped: this user can write to a read-only directory"; rm -rf "$root"; return; }
    MOCK_CODE=$fetch_code run_bm "$root" collect "$root/findings"
    chmod 755 "$root/state"
    assert_grep "$root/findings/x-bookmarks.md" "earlier post" "fetch $fetch_code: the unread bookmark already on disk is still shown"
    assert_grep "$root/findings/x-bookmarks.md" "could not update .*seen.jsonl" "fetch $fetch_code: the banner names the state-write failure"
    rm -rf "$root"
  done
}

make_walk_shim(){ # $1=bindir
  mkdir -p "$1"
  cat > "$1/curl" <<'SH'
#!/bin/bash
out=""; prev=""; url=""; max=""
for a in "$@"; do
  [ "$prev" = "-o" ] && out="$a"
  [ "$prev" = "--max-time" ] && max="$a"
  case "$a" in https://*) url="$a" ;; esac
  prev="$a"
done
printf '%s\n' "$url" >> "$MOCK_LOG"
[ -n "${MOCK_MAXTIME_LOG:-}" ] && printf '%s %s\n' "$max" "$url" >> "$MOCK_MAXTIME_LOG"
case "$url" in
  https://x.com/i/bookmarks) [ -z "${MOCK_PAGE_DELAY:-}" ] || /bin/sleep "$MOCK_PAGE_DELAY"
    cat "$MOCK_HTML" > "$out"; printf '%s' "${MOCK_PAGE_W:-200}"; exit "${MOCK_PAGE_EXIT:-0}" ;;
  "$MOCK_CHUNK_URL")
    [ -z "${MOCK_CHUNK_DELAY:-}" ] || /bin/sleep "$MOCK_CHUNK_DELAY"
    if [ -n "${MOCK_CHUNK_BODY:-}" ]; then cat "$MOCK_CHUNK_BODY" > "$out"
    else printf 'a:1,queryId:"WALKEDQID",operationName:"Bookmarks",b:2' > "$out"; fi
    printf '200' ;;
  https://abs.twimg.com/*) [ -z "${MOCK_CHUNK_NETFAIL:-}" ] || exit 7
    [ -z "${MOCK_CHUNK_DELAY:-}" ] || /bin/sleep "$MOCK_CHUNK_DELAY"
    [ -z "${MOCK_CHUNK_EXIT:-}" ] || exit "$MOCK_CHUNK_EXIT"
    printf 'not found' > "$out"; printf '%s' "${MOCK_CHUNK_CODE:-404}" ;;
  *) printf 'not found' > "$out"; printf '404' ;;
esac
exit 0
SH
  chmod +x "$1/curl"
}

make_clock_fail_shim(){ # $1=bindir, $2=count file
  cat > "$1/perl" <<'SH'
#!/bin/bash
n=$(cat "$MOCK_PERL_COUNT" 2>/dev/null || echo 0)
n=$(( n + 1 ))
printf '%s\n' "$n" > "$MOCK_PERL_COUNT"
if [ "$n" -eq 1 ]; then exit 1; fi
exec /usr/bin/perl "$@"
SH
  chmod +x "$1/perl"
  printf '0\n' > "$2"
}

make_clock_stop_shim(){ # $1=bindir, $2=count file
  cat > "$1/perl" <<'SH'
#!/bin/bash
n=$(cat "$MOCK_PERL_COUNT" 2>/dev/null || echo 0)
n=$(( n + 1 ))
printf '%s\n' "$n" > "$MOCK_PERL_COUNT"
if [ "$n" -eq 2 ]; then exit 1; fi
exec /usr/bin/perl "$@"
SH
  chmod +x "$1/perl"
  printf '0\n' > "$2"
}

test_walk_reaches_every_suffix_variant(){
  echo "# regression: a page full of main.*.js URLs does not starve the suffix variants (#107)"
  local root; root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  local hash=0123456789abcdef i
  {
    for i in $(seq 1 30); do printf '"https://abs.twimg.com/responsive-web/client-web/main.page%s.js"\n' "$i"; done
    printf '{7:"bundle.Bookmarks"}{7:"%s"}\n' "$hash"
  } > "$root/page.html"
  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" \
  MOCK_CHUNK_URL="https://abs.twimg.com/responsive-web/client-web/bundle.Bookmarks.${hash}9.js" \
    run_bm "$root" collect "$root/findings"
  assert_eq "$(cat "$root/state/query-id" 2>/dev/null)" "WALKEDQID" "the queryId behind the last suffix variant is found"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "fresh" "and recorded as a fresh scrape"
  rm -rf "$root"
}

live_chunk_map_page(){
  printf '%s' '69734:"bundle.LoggedOutHome",69742:"bundle.Bookmarks",34778:"shared~bundle.BookmarkFolders~bundle.Bookmarks",82214:"shared~bundle.BookmarkFolders~bundle.Bookmarks~bundle.History",85606:"bundle.BookmarkFolders"}[e]||e)+"."+{4778:"0000000000000000",34778:"47babed521ca462c",69742:"42e81a56d4f49879",82214:"4b239bc2774dc1eb",85606:"c50b59a17542b379"}[e]+"a.js"'
}

test_walk_finds_the_query_in_a_renamed_bookmarks_chunk(){
  echo "# regression: X moved the Bookmarks query into shared~...~bundle.Bookmarks~bundle.History (2026-11-19)"
  local root; root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  live_chunk_map_page > "$root/page.html"
  printf '%s' 'bookmarkTweetToFolder",operationType:"mutation",metadata:{featureSwitches:[],fieldToggles:[]}}},999252(e){e.exports={queryId:"fjf5b5Lu82lYMSBRhppK2g",operationName:"Bookmarks",operationType:"query",metadata:{featureSwitches:["rweb_video_screen_enabled"],fieldToggles:[]}}}' > "$root/chunk.js"
  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" MOCK_CHUNK_BODY="$root/chunk.js" \
  MOCK_CHUNK_URL="https://abs.twimg.com/responsive-web/client-web/shared~bundle.BookmarkFolders~bundle.Bookmarks~bundle.History.4b239bc2774dc1eba.js" \
    run_bm "$root" collect "$root/findings"
  assert_eq "$(cat "$root/state/query-id" 2>/dev/null)" "fjf5b5Lu82lYMSBRhppK2g" "the queryId in the renamed chunk is found"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "fresh" "and recorded as a fresh scrape"
  assert_nogrep "$root/requests.log" "bundle.BookmarkFolders\.c50b59a17542b379" "a chunk without bundle.Bookmarks in its name is not fetched"
  rm -rf "$root"
}

walk_extracts(){ # $1=chunk body; prints the queryId the walk cached
  local root; root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  printf '{7:"bundle.Bookmarks"}{7:"0123456789abcdef"}\n' > "$root/page.html"
  printf '%s' "$1" > "$root/chunk.js"
  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" MOCK_CHUNK_BODY="$root/chunk.js" \
  MOCK_CHUNK_URL="https://abs.twimg.com/responsive-web/client-web/bundle.Bookmarks.0123456789abcdefa.js" \
    run_bm "$root" collect "$root/findings"
  cat "$root/state/query-id" 2>/dev/null
  rm -rf "$root"
}

test_extraction_ignores_key_order_and_quoting(){
  echo "# the queryId is read from the Bookmarks operation object whatever its key order or quote style"
  assert_eq "$(walk_extracts 'e.exports={queryId:"DQ1",operationName:"Bookmarks",operationType:"query"}')" "DQ1" "double quotes, queryId first"
  assert_eq "$(walk_extracts 'e.exports={operationName:"Bookmarks",operationType:"query",queryId:"REORD"}')" "REORD" "operationName first"
  local single_quoted="e.exports={queryId:'SQ1',operationName:'Bookmarks'}"
  assert_eq "$(walk_extracts "$single_quoted")" "SQ1" "single quotes"
  assert_eq "$(walk_extracts 'e.exports={queryId:`BT1`,operationName:`Bookmarks`}')" "BT1" "backticks"
  assert_eq "$(walk_extracts '{"queryId":"QK1","operationName":"Bookmarks"}')" "QK1" "quoted keys"
  assert_eq "$(walk_extracts 'e.exports={queryId:"-a_B9z",operationName:"Bookmarks"}')" "-a_B9z" "an id with - and _"
  assert_eq "$(walk_extracts 'e.exports={queryId:"NOPE",operationName:"BookmarksSearch"},x={queryId:"YES",operationName:"Bookmarks"}')" "YES" "a longer operation name is not Bookmarks"
  assert_eq "$(walk_extracts 'e.exports={queryId:"OTHER",operationName:"Likes"},x={operationName:"Bookmarks",metadata:{a:1}}')" "" "an id from a neighbouring object is never taken"
  assert_eq "$(walk_extracts 'e.exports={queryId:"NEST",metadata:{a:{b:1},c:[]},operationName:"Bookmarks"}')" "NEST" "a nested object between the two keys"
  assert_eq "$(walk_extracts 'e.exports={metadata:{a:1},queryId:"INNER",x:{operationName:"Bookmarks"}}')" "" "an operationName in a nested object does not claim its parent's id"
}

test_a_layout_change_is_not_a_network_failure(){
  echo "# a page that loads but holds no Bookmarks query reads as a layout change; a page that does not load reads as failed"
  local root; root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  printf '{7:"bundle.Bookmarks"}{7:"0123456789abcdef"}\n' > "$root/page.html"
  printf '%s' 'params:{id:`DfUl7Gk7hsgi0EYLDnmcQw`,metadata:{},name:`BookmarkTimeline`,operationKind:`query`,text:null}' > "$root/chunk.js"
  printf '{"id":"50","author":"earlier","url":"https://x.com/earlier/status/50","text":"earlier post","links":[],"read_on":null}\n' > "$root/state/seen.jsonl"
  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" MOCK_CHUNK_BODY="$root/chunk.js" \
  MOCK_CHUNK_URL="https://abs.twimg.com/responsive-web/client-web/bundle.Bookmarks.0123456789abcdefa.js" \
    run_bm "$root" collect "$root/findings"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "layout_changed" "a bundle without the query is a layout change"
  assert_grep "$root/findings/x-bookmarks.md" "earlier post" "the unread bookmark already on disk is still shown"
  assert_grep "$root/findings/x-bookmarks.md" "X changed its page layout" "the report says X changed its layout"
  assert_nogrep "$root/findings/x-bookmarks.md" "could not reach X" "and does not call it a network failure"

  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" MOCK_CHUNK_NETFAIL=1 MOCK_CHUNK_URL="https://unused.invalid/" \
    run_bm "$root" collect "$root/findings2"
  assert_eq "$(cat "$root/findings2/x-bookmarks-queryid.txt")" "failed" "bundles that could not be downloaded are a network failure"

  : > "$root/empty.html"
  MOCK_HTML="$root/empty.html" MOCK_LOG="$root/requests.log" MOCK_CHUNK_URL="https://unused.invalid/" \
    run_bm "$root" collect "$root/findings3"
  assert_eq "$(cat "$root/findings3/x-bookmarks-queryid.txt")" "failed" "a page that did not load is a network failure"

  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" MOCK_PAGE_EXIT=28 MOCK_CHUNK_URL="https://unused.invalid/" \
    run_bm "$root" collect "$root/findings6"
  assert_eq "$(cat "$root/findings6/x-bookmarks-queryid.txt")" "failed" "a page whose download did not finish is a network failure, even with a 200"

  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" MOCK_CHUNK_CODE=503 MOCK_CHUNK_URL="https://unused.invalid/" \
    run_bm "$root" collect "$root/findings4"
  assert_eq "$(cat "$root/findings4/x-bookmarks-queryid.txt")" "failed" "a CDN answering 503 is a network failure, not a layout change"

  printf '<html>Something went wrong</html>\n' > "$root/error.html"
  MOCK_HTML="$root/error.html" MOCK_LOG="$root/requests.log" MOCK_PAGE_W=503 MOCK_CHUNK_URL="https://unused.invalid/" \
    run_bm "$root" collect "$root/findings5"
  assert_eq "$(cat "$root/findings5/x-bookmarks-queryid.txt")" "failed" "an error page from x.com is a network failure, not a layout change"
  rm -rf "$root"
}

test_a_login_redirect_reads_as_expired_cookies(){
  echo "# X now answers expired cookies with a 307 to /i/jf/onboarding and no body"
  local root; root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  : > "$root/empty.html"
  MOCK_HTML="$root/empty.html" MOCK_LOG="$root/requests.log" MOCK_CHUNK_URL="https://unused.invalid/" \
  MOCK_PAGE_W='307 https://x.com/i/jf/onboarding/web?redirect_after_login=%2Fi%2Fbookmarks&mode=login' \
    run_bm "$root" collect "$root/findings"
  assert_grep "$root/findings/x-bookmarks.md" "expired or invalid" "the redirect is read as expired cookies, in the wording cookie-cadence counts"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "failed" "and the walk is recorded as failed, not as a layout change"
  rm -rf "$root"
}

test_the_walk_is_bounded_when_the_cdn_stalls(){
  echo "# the walk stops at the third bundle that does not answer, and tries every candidate while they answer"
  local root; root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  live_chunk_map_page > "$root/page.html"
  : > "$root/requests.log"
  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" MOCK_CHUNK_NETFAIL=1 MOCK_CHUNK_URL="https://unused.invalid/" \
    run_bm "$root" collect "$root/findings"
  assert_eq "$(grep -c 'abs.twimg.com' "$root/requests.log")" "3" "three stalled bundles end the walk"
  : > "$root/requests.log"
  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" MOCK_CHUNK_URL="https://unused.invalid/" \
    run_bm "$root" collect "$root/findings2"
  assert_eq "$(grep -c 'abs.twimg.com' "$root/requests.log")" "51" "a walk of misses tries all 17 suffixes of all three Bookmarks chunks"
  assert_eq "$(cat "$root/findings2/x-bookmarks-queryid.txt")" "layout_changed" "and every bundle answering is a layout change"
  rm -rf "$root"
}

test_the_walk_stops_at_its_wall_clock_budget(){
  echo "# regression: slow 404s across many chunks stop at X_QUERYID_BUDGET, as failed, not layout_changed (#279)"
  local root; root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  live_chunk_map_page > "$root/page.html"
  : > "$root/requests.log"
  : > "$root/maxtime.log"
  X_QUERYID_BUDGET=2 MOCK_CHUNK_DELAY=1 MOCK_MAXTIME_LOG="$root/maxtime.log" \
  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" MOCK_CHUNK_URL="https://unused.invalid/" \
    run_bm "$root" collect "$root/findings"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "failed" "the walk is recorded as failed, not as a layout change"
  assert_grep "$root/findings/x-bookmarks.md" "budget" "the report names the wall-clock budget"
  assert_nogrep "$root/findings/x-bookmarks.md" "X changed its page layout" "and never calls it a layout change"
  local fetched; fetched=$(grep -c 'abs.twimg.com' "$root/requests.log")
  [ "$fetched" -ge 2 ] && [ "$fetched" -le 3 ] && ok "the walk stops when the budget runs out ($fetched of 51 candidates fetched)" \
    || no "the walk fetched $fetched candidates instead of stopping at the budget"
  local over; over=$(awk 'NR > 1 && ($1 <= 0 || $1 > 2)' "$root/maxtime.log" | wc -l | tr -d ' ')
  assert_eq "$over" "0" "each chunk request is capped at the budget remaining, not the 30s default"
  local first second
  first=$(awk 'NR == 2 {print $1}' "$root/maxtime.log")
  second=$(awk 'NR == 3 {print $1}' "$root/maxtime.log")
  awk -v a="$first" -v b="$second" 'BEGIN { exit !(b < a && b <= 1.05) }' \
    && ok "the second chunk request gets a smaller timeout ($first -> $second)" \
    || no "the second chunk request did not shrink its timeout ($first -> $second)"
  assert_eq "$(awk 'NR == 1 {print $1}' "$root/maxtime.log")" "2.000" "the page request is capped at the budget too"
  rm -rf "$root"
}

test_the_walk_checks_the_budget_before_terminal_outcomes(){
  echo "# regression: a walk past its budget fails as failed, never layout_changed or fresh, even on the last response (#279)"
  local root; root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  printf '"https://abs.twimg.com/responsive-web/client-web/main.11111111.js"\n' > "$root/page.html"
  : > "$root/requests.log"
  : > "$root/maxtime.log"
  X_QUERYID_BUDGET=2 MOCK_PAGE_DELAY=1.2 MOCK_CHUNK_DELAY=1.0 MOCK_MAXTIME_LOG="$root/maxtime.log" \
  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" MOCK_CHUNK_URL="https://unused.invalid/" \
    run_bm "$root" collect "$root/findings"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "failed" "a late final 404 is failed, not layout_changed"
  assert_grep "$root/findings/x-bookmarks.md" "budget" "the report names the budget"
  assert_nogrep "$root/findings/x-bookmarks.md" "X changed its page layout" "and not a layout change"
  local chunk_max; chunk_max=$(awk 'NR == 2 {print $1}' "$root/maxtime.log")
  awk -v t="$chunk_max" 'BEGIN { exit !(t > 0 && t < 1) }' \
    && ok "the chunk request gets the sub-second remaining budget ($chunk_max)" \
    || no "the chunk request got $chunk_max instead of the remaining budget"
  rm -rf "$root"
  root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  printf '"https://abs.twimg.com/responsive-web/client-web/main.11111111.js"\n' > "$root/page.html"
  : > "$root/requests.log"
  : > "$root/maxtime.log"
  X_QUERYID_BUDGET=2 MOCK_PAGE_DELAY=1.2 MOCK_CHUNK_DELAY=1.0 MOCK_MAXTIME_LOG="$root/maxtime.log" \
  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" \
  MOCK_CHUNK_URL="https://abs.twimg.com/responsive-web/client-web/main.11111111.js" \
    run_bm "$root" collect "$root/findings"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "failed" "a late valid queryId is failed, not fresh"
  assert_grep "$root/findings/x-bookmarks.md" "budget" "the report names the budget"
  [ ! -s "$root/state/query-id" ] && ok "the late queryId is not cached" || no "the late queryId was cached"
  chunk_max=$(awk 'NR == 2 {print $1}' "$root/maxtime.log")
  awk -v t="$chunk_max" 'BEGIN { exit !(t > 0 && t < 1) }' \
    && ok "the chunk request gets the sub-second remaining budget ($chunk_max)" \
    || no "the chunk request got $chunk_max instead of the remaining budget"
  rm -rf "$root"
}

test_a_curl_timeout_on_the_sole_candidate_is_a_budget_failure(){
  echo "# regression: a curl timeout (exit 28) that spends the budget fails as failed with the budget message (#279)"
  local root; root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  printf '{7:"bundle.Bookmarks"}{7:"0123456789abcdef"}\n' > "$root/page.html"
  : > "$root/requests.log"
  X_QUERYID_BUDGET=2 MOCK_CHUNK_DELAY=2 MOCK_CHUNK_EXIT=28 \
  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" MOCK_CHUNK_URL="https://unused.invalid/" \
    run_bm "$root" collect "$root/findings"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "failed" "the timeout is recorded as failed"
  assert_grep "$root/findings/x-bookmarks.md" "budget" "the report names the budget"
  assert_nogrep "$root/findings/x-bookmarks.md" "did not download" "and not as a CDN failure"
  assert_eq "$(grep -c 'abs.twimg.com' "$root/requests.log")" "1" "the sole candidate was tried once"
  rm -rf "$root"
}

test_the_map_expansion_respects_the_budget(){
  echo "# regression: a page with many Bookmarks chunks cannot spend the whole budget in map expansion (#279)"
  local root; root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  {
    printf '{'
    local i=1
    while [ "$i" -le 2000 ]; do printf '%s:"bundle.Bookmarks~x%s",' "$((10000 + i))" "$i"; i=$(( i + 1 )); done
    printf '}{'
    i=1
    while [ "$i" -le 2000 ]; do printf '%s:"%016x",' "$((10000 + i))" "$i"; i=$(( i + 1 )); done
    printf '}\n'
  } > "$root/page.html"
  : > "$root/requests.log"
  local t0=$SECONDS
  X_QUERYID_BUDGET=1 MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" MOCK_CHUNK_URL="https://unused.invalid/" \
    run_bm "$root" collect "$root/findings"
  local elapsed=$(( SECONDS - t0 ))
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "failed" "the walk is recorded as failed"
  assert_grep "$root/findings/x-bookmarks.md" "budget" "the report names the budget"
  assert_nogrep "$root/findings/x-bookmarks.md" "X changed its page layout" "and not a layout change"
  assert_eq "$(grep -c 'abs.twimg.com' "$root/requests.log")" "0" "no chunk is fetched after the map expansion runs out of budget"
  [ "$elapsed" -lt 4 ] && ok "the map expansion stops at the budget (${elapsed}s)" || no "the map expansion ran for ${elapsed}s on a 1s budget"
  rm -rf "$root"
}

test_a_first_read_clock_failure_does_not_mix_clocks(){
  echo "# regression: a first clock read failure falls back once and keeps that clock, never mixing origins (#279)"
  local root; root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  make_clock_fail_shim "$root/bin" "$root/perl-count"
  printf '"https://abs.twimg.com/responsive-web/client-web/main.11111111.js"\n' > "$root/page.html"
  : > "$root/requests.log"
  : > "$root/maxtime.log"
  X_QUERYID_BUDGET=1 MOCK_PAGE_DELAY=0.3 MOCK_CHUNK_DELAY=0.8 MOCK_MAXTIME_LOG="$root/maxtime.log" \
  MOCK_PERL_COUNT="$root/perl-count" \
  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" MOCK_CHUNK_URL="https://unused.invalid/" \
    run_bm "$root" collect "$root/findings"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "failed" "a late 404 after the first perl read failed is failed, not layout_changed"
  assert_grep "$root/findings/x-bookmarks.md" "budget" "the report names the budget"
  assert_nogrep "$root/findings/x-bookmarks.md" "X changed its page layout" "and not a layout change"
  local chunk_max; chunk_max=$(awk 'NR == 2 {print $1}' "$root/maxtime.log")
  awk -v t="$chunk_max" 'BEGIN { exit !(t > 0 && t < 1) }' \
    && ok "the chunk request keeps the fallback clock's remaining budget ($chunk_max)" \
    || no "the chunk request got $chunk_max instead of the remaining budget"
  rm -rf "$root"
  root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  make_clock_fail_shim "$root/bin" "$root/perl-count"
  printf '"https://abs.twimg.com/responsive-web/client-web/main.11111111.js"\n' > "$root/page.html"
  : > "$root/requests.log"
  : > "$root/maxtime.log"
  X_QUERYID_BUDGET=1 MOCK_PAGE_DELAY=0.3 MOCK_CHUNK_DELAY=0.8 MOCK_MAXTIME_LOG="$root/maxtime.log" \
  MOCK_PERL_COUNT="$root/perl-count" \
  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" \
  MOCK_CHUNK_URL="https://abs.twimg.com/responsive-web/client-web/main.11111111.js" \
    run_bm "$root" collect "$root/findings"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "failed" "a late valid queryId after the first perl read failed is failed, not fresh"
  assert_grep "$root/findings/x-bookmarks.md" "budget" "the report names the budget"
  [ ! -s "$root/state/query-id" ] && ok "the late queryId is not cached" || no "the late queryId was cached"
  chunk_max=$(awk 'NR == 2 {print $1}' "$root/maxtime.log")
  awk -v t="$chunk_max" 'BEGIN { exit !(t > 0 && t < 1) }' \
    && ok "the chunk request keeps the fallback clock's remaining budget ($chunk_max)" \
    || no "the chunk request got $chunk_max instead of the remaining budget"
  rm -rf "$root"
  root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  make_clock_fail_shim "$root/bin" "$root/perl-count"
  printf '#!/bin/bash\nexit 127\n' > "$root/bin/python3"
  chmod +x "$root/bin/python3"
  printf '"https://abs.twimg.com/responsive-web/client-web/main.11111111.js"\n' > "$root/page.html"
  : > "$root/requests.log"
  : > "$root/maxtime.log"
  X_QUERYID_BUDGET=1 MOCK_PAGE_DELAY=0.3 MOCK_CHUNK_DELAY=0.9 MOCK_MAXTIME_LOG="$root/maxtime.log" \
  MOCK_PERL_COUNT="$root/perl-count" \
  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" MOCK_CHUNK_URL="https://unused.invalid/" \
    run_bm "$root" collect "$root/findings"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "failed" "a late 404 with only the date clock is failed, not layout_changed"
  assert_grep "$root/findings/x-bookmarks.md" "budget" "the report names the budget"
  assert_nogrep "$root/findings/x-bookmarks.md" "X changed its page layout" "and not a layout change"
  chunk_max=$(awk 'NR == 2 {print $1}' "$root/maxtime.log")
  if [ -n "$chunk_max" ]; then
    awk -v t="$chunk_max" 'BEGIN { exit !(t > 0 && t <= 1.0) }' \
      && ok "the chunk request keeps the date clock's remaining budget ($chunk_max)" \
      || no "the chunk request got $chunk_max instead of the remaining budget"
  else
    ok "the date clock stopped the walk before the chunk request"
  fi
  rm -rf "$root"
}

test_a_clock_failure_mid_walk_fails_closed(){
  echo "# regression: a selected clock that stops working fails closed, never layout_changed (#279)"
  local root; root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  make_clock_stop_shim "$root/bin" "$root/perl-count"
  printf '"https://abs.twimg.com/responsive-web/client-web/main.11111111.js"\n' > "$root/page.html"
  : > "$root/requests.log"
  : > "$root/maxtime.log"
  X_QUERYID_BUDGET=2 MOCK_PAGE_DELAY=0.3 MOCK_CHUNK_DELAY=0.8 MOCK_MAXTIME_LOG="$root/maxtime.log" \
  MOCK_PERL_COUNT="$root/perl-count" \
  MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" MOCK_CHUNK_URL="https://unused.invalid/" \
    run_bm "$root" collect "$root/findings"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "failed" "a clock that stops mid-walk fails closed as failed"
  assert_grep "$root/findings/x-bookmarks.md" "budget" "the report names the budget"
  assert_nogrep "$root/findings/x-bookmarks.md" "X changed its page layout" "and not a layout change"
  assert_eq "$(grep -c 'abs.twimg.com' "$root/requests.log")" "0" "no chunk is fetched after the clock stops"
  rm -rf "$root"
}

test_a_bad_queryid_budget_falls_back_to_the_default(){
  echo "# a zero or garbage X_QUERYID_BUDGET is replaced by 300 with a warning"
  local root; root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  printf '{7:"bundle.Bookmarks"}{7:"0123456789abcdef"}\n' > "$root/page.html"
  X_QUERYID_BUDGET=0 MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" \
  MOCK_CHUNK_URL="https://abs.twimg.com/responsive-web/client-web/bundle.Bookmarks.0123456789abcdefa.js" \
    run_bm "$root" collect "$root/findings"
  assert_grep "$root/out.txt" "X_QUERYID_BUDGET=0 is not a positive number; using 300" "zero falls back to the default with a warning"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "fresh" "and the walk still succeeds"
  rm -rf "$root"
  root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  printf '{7:"bundle.Bookmarks"}{7:"0123456789abcdef"}\n' > "$root/page.html"
  X_QUERYID_BUDGET=abc MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" \
  MOCK_CHUNK_URL="https://abs.twimg.com/responsive-web/client-web/bundle.Bookmarks.0123456789abcdefa.js" \
    run_bm "$root" collect "$root/findings"
  assert_grep "$root/out.txt" "X_QUERYID_BUDGET=abc is not a positive number; using 300" "garbage falls back to the default with a warning"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "fresh" "and the walk still succeeds"
  rm -rf "$root"
  root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  printf '{7:"bundle.Bookmarks"}{7:"0123456789abcdef"}\n' > "$root/page.html"
  X_QUERYID_BUDGET=18446744073709551617 MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" \
  MOCK_CHUNK_URL="https://abs.twimg.com/responsive-web/client-web/bundle.Bookmarks.0123456789abcdefa.js" \
    run_bm "$root" collect "$root/findings"
  assert_grep "$root/out.txt" "X_QUERYID_BUDGET=18446744073709551617 is not a positive number; using 300" "an out-of-range budget falls back to the default with a warning"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "fresh" "and the walk still succeeds"
  rm -rf "$root"
}

test_a_fast_walk_succeeds_under_the_budget(){
  echo "# a fast normal walk finds the queryId well inside a small budget"
  local root; root=$(setup)
  rm -f "$root/state/query-id"
  make_walk_shim "$root/bin"
  printf '{7:"bundle.Bookmarks"}{7:"0123456789abcdef"}\n' > "$root/page.html"
  X_QUERYID_BUDGET=2 MOCK_HTML="$root/page.html" MOCK_LOG="$root/requests.log" \
  MOCK_CHUNK_URL="https://abs.twimg.com/responsive-web/client-web/bundle.Bookmarks.0123456789abcdefa.js" \
    run_bm "$root" collect "$root/findings"
  assert_eq "$(cat "$root/state/query-id" 2>/dev/null)" "WALKEDQID" "the queryId is found"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "fresh" "and recorded as a fresh scrape"
  rm -rf "$root"
}

make_ab_shim(){ # $1=bindir
  mkdir -p "$1"
  cat > "$1/agent-browser" <<'SH'
#!/bin/bash
printf 'session=%s profile=%s :: %s\n' "${AGENT_BROWSER_SESSION:-}" "${AGENT_BROWSER_PROFILE:-}" "$*" >> "${AB_LOG:-/dev/null}"
while [ $# -gt 0 ]; do
  case "$1" in
    --session|--profile) shift 2 ;;
    --headed|--json) shift ;;
    *) break ;;
  esac
done
name="$1"
case "$1 ${2:-}" in
  "network har") name="har-$3" ;;
  "get url") name="get-url" ;;
esac
if [ "$name" = open ] && [ -n "${AB_STEAL_LOCK:-}" ]; then printf '%s\n' "$AB_STEAL_PID" > "$AB_STEAL_LOCK/pid"; fi
[ "${AB_HANG:-}" = "$name" ] && exec /bin/sleep 30
if [ "${AB_FAIL:-}" = "$name" ]; then echo "agent-browser: simulated $name failure" >&2; exit 1; fi
case "$name" in
  har-stop) cp "${MOCK_HAR:-/dev/null}" "$4" ;;
  get-url) printf '%s\n' "${AB_URL:-https://x.com/i/bookmarks}" ;;
esac
exit 0
SH
  chmod +x "$1/agent-browser"
}

make_curl_trap(){ # $1=bindir
  cat > "$1/curl" <<'SH'
#!/bin/bash
printf 'called\n' >> "${CURL_LOG:-/dev/null}"
exit 7
SH
  chmod +x "$1/curl"
}

make_har(){
  local out="$1"; shift
  local entries='[{"request":{"method":"GET","url":"https://x.com/i/api/graphql/ZZZ/BookmarkFolders?variables=%7B%7D"},"response":{"status":200,"content":{"text":"{\"folders\":true}"}}},{"request":{"method":"GET","url":"https://abs.twimg.com/main.js"},"response":{"status":200,"content":{"text":"x"}}}]'
  local pair status rest file cur i=0
  for pair in "$@"; do
    i=$((i + 1))
    status="${pair%%:*}"; rest="${pair#*:}"; file="${rest%%:*}"
    if [ "$rest" = "$file" ]; then
      if [ "$i" -eq 1 ]; then cur=""; else cur="CURSOR_END"; fi
    else
      cur="${rest#*:}"; [ "$cur" != "-" ] || cur=""
    fi
    entries=$(jq -c --argjson s "$status" --rawfile b "$file" --arg c "$cur" \
      '. + [{request:{method:"GET",url:("https://x.com/i/api/graphql/RANDOMQID/Bookmarks?variables=" + ((if $c == "" then {count:20,includePromotedContent:false} else {count:20,includePromotedContent:false,cursor:$c} end) | tojson | @uri) + "&features=%7B%22cursor_ui_enabled%22%3Atrue%7D")},response:{status:$s,content:{mimeType:"application/json",text:$b}}}]' <<<"$entries")
  done
  jq -n --argjson e "$entries" '{log:{version:"1.2",entries:$e}}' > "$out"
}

bsetup(){
  local root; root=$(setup)
  make_ab_shim "$root/bin"
  make_curl_trap "$root/bin"
  mkdir -p "$root/profile"
  make_har "$root/har.json" "200:$root/page.json"
  printf '%s' "$root"
}
run_br(){ # $1=root, rest = args
  local root="$1"; shift
  AUTODREAM_X_FETCH=browser X_BROWSER_PROFILE="${X_BROWSER_PROFILE:-$root/profile}" \
  X_BROWSER_TIMEOUT="${X_BROWSER_TIMEOUT:-20}" AB_LOG="$root/ab.log" CURL_LOG="$root/curl.log" \
  MOCK_HAR="${MOCK_HAR:-$root/har.json}" MOCK_BODY="${MOCK_BODY:-$root/page.json}" \
    run_bm "$root" "$@"
}
fetch_path(){ head -1 "$1/x-bookmarks-fetch.txt" 2>/dev/null; }

test_default_mode_never_touches_the_browser(){
  echo "# AUTODREAM_X_FETCH unset -> the GraphQL path, and agent-browser is never called"
  local root; root=$(bsetup)
  make_curl_shim "$root/bin"
  AB_LOG="$root/ab.log" run_bm "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "graphql" "x-bookmarks-fetch.txt names the graphql path"
  [ ! -s "$root/ab.log" ] && ok "agent-browser was not invoked" || no "agent-browser was invoked in the default mode"
  assert_grep "$root/findings/x-bookmarks.md" "the newer post" "the bookmarks came from the GraphQL fetch"
  assert_eq "$(sed -n 2p "$root/findings/x-bookmarks-fetch.txt")" "" "no browser cause is recorded"
  rm -rf "$root"
}

test_unknown_mode_is_graphql_with_a_warning(){
  echo "# an unknown AUTODREAM_X_FETCH value is read as graphql, loudly"
  local root; root=$(bsetup)
  make_curl_shim "$root/bin"
  AUTODREAM_X_FETCH=headless AB_LOG="$root/ab.log" run_bm "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "graphql" "an unknown mode runs the default path"
  assert_grep "$root/out.txt" "AUTODREAM_X_FETCH" "the output names the variable it did not understand"
  [ ! -s "$root/ab.log" ] && ok "and the browser stays untouched" || no "the browser ran for an unknown mode"
  rm -rf "$root"
}

test_browser_mode_reads_the_response_from_the_har(){
  echo "# browser mode: the Bookmarks response in the HAR becomes the bookmarks, with no curl and no credentials"
  local root; root=$(bsetup)
  X_CREDS_FILE="$root/does-not-exist" run_br "$root" collect "$root/findings"
  assert_eq "$?" "0" "exits 0"
  assert_eq "$(fetch_path "$root/findings")" "browser" "the path is recorded as browser"
  assert_grep "$root/findings/x-bookmarks.md" "@newerauthor" "the author is parsed from the browser's response"
  assert_grep "$root/findings/x-bookmarks.md" "the older post" "every bookmark in the response is present"
  assert_eq "$(wc -l < "$root/findings/x-bookmarks-manifest.txt" | tr -d ' ')" "2" "both are in the manifest"
  assert_eq "$(wc -l < "$root/state/seen.jsonl" | tr -d ' ')" "2" "and recorded in state"
  [ ! -s "$root/curl.log" ] && ok "curl was never called" || no "the browser path called curl"
  assert_eq "$(cat "$root/findings/x-bookmarks-queryid.txt")" "not_attempted" "the queryId walk is recorded as not run"
  assert_grep "$root/ab.log" "har start" "the HAR recording starts before the page opens"
  assert_grep "$root/ab.log" "x.com/i/bookmarks" "the bookmarks page is opened"
  assert_eq "$(grep -vc "^session=autodream-x profile=$root/profile :: " "$root/ab.log")" "0" "every call runs in the dedicated session and profile"
  rm -rf "$root"
}

test_browser_mode_orders_the_har_before_the_page(){
  echo "# the HAR must start recording before open, or the first Bookmarks call is missed"
  local root; root=$(bsetup)
  run_br "$root" collect "$root/findings"
  local start open
  start=$(grep -n "har start" "$root/ab.log" | head -1 | cut -d: -f1)
  open=$(grep -n " open " "$root/ab.log" | head -1 | cut -d: -f1)
  { [ -n "$start" ] && [ -n "$open" ] && [ "$start" -lt "$open" ]; } && ok "har start precedes open" || no "har start ($start) does not precede open ($open)"
  rm -rf "$root"
}

test_browser_mode_scrolls_for_more_pages(){
  echo "# X_MAX_PAGES > 1: the browser scrolls, and every Bookmarks response in the HAR is read"
  local root; root=$(bsetup)
  jq -c '.data.bookmark_timeline_v2.timeline.instructions[0].entries =
          [{"entryId":"tweet-50","content":{"itemContent":{"tweet_results":{"result":{"rest_id":"50","core":{"user_results":{"result":{"core":{"screen_name":"pagetwo"}}}},"legacy":{"full_text":"page two post","entities":{"urls":[]}}}}}}}]' \
    "$root/page.json" > "$root/page2.json"
  make_har "$root/har.json" "200:$root/page.json" "200:$root/page2.json"
  X_MAX_PAGES=2 run_br "$root" collect "$root/findings"
  assert_grep "$root/findings/x-bookmarks.md" "page two post" "the second response is read"
  assert_eq "$(grep -c ' scroll ' "$root/ab.log")" "1" "one scroll for the second page"
  rm -rf "$root"
  root=$(bsetup)
  X_MAX_PAGES=1 run_br "$root" collect "$root/findings"
  assert_eq "$(grep -c ' scroll ' "$root/ab.log")" "0" "a one-page run never scrolls"
  rm -rf "$root"
}

test_browser_mode_stops_at_a_known_bookmark(){
  echo "# a response page is not read past the first already-seen bookmark, as on the GraphQL path"
  local root; root=$(bsetup)
  jq -c '.data.bookmark_timeline_v2.timeline.instructions[0].entries =
          [{"entryId":"tweet-50","content":{"itemContent":{"tweet_results":{"result":{"rest_id":"50","core":{"user_results":{"result":{"core":{"screen_name":"pagetwo"}}}},"legacy":{"full_text":"page two post","entities":{"urls":[]}}}}}}}]' \
    "$root/page.json" > "$root/page2.json"
  make_har "$root/har.json" "200:$root/page.json" "200:$root/page2.json"
  printf '{"id":"200","author":"newerauthor","url":"https://x.com/newerauthor/status/200","text":"the newer post","links":[],"read_on":"2026-08-01"}\n' > "$root/state/seen.jsonl"
  X_MAX_PAGES=2 run_br "$root" collect "$root/findings"
  assert_nogrep "$root/findings/x-bookmarks.md" "page two post" "nothing past the known bookmark is read"
  rm -rf "$root"
}

test_browser_mode_decodes_a_base64_body(){
  echo "# a HAR body stored as base64 is decoded before parsing"
  local root; root=$(bsetup)
  jq -n --rawfile b "$root/page.json" \
    '{log:{entries:[{request:{method:"GET",url:"https://x.com/i/api/graphql/Q/Bookmarks?v=1"},response:{status:200,content:{encoding:"base64",text:($b|@base64)}}}]}}' > "$root/har.json"
  run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "browser" "a base64 response still counts as the browser path"
  assert_grep "$root/findings/x-bookmarks.md" "the newer post" "and parses"
  rm -rf "$root"
}

fallback_case(){ # $1=case name
  local name="$1" root cause_re timeout=20
  root=$(bsetup)
  make_curl_shim "$root/bin"
  local bin_override="" url="" ab_fail="" hang=""
  case "$name" in
    missing_bin)          bin_override="$root/no-such-agent-browser"; cause_re="not found" ;;
    open)                 ab_fail=open; cause_re="open" ;;
    har_stop)             ab_fail=har-stop; cause_re="HAR" ;;
    no_bookmarks_request) printf '{"log":{"entries":[]}}' > "$root/har.json"; cause_re="no Bookmarks request" ;;
    har_unparseable)      printf 'not json' > "$root/har.json"; cause_re="HAR" ;;
    login_redirect)       url="https://x.com/i/flow/login"; cause_re="logged out" ;;
    http_401)             make_har "$root/har.json" "401:$root/page.json"; cause_re="401" ;;
    hung)                 hang=open; timeout=2; cause_re="timed out" ;;
    no_profile)           rm -rf "$root/profile"; cause_re="no browser profile" ;;
  esac
  local t0=$SECONDS
  X_BROWSER_BIN="$bin_override" AB_URL="$url" AB_FAIL="$ab_fail" AB_HANG="$hang" X_BROWSER_TIMEOUT="$timeout" \
    run_br "$root" collect "$root/findings"
  local elapsed=$((SECONDS - t0))
  assert_eq "$(fetch_path "$root/findings")" "fallback_graphql" "$name: the GraphQL fallback served the bookmarks"
  assert_grep "$root/findings/x-bookmarks-fetch.txt" "$cause_re" "$name: the browser cause is recorded"
  assert_grep "$root/findings/x-bookmarks.md" "the newer post" "$name: the report still has the bookmarks"
  if [ "$name" = hung ]; then
    [ "$elapsed" -lt 15 ] && ok "hung: the watchdog cut a blocked browser call short" || no "hung: took ${elapsed}s"
  fi
  rm -rf "$root"
}

test_browser_failure_falls_back_to_graphql(){
  echo "# every browser failure falls back to the GraphQL path when credentials exist, and the cause is kept"
  local c
  for c in missing_bin open har_stop no_bookmarks_request har_unparseable login_redirect http_401 hung no_profile; do
    fallback_case "$c"
  done
}

test_browser_failure_without_credentials_reports_the_browser_cause(){
  echo "# browser fails and there is no GraphQL fallback -> a fetch-failed header naming the browser, exit 0"
  local root; root=$(bsetup)
  AB_FAIL=open X_CREDS_FILE="$root/does-not-exist" run_br "$root" collect "$root/findings"
  assert_eq "$?" "0" "exits 0"
  assert_grep "$root/findings/x-bookmarks.md" "^# x-bookmarks: fetch failed" "the failure header is written"
  assert_grep "$root/findings/x-bookmarks.md" "browser" "and it names the browser path"
  assert_eq "$(fetch_path "$root/findings")" "failed" "the path is failed"
  assert_file "$root/findings/x-bookmarks-manifest.txt" "the manifest exists"
  rm -rf "$root"
}

test_both_paths_failing_names_both(){
  echo "# browser failure then GraphQL failure -> one header carrying both reasons, earlier unread bookmarks still served"
  local root; root=$(bsetup)
  make_curl_shim "$root/bin"
  printf '{"id":"50","author":"earlier","url":"https://x.com/earlier/status/50","text":"earlier post","links":[],"read_on":null}\n' > "$root/state/seen.jsonl"
  AB_FAIL=open MOCK_CODE=401 run_br "$root" collect "$root/findings"
  assert_eq "$?" "0" "exits 0"
  assert_eq "$(fetch_path "$root/findings")" "failed" "the path is failed"
  assert_grep "$root/findings/x-bookmarks.md" "earlier post" "unread bookmarks captured earlier are still offered"
  assert_grep "$root/findings/x-bookmarks.md" "browser" "the banner names the browser failure"
  assert_grep "$root/findings/x-bookmarks.md" "credentials" "and the GraphQL one"
  rm -rf "$root"
}

test_browser_mode_is_not_configured_without_profile_or_credentials(){
  echo "# browser mode with neither a profile nor credentials is 'not configured', not a failure"
  local root; root=$(bsetup)
  rm -rf "$root/profile"
  X_CREDS_FILE="$root/does-not-exist" run_br "$root" collect "$root/findings"
  assert_eq "$?" "0" "exits 0"
  assert_grep "$root/findings/x-bookmarks.md" "not configured" "the stub says not configured"
  assert_nogrep "$root/findings/x-bookmarks.md" "fetch failed" "and not failed"
  assert_eq "$(fetch_path "$root/findings")" "not_attempted" "the path is not_attempted"
  [ ! -s "$root/ab.log" ] && ok "no browser was launched against a profile that does not exist" || no "the browser launched without a profile"
  rm -rf "$root"
}

test_browser_is_closed_on_every_outcome(){
  echo "# the dedicated browser session is closed after success and after failure"
  local root; root=$(bsetup)
  run_br "$root" collect "$root/findings"
  assert_eq "$(grep -c ' close$' "$root/ab.log")" "1" "closed exactly once after a good run (the EXIT trap does not close it again)"
  rm -rf "$root"
  root=$(bsetup)
  AB_FAIL=har-stop X_CREDS_FILE="$root/does-not-exist" run_br "$root" collect "$root/findings"
  assert_eq "$(grep -c ' close$' "$root/ab.log")" "1" "closed exactly once after a failed run"
  rm -rf "$root"
  root=$(bsetup)
  AB_FAIL=open run_br "$root" collect "$root/findings"
  assert_eq "$(grep -c ' close$' "$root/ab.log")" "1" "closed exactly once when open failed before the page loaded"
  rm -rf "$root"
  root=$(bsetup)
  AB_FAIL=close run_br "$root" collect "$root/findings"
  assert_eq "$(grep -c ' close$' "$root/ab.log")" "1" "a close that itself fails is not retried by the EXIT trap"
  assert_eq "$(fetch_path "$root/findings")" "browser" "and a failed close does not change the path that served the night"
  rm -rf "$root"
}

test_watchdog_does_not_fire_after_a_command_that_finished(){
  echo "# a command that finished in time is never reported as timed out, and does not wait out the limit"
  local root; root=$(bsetup)
  local t0=$SECONDS
  X_BROWSER_TIMEOUT=30 run_br "$root" collect "$root/findings"
  local elapsed=$((SECONDS - t0))
  assert_eq "$(fetch_path "$root/findings")" "browser" "every command was a success, so the path is browser"
  assert_nogrep "$root/findings/x-bookmarks-fetch.txt" "timed out" "and no timeout is recorded"
  [ "$elapsed" -lt 20 ] && ok "finished commands do not wait for the watchdog (${elapsed}s)" || no "the run took ${elapsed}s against a 30s limit"
  rm -rf "$root"
}

partial_har_case(){ # $1=name
  local name="$1" root cause_re
  root=$(bsetup)
  make_curl_shim "$root/bin"
  printf '{"data":{"bookmark_timeline_v2":{"timeline":{"instructions":[]}}}}' > "$root/good2.json"
  case "$name" in
    page2_429)         make_har "$root/har.json" "200:$root/page.json" "429:$root/good2.json"; cause_re="429" ;;
    page2_truncated)   printf '{"data":{"bookmark_tim' > "$root/bad2.json"
                       make_har "$root/har.json" "200:$root/page.json" "200:$root/bad2.json"; cause_re="not valid JSON" ;;
    page1_wrong_shape) printf '{"errors":[{"message":"schema changed"}]}' > "$root/bad1.json"
                       make_har "$root/har.json" "200:$root/bad1.json"; cause_re="expected shape" ;;
  esac
  X_MAX_PAGES=2 run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "fallback_graphql" "$name: a bad response among the pages falls back"
  assert_grep "$root/findings/x-bookmarks-fetch.txt" "$cause_re" "$name: the cause says why"
  rm -rf "$root"
  root=$(bsetup)
  case "$name" in
    page2_429)         make_har "$root/har.json" "200:$root/page.json" "429:$root/page.json" ;;
    page2_truncated)   printf '{"data":{"bookmark_tim' > "$root/bad2.json"
                       make_har "$root/har.json" "200:$root/page.json" "200:$root/bad2.json" ;;
    page1_wrong_shape) printf '{"errors":[{"message":"schema changed"}]}' > "$root/bad1.json"
                       make_har "$root/har.json" "200:$root/bad1.json" ;;
  esac
  X_CREDS_FILE="$root/does-not-exist" X_MAX_PAGES=2 run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "failed" "$name: with no fallback the night fails"
  assert_eq "$(wc -l < "$root/state/seen.jsonl" | tr -d ' ')" "0" "$name: nothing from the good page was recorded as seen"
  rm -rf "$root"
}

test_a_bad_response_in_the_har_is_not_a_partial_success(){
  echo "# a bad, truncated or wrong-shape Bookmarks response fails the browser path as a whole"
  local c
  for c in page2_429 page2_truncated page1_wrong_shape; do partial_har_case "$c"; done
  local root; root=$(bsetup)
  printf '{"errors":[]}' > "$root/bad.json"
  make_har "$root/har.json" "200:$root/page.json" "429:$root/bad.json"
  X_MAX_PAGES=1 run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "browser" "a bad response past the X_MAX_PAGES cap is never read, so it cannot fail the night"
  rm -rf "$root"
  root=$(bsetup)
  printf '{"data":{"bookmark_timeline_v2":{"timeline":{"instructions":[]}}}}' > "$root/empty.json"
  make_har "$root/har.json" "200:$root/empty.json"
  run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "browser" "a well-formed empty timeline is a success"
  rm -rf "$root"
}

make_page2(){ # $1=root
  jq -c '.data.bookmark_timeline_v2.timeline.instructions[0].entries =
          [{"entryId":"tweet-50","content":{"itemContent":{"tweet_results":{"result":{"rest_id":"50","core":{"user_results":{"result":{"core":{"screen_name":"pagetwo"}}}},"legacy":{"full_text":"page two post","entities":{"urls":[]}}}}}}}]' \
    "$1/page.json" > "$1/page2.json"
}

test_an_incomplete_capture_is_not_a_success(){
  echo "# a prefix of the timeline is committed only when it reaches a known bookmark, the cap or the end"
  local root; root=$(bsetup)
  make_curl_shim "$root/bin"
  X_MAX_PAGES=2 run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "fallback_graphql" "a capture that stops short of the cap falls back"
  assert_grep "$root/findings/x-bookmarks-fetch.txt" "no response to" "and the cause says the next page never loaded"
  rm -rf "$root"
  root=$(bsetup)
  X_CREDS_FILE="$root/does-not-exist" X_MAX_PAGES=2 run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "failed" "with no fallback it fails"
  assert_eq "$(wc -l < "$root/state/seen.jsonl" | tr -d ' ')" "0" "and page one was not recorded as seen"
  rm -rf "$root"
  root=$(bsetup)
  printf '{"id":"200","author":"newerauthor","url":"https://x.com/newerauthor/status/200","text":"the newer post","links":[],"read_on":"2026-08-01"}\n' > "$root/state/seen.jsonl"
  X_MAX_PAGES=2 run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "browser" "a prefix that reaches a known bookmark is complete without page two"
  rm -rf "$root"
  root=$(bsetup)
  make_page2 "$root"
  make_har "$root/har.json" "200:$root/page.json" "200:$root/page2.json"
  X_MAX_PAGES=3 run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "browser" "a timeline that ends (no bottom cursor on the last page) is complete under the cap"
  rm -rf "$root"
}

test_duplicate_responses_do_not_count_as_pages(){
  echo "# a retried or refreshed Bookmarks request is not a second page: pages follow the cursor chain"
  local root; root=$(bsetup)
  make_page2 "$root"
  make_har "$root/har.json" "200:$root/page.json" "200:$root/page.json:-" "200:$root/page2.json"
  X_MAX_PAGES=2 run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "browser" "page one twice then page two reads as two pages"
  assert_grep "$root/findings/x-bookmarks.md" "page two post" "page two is read, not cut off by the duplicate"
  rm -rf "$root"
  root=$(bsetup)
  printf '{"data":{"error":true}}' > "$root/bad.json"
  make_har "$root/har.json" "200:$root/bad.json" "200:$root/page.json:-"
  run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "browser" "a bad first response followed by a good retry of the same request is read"
  rm -rf "$root"
}

test_the_cursor_is_matched_as_a_value_not_a_substring(){
  echo "# the next page is the request whose variables carry the cursor, never one that merely contains its text"
  local root; root=$(bsetup)
  make_curl_shim "$root/bin"
  jq '(.. | objects | select(.cursorType? == "Bottom") | .value) = "20"' "$root/page.json" > "$root/page-c20.json"
  make_har "$root/har.json" "200:$root/page-c20.json"
  X_MAX_PAGES=2 run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "fallback_graphql" "page one is not taken for its own next page"
  assert_grep "$root/findings/x-bookmarks-fetch.txt" "no response to" "and the cause says the next page never loaded"
  rm -rf "$root"
  root=$(bsetup)
  jq '(.. | objects | select(.cursorType? == "Bottom") | .value) = "20"' "$root/page.json" > "$root/page-c20.json"
  make_page2 "$root"
  make_har "$root/har.json" "200:$root/page-c20.json" "200:$root/page2.json:20"
  X_MAX_PAGES=2 run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "browser" "the real page two, whose request carries cursor 20, is found"
  assert_grep "$root/findings/x-bookmarks.md" "page two post" "and read"
  rm -rf "$root"
  root=$(bsetup)
  make_curl_shim "$root/bin"
  jq '.data.bookmark_timeline_v2.timeline.instructions[0].entries += [{"entryId":5,"content":{"entryType":"TimelineTimelineItem"}}]' "$root/page.json" > "$root/page-num.json"
  make_har "$root/har.json" "200:$root/page-num.json"
  X_MAX_PAGES=2 run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "fallback_graphql" "a numeric entryId does not turn a cursor into 'end of timeline'"
  rm -rf "$root"
}

test_x_max_pages_must_be_a_positive_number(){
  echo "# a garbage X_MAX_PAGES is replaced, not read as 'the cap is already reached'"
  local root; root=$(bsetup)
  make_curl_shim "$root/bin"
  X_MAX_PAGES=abc run_br "$root" collect "$root/findings"
  assert_grep "$root/out.txt" "X_MAX_PAGES" "the output names the bad value"
  assert_eq "$(fetch_path "$root/findings")" "fallback_graphql" "the default cap of 3 applies, so a one-page capture with a cursor is incomplete"
  rm -rf "$root"
  root=$(setup)
  X_MAX_PAGES=0 run_bm "$root" collect "$root/findings"
  assert_grep "$root/findings/x-bookmarks.md" "the newer post" "the GraphQL path reads pages with a replaced cap too"
  rm -rf "$root"
}

test_unlock_only_removes_the_lock_it_holds(){
  echo "# a lock another run now owns is left alone at the end of this one"
  local root; root=$(bsetup)
  mkdir -p "$root/other"; : > "$root/other/marker"
  AB_STEAL_LOCK="$root/locks/x-browser.lock" AB_STEAL_PID="$$" run_br "$root" collect "$root/findings"
  assert_eq "$(cat "$root/locks/x-browser.lock/pid" 2>/dev/null)" "$$" "the lock now owned by another pid survives this run's cleanup"
  rm -rf "$root"
}

test_a_parse_error_is_not_an_empty_page(){
  echo "# a response jq cannot parse fails the fetch instead of ending the paging as complete"
  local root; root=$(bsetup)
  printf '{"data":{"bookmark_timeline_v2":{"timeline":{"instructions":[{"entries":7}]}}}}' > "$root/weird.json"
  make_har "$root/har.json" "200:$root/weird.json"
  X_CREDS_FILE="$root/does-not-exist" run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "failed" "the browser path fails on an unparseable timeline"
  assert_grep "$root/findings/x-bookmarks-fetch.txt" "could not parse" "and says it could not parse it"
  rm -rf "$root"
  root=$(setup)
  printf '{"data":{"bookmark_timeline_v2":{"timeline":{"instructions":[{"entries":7}]}}}}' > "$root/weird.json"
  MOCK_BODY="$root/weird.json" run_bm "$root" collect "$root/findings"
  assert_grep "$root/findings/x-bookmarks.md" "^# x-bookmarks: fetch failed" "the GraphQL path reports it as a failure too"
  assert_nogrep "$root/findings/x-bookmarks.md" "no unread bookmarks" "and never as an empty inbox"
  rm -rf "$root"
  root=$(bsetup)
  jq '.log.entries += [{"request":{"method":"GET","url":5},"response":{"status":200,"content":{"text":"x"}}}]' "$root/har.json" > "$root/har2.json"
  MOCK_HAR="$root/har2.json" run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "browser" "a HAR entry with a non-string url is skipped, not fatal"
  rm -rf "$root"
}

test_a_failed_graphql_page_leaves_no_partial_state(){
  echo "# a later page that fails does not leave the earlier pages recorded as seen (the next night would stop at them)"
  local root; root=$(setup)
  cat > "$root/bin/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
n=$(cat "$MOCK_COUNT" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$MOCK_COUNT"
if [ "$n" -eq 1 ]; then cat "$MOCK_BODY" > "$out"; printf '200'; else printf '{}' > "$out"; printf '429'; fi
exit 0
SH
  chmod +x "$root/bin/curl"
  MOCK_COUNT="$root/count" X_MAX_PAGES=2 run_bm "$root" collect "$root/findings"
  assert_grep "$root/findings/x-bookmarks.md" "^# x-bookmarks: fetch failed" "the failure is reported"
  assert_eq "$(wc -l < "$root/state/seen.jsonl" | tr -d ' ')" "0" "page one was not recorded as seen"
  rm -rf "$root"
}

test_two_runs_do_not_share_the_browser(){
  echo "# a second run waits for the browser lock, and falls back rather than closing the first run's session"
  local root; root=$(bsetup)
  make_curl_shim "$root/bin"
  mkdir -p "$root/locks/x-browser.lock"; printf '%s\n' "$$" > "$root/locks/x-browser.lock/pid"
  X_BROWSER_LOCK_WAIT=1 run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "fallback_graphql" "a live holder makes the run fall back"
  assert_grep "$root/findings/x-bookmarks-fetch.txt" "another" "and the cause names the other run"
  [ ! -s "$root/ab.log" ] && ok "the held browser was not touched" || no "the browser ran while the lock was held"
  [ -d "$root/locks/x-browser.lock" ] && ok "the other run's lock is left alone" || no "the lock of a live holder was removed"
  rm -rf "$root"
  root=$(bsetup)
  ( exit 0 ) & local dead=$!; wait "$dead"
  mkdir -p "$root/locks/x-browser.lock"; printf '%s\n' "$dead" > "$root/locks/x-browser.lock/pid"
  X_BROWSER_LOCK_WAIT=1 run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "browser" "a dead holder's lock is reclaimed"
  [ ! -d "$root/locks/x-browser.lock" ] && ok "and the lock is released at the end" || no "the lock outlived the run"
  rm -rf "$root"
}

test_a_terminated_collector_closes_the_browser(){
  echo "# SIGTERM runs the cleanup: the session is closed and the lock released"
  local root; root=$(bsetup)
  PATH="$root/bin:$PATH" AUTODREAM_DIR="$root" AUTODREAM_CONFIG="$root/no-such-config" \
    X_CREDS_FILE="$root/does-not-exist" X_STATE_DIR="$root/state" X_MAX_PAGES=1 \
    AUTODREAM_X_FETCH=browser X_BROWSER_PROFILE="$root/profile" X_BROWSER_TIMEOUT=30 \
    AB_LOG="$root/ab.log" AB_HANG=open MOCK_HAR="$root/har.json" \
    bash "$BIN" collect "$root/findings" > "$root/out.txt" 2>&1 &
  local pid=$! i=0
  while [ "$i" -lt 50 ] && ! grep -q ' open ' "$root/ab.log" 2>/dev/null; do /bin/sleep 0.2; i=$((i + 1)); done
  assert_grep "$root/ab.log" ' open ' "the collector was inside the hung open when it was terminated"
  kill -TERM "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  assert_eq "$?" "143" "the collector exits 143 on TERM"
  assert_grep "$root/ab.log" ' close$' "the browser session was closed"
  [ ! -d "$root/locks/x-browser.lock" ] && ok "and the browser lock was released" || no "the lock survived a TERM"
  rm -rf "$root"
}

test_a_failed_close_is_reported(){
  echo "# a browser that will not close is named in the fetch record, not discarded"
  local root; root=$(bsetup)
  AB_FAIL=close run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "browser" "the bookmarks it captured still count"
  assert_grep "$root/findings/x-bookmarks-fetch.txt" "did not close cleanly" "and the cause line names the unclean close"
  assert_grep "$root/findings/x-bookmarks-fetch.txt" "close" "but the record says the close failed"
  rm -rf "$root"
}

test_credentials_are_read_only_when_the_fallback_runs(){
  echo "# a good browser run never sources x-credentials, and a failed one does"
  local root; root=$(bsetup)
  make_curl_shim "$root/bin"
  printf 'touch "%s/creds-were-read"\nX_AUTH_TOKEN=a\nX_CT0=b\n' "$root" > "$root/creds"; chmod 600 "$root/creds"
  run_br "$root" collect "$root/findings"
  assert_eq "$(fetch_path "$root/findings")" "browser" "the browser served the night"
  [ ! -e "$root/creds-were-read" ] && ok "the credentials file was not sourced" || no "the credentials file was sourced although the browser worked"
  AB_FAIL=open run_br "$root" collect "$root/findings2"
  assert_eq "$(fetch_path "$root/findings2")" "fallback_graphql" "a browser failure falls back"
  [ -e "$root/creds-were-read" ] && ok "and then the credentials are read" || no "the fallback never read the credentials"
  rm -rf "$root"
}

test_no_credential_reaches_the_browser_argv(){
  echo "# credentials never go in argv: the browser path does not carry the cookie values anywhere"
  local root; root=$(bsetup)
  printf 'X_AUTH_TOKEN=SECRETAUTHTOKEN\nX_CT0=SECRETCT0VALUE\n' > "$root/creds"; chmod 600 "$root/creds"
  make_curl_shim "$root/bin"
  AB_FAIL=open run_br "$root" collect "$root/findings"
  assert_nogrep "$root/ab.log" "SECRET" "no cookie value in any agent-browser call, fallback included"
  assert_nogrep "$root/findings/x-bookmarks-fetch.txt" "SECRET" "none in the recorded cause"
  rm -rf "$root"
}

test_browser_login_opens_a_headed_profile(){
  echo "# browser-login opens the dedicated profile headed, on the login page, and touches no credentials"
  local root; root=$(bsetup)
  rm -rf "$root/profile"
  AB_LOG="$root/ab.log" X_BROWSER_PROFILE="$root/profile" run_bm "$root" browser-login
  assert_eq "$?" "0" "exits 0"
  assert_grep "$root/ab.log" "[-][-]headed" "the window is shown"
  assert_grep "$root/ab.log" "[-][-]profile $root/profile" "the dedicated profile is used"
  assert_grep "$root/ab.log" "[-][-]session autodream-x-login " "in a session of its own, so a nightly run never closes the window being logged in to"
  assert_grep "$root/out.txt" "[-][-]session autodream-x-login close" "and the output names that session in the close command"
  assert_grep "$root/ab.log" "x.com" "it opens x.com"
  assert_grep "$root/out.txt" "close" "the output says how to finish"
  rm -rf "$root"
}

test_status_names_the_fetch_mode(){
  echo "# status says which fetch mode and browser profile are configured"
  local root; root=$(bsetup)
  run_br "$root" status
  assert_grep "$root/out.txt" "fetch mode" "the mode is printed"
  assert_grep "$root/out.txt" "browser" "browser mode is named"
  assert_grep "$root/out.txt" "$root/profile" "the profile path is shown"
  rm -rf "$root"
}

echo "x-bookmarks.sh tests"
test_pages_are_paced_and_the_last_one_is_not_waited_on
test_not_configured
test_auth_failure
test_stale_queryid_clears_cache
test_queryid_source_is_recorded
test_parse_and_emit
test_newest_first
test_mark_read_then_not_relisted
test_mark_read_idempotent
test_mark_read_no_manifest
test_unread_survive_a_failed_fetch
test_state_not_duplicated
test_text_is_capped
test_duplicate_ids_within_one_fetch
test_auth_failure_reason_is_not_empty
test_no_jq_still_writes_the_file
test_state_write_failure_is_not_no_unread
test_state_write_failure_after_failed_fetch
test_state_write_failure_keeps_earlier_unread
test_walk_reaches_every_suffix_variant
test_walk_finds_the_query_in_a_renamed_bookmarks_chunk
test_extraction_ignores_key_order_and_quoting
test_a_layout_change_is_not_a_network_failure
test_a_login_redirect_reads_as_expired_cookies
test_the_walk_is_bounded_when_the_cdn_stalls
test_the_walk_stops_at_its_wall_clock_budget
test_the_walk_checks_the_budget_before_terminal_outcomes
test_a_curl_timeout_on_the_sole_candidate_is_a_budget_failure
test_the_map_expansion_respects_the_budget
test_a_first_read_clock_failure_does_not_mix_clocks
test_a_clock_failure_mid_walk_fails_closed
test_a_bad_queryid_budget_falls_back_to_the_default
test_a_fast_walk_succeeds_under_the_budget
test_default_mode_never_touches_the_browser
test_unknown_mode_is_graphql_with_a_warning
test_browser_mode_reads_the_response_from_the_har
test_browser_mode_orders_the_har_before_the_page
test_browser_mode_scrolls_for_more_pages
test_browser_mode_stops_at_a_known_bookmark
test_browser_mode_decodes_a_base64_body
test_browser_failure_falls_back_to_graphql
test_browser_failure_without_credentials_reports_the_browser_cause
test_both_paths_failing_names_both
test_browser_mode_is_not_configured_without_profile_or_credentials
test_browser_is_closed_on_every_outcome
test_watchdog_does_not_fire_after_a_command_that_finished
test_a_bad_response_in_the_har_is_not_a_partial_success
test_an_incomplete_capture_is_not_a_success
test_duplicate_responses_do_not_count_as_pages
test_the_cursor_is_matched_as_a_value_not_a_substring
test_x_max_pages_must_be_a_positive_number
test_unlock_only_removes_the_lock_it_holds
test_a_parse_error_is_not_an_empty_page
test_a_failed_graphql_page_leaves_no_partial_state
test_two_runs_do_not_share_the_browser
test_a_terminated_collector_closes_the_browser
test_a_failed_close_is_reported
test_credentials_are_read_only_when_the_fallback_runs
test_no_credential_reaches_the_browser_argv
test_browser_login_opens_a_headed_profile
test_status_names_the_fetch_mode

echo
echo "----------------------------------------"
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
