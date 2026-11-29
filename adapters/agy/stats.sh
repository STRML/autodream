#!/bin/bash
set -u

ADIR=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)
_pp="$(cd -P "$ADIR/../../bin" && pwd)/portable.sh"
# shellcheck source=/dev/null
. "$_pp"

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <transcript.jsonl> <out.stats.json>" >&2
  exit 2
fi

transcript="$1"
output="$2"

[ -r "$transcript" ] || {
  echo "agy stats: transcript is not readable: $transcript" >&2
  exit 1
}

bytes=$(wc -c < "$transcript" | tr -d ' ')
mtime=$(pstat_mtime "$transcript") || {
  echo "agy stats: could not read transcript mtime: $transcript" >&2
  exit 1
}

is_sidechain=$(python3 -I "$ADIR/project.py" --is-sidechain "$transcript" 2>/dev/null || printf 'false')
[ "$is_sidechain" = "true" ] || is_sidechain=false

mkdir -p "$(dirname "$output")" || exit 1

jq -R -s \
  --argjson transcript_bytes "${bytes:-0}" \
  --argjson transcript_mtime "${mtime:-0}" \
  --argjson is_sidechain "$is_sidechain" \
  '
  def parse_iso:
    select(type == "string")
    | try (sub("(\\.[0-9]+)?(Z|\\+00:00)$"; "Z") | fromdateiso8601) catch empty;
  def unquote_path:
    select(type == "string")
    | if (startswith("\"") and endswith("\"")) then (try fromjson catch .[1:-1]) else . end;
  def tc_path:
    (.args // .arguments // {})
    | select(type == "object")
    | (.Path // .path // .file_path // null)
    | unquote_path;
  def skill_md_name:
    select(test("^(https?://|www\\.)"; "i") | not)
    | (try capture("(?:^|/)(?<name>[^/*?]+)/SKILL\\.md$") catch empty)
    | .name;
  def is_human_turn:
    (.type == "USER_INPUT" or .source == "USER_EXPLICIT");
  def is_model_turn:
    (.type == "PLANNER_RESPONSE" or (.source == "MODEL" and .type != "GENERIC"));
  [
    split("\n")[]
    | fromjson?
    | select(type == "object")
  ] as $lines
  | [ $lines[] | select(is_human_turn) ] as $user_turns
  | (
      [
        $user_turns[]
        | (.created_at // .timestamp)
        | parse_iso
      ] | sort
    ) as $user_turn_timestamps
  | [
      $lines[]
      | select(is_human_turn or is_model_turn)
    ] as $turns
  | [
      $lines[]
      | select((.tool_calls | type) == "array")
      | .tool_calls[]
      | select(type == "object")
    ] as $tool_uses
  | [
      $lines[]
      | .model
      | select(type == "string" and length > 0 and . != "<synthetic>")
    ] as $models
  | [
      $lines[]
      | (.created_at // .timestamp)
      | parse_iso
    ] as $timestamps
  | [
      $tool_uses[]
      | select(.name == "write_file" or .name == "edit_file")
      | tc_path as $p
      | ($p | skill_md_name) as $n
      | {name: $n, path: $p}
    ] as $authored
  | ($authored | map({key: .path, value: true}) | from_entries) as $authored_paths
  | ($authored | map({key: .name, value: true}) | from_entries) as $authored_names
  | [
      $tool_uses[]
      | select(.name == "read_file")
      | tc_path as $p
      | ($p | skill_md_name) as $n
      | select(
          $authored_paths[$p] != true
          and ((($p | startswith("/")) | not) and ($authored_names[$n] == true) | not)
        )
      | $n
    ] as $skills_invoked
  | ($authored | map(.name)) as $skills_authored
  | {
      user_message_count: ($user_turns | length),
      turn_count: ($turns | length),
      tool_call_count: ($tool_uses | length),
      tools_used: (
        $tool_uses
        | map(.name)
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
      isSidechain: $is_sidechain,
      user_turn_timestamps: $user_turn_timestamps
    }
  ' "$transcript" > "$output"
