#!/usr/bin/env bash
# Decide which child sessions /archive-finished may close.
#
# Input (stdin or --input <file>): a JSON array of candidate facts, one object
# per linked session, gathered by the skill:
#   {
#     "session_id": "local_...",        # required
#     "title": "...",
#     "kind": "one_off" | "standing" | "conductor" | "owner_opened" | "not_child",
#     "report_done": true | false | null,
#     "prs": [{"repo": "owner/name", "number": 12, "state": "MERGED"|"CLOSED"|"OPEN"|null}],
#     "open_ask": true | false | null,
#     "running": true | false | null,
#     "owner_typing": true | false | null,
#     "working_children": 0             # whole number >= 0
#   }
# A null or missing fact means it could not be checked; the session is skipped.
#
# Output (stdout): a JSON array, one object per candidate, input order kept:
#   {"session_id": "...", "title": "...", "decision": "close" | "skip",
#    "reasons": ["..."]}
# reasons is empty for "close". Exit 0 on success, 2 on bad input.
set -euo pipefail

input=""
while [ $# -gt 0 ]; do
  case "$1" in
    --input) input="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "classify.sh: unknown argument: $1" >&2; exit 2 ;;
  esac
done

command -v jq >/dev/null 2>&1 || { echo "classify.sh: jq is required" >&2; exit 2; }

if [ -n "$input" ]; then
  [ -f "$input" ] || { echo "classify.sh: input file not found: $input" >&2; exit 2; }
  data="$(cat "$input")"
else
  data="$(cat)"
fi

printf '%s' "$data" | jq -e 'type == "array"' >/dev/null 2>&1 \
  || { echo "classify.sh: input must be a JSON array" >&2; exit 2; }
printf '%s' "$data" | jq -e 'all(.[]; type == "object" and ((.session_id // "") | type == "string" and test("\\S")))' >/dev/null \
  || { echo "classify.sh: every candidate needs a session_id" >&2; exit 2; }
printf '%s' "$data" | jq -e '(map(.session_id) | length) == (map(.session_id) | unique | length)' >/dev/null \
  || { echo "classify.sh: session_id values must be unique" >&2; exit 2; }

printf '%s' "$data" | jq '
  def kind_reason:
    if .kind == "one_off" then empty
    elif .kind == "standing" then "standing lane"
    elif .kind == "conductor" then "conductor session"
    elif .kind == "owner_opened" then "opened by the owner"
    elif .kind == "not_child" then "not started by this session"
    else "could not tell what kind of session it is" end;

  # $bad is the value that blocks closing; null or missing means unchecked.
  def fact($key; $bad; $bad_reason; $unknown_reason):
    if (has($key) | not) or .[$key] == null then $unknown_reason
    elif .[$key] == $bad then $bad_reason
    elif (.[$key] | type) != "boolean" then $unknown_reason
    else empty end;

  def pr_reasons:
    if (has("prs") | not) or (.prs | type) != "array" then "could not list its PRs"
    else .prs[]
      | if type != "object" then "a PR entry is not readable" else
        ((.repo // "") | tostring) as $r
      | ((.number // "") | tostring) as $n
      | if ($r | test("^[^/ ]+/[^/ ]+$") | not) or ($n | test("^[0-9]+$") | not)
          then "a PR has no repo or number"
        elif .state == "MERGED" or .state == "CLOSED" then empty
        elif .state == "OPEN" then "PR \($r)#\($n) is still open"
        else "could not check PR \($r)#\($n)" end
      end
    end;

  def children_reason:
    .working_children as $w
    | if ($w | type) != "number" or $w < 0 or ($w | floor) != $w
        then "could not count its working child sessions"
      elif $w > 0 then "it has child sessions still working"
      else empty end;

  map(
    . as $c
    | [ ($c | kind_reason),
        ($c | fact("report_done"; false; "its report does not say done"; "could not read its report")),
        ($c | pr_reasons),
        ($c | fact("open_ask"; true; "it has an open ask"; "could not check for open asks")),
        ($c | fact("running"; true; "it is running a turn"; "could not tell whether it is running")),
        ($c | fact("owner_typing"; true; "the owner is active in it"; "could not tell whether the owner is active in it")),
        ($c | children_reason)
      ] as $reasons
    | {session_id: $c.session_id,
       title: ($c.title // ""),
       decision: (if ($reasons | length) == 0 then "close" else "skip" end),
       reasons: $reasons}
  )
'
