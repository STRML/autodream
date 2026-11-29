#!/bin/bash
set -u

_pp="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/../../bin" && pwd)/portable.sh"
# shellcheck source=/dev/null
. "$_pp"

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <transcript.jsonl> <out.stats.json>" >&2
  exit 2
fi

transcript="$1"
output="$2"

[ -r "$transcript" ] || {
  echo "codex stats: transcript is not readable: $transcript" >&2
  exit 1
}

bytes=$(wc -c < "$transcript" | tr -d ' ')
mtime=$(pstat_mtime "$transcript") || {
  echo "codex stats: could not read transcript mtime: $transcript" >&2
  exit 1
}

mkdir -p "$(dirname "$output")" || exit 1

jq -R -s \
  --argjson transcript_bytes "${bytes:-0}" \
  --argjson transcript_mtime "${mtime:-0}" \
  '
  def msg_text:
    if (.payload.content | type) == "string" then .payload.content
    elif (.payload.content | type) == "array" then
      ([.payload.content[]? | if type == "string" then . elif type == "object" and (.text? | type) == "string" then .text else empty end] | join("\n"))
    else "" end;
  def is_boilerplate:
    test("^\\s*(<permissions|<environment_context>|# AGENTS\\.md|<INSTRUCTIONS>|<collaboration_mode>|<turn_aborted([ />]|$))");
  def parse_ts:
    select(type == "string")
    | try (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch empty;
  def tool_text:
    (.payload.arguments? // .payload.input? // "") as $raw
    | if ($raw | type) == "string" then $raw
      elif (.payload.action? | type) == "object" then (.payload.action | tostring)
      elif ($raw | type) == "object" then ($raw | tostring)
      else "" end;
  [
    split("\n")[]
    | fromjson?
    | select(type == "object")
  ] as $lines
  | [
      $lines[]
      | select(.type == "response_item" and .payload.type? == "message" and .payload.role? == "user")
      | select((msg_text | length) > 0 and (msg_text | is_boilerplate | not))
    ] as $resp_user_turns
  | [
      $lines[]
      | select(.type == "event_msg" and .payload.type? == "user_message")
      | select(((.payload.message? // .payload.text? // "") | type) == "string" and ((.payload.message? // .payload.text? // "") | length) > 0)
    ] as $event_user_turns
  | (if ($resp_user_turns | length) > 0 then $resp_user_turns else $event_user_turns end) as $user_turns
  | ([$user_turns[] | .timestamp | parse_ts] | sort) as $user_turn_timestamps
  | [
      $lines[]
      | select(.type == "response_item" and .payload.type? == "message" and .payload.role? == "assistant")
    ] as $assistant_turns
  | [
      $lines[]
      | select(.type == "response_item" and (.payload.type? | IN("function_call", "custom_tool_call", "local_shell_call")))
    ] as $tool_calls
  | [
      $lines[]
      | select(.type == "turn_context")
      | .payload.model?
      | select(type == "string" and length > 0 and . != "<synthetic>")
    ] as $models
  | [$lines[] | select(has("timestamp")) | .timestamp | parse_ts] as $timestamps
  | [
      $tool_calls[]
      | (.payload.name? // "local_shell") as $tname
      | if $tname == "apply_patch" then
          (tool_text | scan("\\*\\*\\* (?:Add|Update|Delete) File: (?:[^\\n]*/)?([^/\\s]+)/SKILL\\.md") | .[0])
        elif ($tname | IN("write_file", "edit_file", "Write", "Edit", "MultiEdit")) then
          ((try (.payload.arguments | fromjson) catch .payload.arguments) | if type == "object" then (.file_path? // .path? // "") else "" end | select(type == "string") | (try (capture("(?:^|/)(?<name>[^/]+)/SKILL\\.md$") | .name) catch empty))
        else empty end
    ] as $skills_authored
  | ($skills_authored | map({key: ., value: true}) | from_entries) as $authored_names
  | [
      $tool_calls[]
      | (.payload.name? // "local_shell") as $tname
      | select(($tname | IN("apply_patch", "write_file", "edit_file", "Write", "Edit", "MultiEdit")) | not)
      | tool_text
      | gsub("https?://[^\\s\"'\'']+"; "")
      | scan("([^/\\s\"'\''*?:\\\\]+)/SKILL\\.md")
      | .[0]
      | select($authored_names[.] != true)
    ] as $skills_invoked
  | {
      user_message_count: ($user_turns | length),
      turn_count: (($user_turns | length) + ($assistant_turns | length)),
      tool_call_count: ($tool_calls | length),
      tools_used: (
        $tool_calls
        | map(.payload.name? // "local_shell")
        | map(select(type == "string" and length > 0))
        | unique
        | sort
      ),
      models_used: ($models | unique | sort),
      duration_minutes: (
        if ($timestamps | length) < 2 then 0
        else (((($timestamps | max) - ($timestamps | min)) / 60) * 10 | round) / 10
        end
      ),
      skills_invoked: ($skills_invoked | unique | sort),
      skills_invoked_count: ($skills_invoked | length),
      skills_invoked_counts: ($skills_invoked | group_by(.) | map({key: .[0], value: length}) | from_entries),
      skills_authored: ($skills_authored | unique | sort),
      transcript_bytes: $transcript_bytes,
      transcript_mtime: $transcript_mtime,
      isSidechain: (
        any($lines[]?;
          (.isSidechain == true)
          or (.type == "session_meta" and (.payload.source? | type) == "object" and (.payload.source | has("subagent")))
        )
      ),
      user_turn_timestamps: $user_turn_timestamps
    }
  ' "$transcript" > "$output"
