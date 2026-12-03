#!/usr/bin/env bash
# super-conductor-merge-gate standing order: a company-scoped
# companies/<slug>/settings/merge-standing-order.yaml lets a clean review
# marker plus green checks on the exact head stand in for the go row.
#   - standing order + clean marker + green checks on that head: allowed;
#   - no standing order (no company, no file, disabled, repo not matched):
#     the go row is still required;
#   - dirty marker (critical > 0, verdict not clean), missing marker, marker
#     for another sha, red or pending checks, empty rollup, another head on
#     GitHub, or a gh failure: refused;
#   - GitHub's mergeStateStatus must be CLEAN (a required check that has not
#     reported is not green);
#   - the marker must name a reviewer_session other than the merging session;
#   - enabled must be the bare boolean true;
#   - rows are latest-wins: hold then go passes, go then hold refuses, with
#     and without a standing order, and a hold in a merge-batch row counts;
#   - holds bind in any ref form (capitalised, no sha, PR URL, batch) and on
#     any head; merge states UNSTABLE, BEHIND, UNKNOWN and null rollups refuse;
#   - a slow gh refuses inside the gate's budget; one merge per command.
# gh is a stub script (HQ_MERGE_GATE_GH); nothing reaches the network.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
MG="$ROOT/core/scripts/super-conductor-merge-gate.mjs"
DQ="$ROOT/core/scripts/super-conductor-decisions.mjs"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail=0
check() { if [[ "$2" -ne 0 ]]; then echo "FAIL: $1" >&2; fail=1; fi; }
export SC_STANDING_FILE="$tmp/standing.json"

R="$tmp/root"
mkdir -p "$R/workspace/lanes-links/by-session" "$R/workspace/reports/conduct" "$R/workspace/merge-reviews"
mkdir -p "$R/workspace/sessions/sid-co" "$R/workspace/sessions/sid-other" "$R/workspace/sessions/sid-str" "$R/companies/acme/settings" "$R/companies/beta/settings" "$R/companies/gamma/settings"
for s in sid-co sid-other sid-noco sid-str; do printf 'child cl-sc lane\n' >"$R/workspace/lanes-links/by-session/$s"; done
printf 'company_slug: acme\n' >"$R/workspace/sessions/sid-co/meta.yaml"
printf 'company_slug: "beta"\n' >"$R/workspace/sessions/sid-other/meta.yaml"
printf 'enabled: true\nrepos: ["acme/*"]\naliases:\n  web: acme/app\n' >"$R/companies/acme/settings/merge-standing-order.yaml"
printf 'enabled: false\nrepos:\n  - beta/*\n' >"$R/companies/beta/settings/merge-standing-order.yaml"
printf 'company_slug: gamma\n' >"$R/workspace/sessions/sid-str/meta.yaml"
printf 'enabled: "true"\nrepos: ["gamma/*"]\n' >"$R/companies/gamma/settings/merge-standing-order.yaml"
Q="$R/workspace/reports/conduct/cl-sc-decisions.jsonl"
: >"$Q"
SHA=0123456789abcdef0123456789abcdef01234567
OTHER=fedcba9876543210fedcba9876543210fedcba98

# gh stub: prints $tmp/gh.json, or fails when $tmp/gh.fail exists.
cat >"$tmp/gh" <<EOF
#!/usr/bin/env bash
[[ -f "$tmp/gh.fail" ]] && exit 1
[[ -f "$tmp/gh.sleep" ]] && sleep "\$(cat "$tmp/gh.sleep")"
cat "$tmp/gh.json"
EOF
chmod +x "$tmp/gh"
export HQ_MERGE_GATE_GH="$tmp/gh"
gh_says() { printf '%s\n' "$1" >"$tmp/gh.json"; }
GREEN='{"headRefOid":"'$SHA'","mergeStateStatus":"CLEAN","statusCheckRollup":[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"SUCCESS"},{"__typename":"StatusContext","context":"ci","state":"SUCCESS"}]}'
gh_says "$GREEN"

marker() { # repo pr sha verdict critical [checks] [reviewer session]
  printf '{"repo":"%s","pr":%s,"head_sha":"%s","verdict":"%s","critical":%s,"checks":"%s","reviewer_session":"%s"}\n' "$1" "$2" "$3" "$4" "$5" "${6:-green}" "${7:-sid-reviewer}" \
    >"$R/workspace/merge-reviews/${1/\//__}-$2-$3.json"
}
gate() { node "$MG" check --root "$R" --session "$1" --command "$2"; }
merge() { echo "gh pr merge $1 -R $2 --squash --match-head-commit ${3:-$SHA}"; }

marker acme/app 7 "$SHA" clean 0
out="$(gate sid-co "$(merge 7 acme/app)")"; rc=$?
check "standing order + clean marker + green checks allows (rc $rc, got: $out)" "$([[ $rc -eq 0 ]]; echo $?)"
out="$(gate sid-co "$(merge 7 acme/app "${SHA:0:12}")")"; rc=$?
check "a head prefix matches the marker (rc $rc, got: $out)" "$([[ $rc -eq 0 ]]; echo $?)"

out="$(gate sid-noco "$(merge 7 acme/app)")"; rc=$?
check "no resolvable company still needs the row (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *"merge acme/app 7"* ]]; echo $?)"
marker beta/app 7 "$SHA" clean 0
out="$(gate sid-other "$(merge 7 beta/app)")"; rc=$?
check "a disabled standing order still needs the row (rc $rc, got: $out)" "$([[ $rc -eq 3 ]]; echo $?)"
marker other/app 7 "$SHA" clean 0
out="$(gate sid-co "$(merge 7 other/app)")"; rc=$?
check "a repo outside the globs still needs the row (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" != *"standing merge order"* ]]; echo $?)"

marker acme/app 8 "$SHA" clean 2
out="$(gate sid-co "$(merge 8 acme/app)")"; rc=$?
check "critical > 0 is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *"not clean"* ]]; echo $?)"
marker acme/app 9 "$SHA" changes 0
out="$(gate sid-co "$(merge 9 acme/app)")"; rc=$?
check "verdict not clean is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 ]]; echo $?)"
out="$(gate sid-co "$(merge 10 acme/app)")"; rc=$?
check "a missing marker is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *"no review marker"* ]]; echo $?)"
marker acme/app 11 "$OTHER" clean 0
out="$(gate sid-co "$(merge 11 acme/app)")"; rc=$?
check "a marker for another sha is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 ]]; echo $?)"
marker acme/app 12 "$SHA" clean 0 red
out="$(gate sid-co "$(merge 12 acme/app)")"; rc=$?
check "a marker without green checks is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 ]]; echo $?)"

gh_says '{"headRefOid":"'$SHA'","mergeStateStatus":"CLEAN","statusCheckRollup":[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"FAILURE"}]}'
out="$(gate sid-co "$(merge 7 acme/app)")"; rc=$?
check "a red check is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *"not green"* ]]; echo $?)"
gh_says '{"headRefOid":"'$SHA'","mergeStateStatus":"CLEAN","statusCheckRollup":[{"__typename":"CheckRun","name":"test","status":"IN_PROGRESS","conclusion":""}]}'
out="$(gate sid-co "$(merge 7 acme/app)")"; rc=$?
check "a pending check is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 ]]; echo $?)"
gh_says '{"headRefOid":"'$SHA'","mergeStateStatus":"CLEAN","statusCheckRollup":[{"__typename":"StatusContext","context":"ci","state":"PENDING"}]}'
out="$(gate sid-co "$(merge 7 acme/app)")"; rc=$?
check "a pending status context is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 ]]; echo $?)"
gh_says '{"headRefOid":"'$SHA'","mergeStateStatus":"CLEAN","statusCheckRollup":[]}'
out="$(gate sid-co "$(merge 7 acme/app)")"; rc=$?
check "an empty rollup is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 ]]; echo $?)"
gh_says '{"headRefOid":"'$OTHER'","mergeStateStatus":"CLEAN","statusCheckRollup":[{"__typename":"CheckRun","name":"t","status":"COMPLETED","conclusion":"SUCCESS"}]}'
out="$(gate sid-co "$(merge 7 acme/app)")"; rc=$?
check "another head on GitHub is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 ]]; echo $?)"
gh_says '{"headRefOid":"'$SHA'","mergeStateStatus":"BLOCKED","statusCheckRollup":[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"SUCCESS"}]}'
out="$(gate sid-co "$(merge 7 acme/app)")"; rc=$?
check "only one of two required checks reported (merge state BLOCKED) is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *CLEAN* ]]; echo $?)"
gh_says '{"headRefOid":"'$SHA'","statusCheckRollup":[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"SUCCESS"}]}'
out="$(gate sid-co "$(merge 7 acme/app)")"; rc=$?
check "a missing merge state is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 ]]; echo $?)"
gh_says "$GREEN"; : >"$tmp/gh.fail"
out="$(gate sid-co "$(merge 7 acme/app)")"; rc=$?
check "a gh failure is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 ]]; echo $?)"
rm -f "$tmp/gh.fail"

marker acme/app 13 "$SHA" clean 0 green sid-co
out="$(gate sid-co "$(merge 13 acme/app)")"; rc=$?
check "a marker written by the merging session is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *"merging session"* ]]; echo $?)"
printf '{"repo":"acme/app","pr":14,"head_sha":"%s","verdict":"clean","critical":0,"checks":"green"}\n' "$SHA" >"$R/workspace/merge-reviews/acme__app-14-$SHA.json"
out="$(gate sid-co "$(merge 14 acme/app)")"; rc=$?
check "a marker with no reviewer_session is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *reviewer_session* ]]; echo $?)"
marker gamma/app 7 "$SHA" clean 0
out="$(gate sid-str "$(merge 7 gamma/app)")"; rc=$?
check "enabled as the string \"true\" is no standing order (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" != *"standing merge order"* ]]; echo $?)"

# Latest wins. ans <ref> <answer> queues, claims and answers one row.
ans() { # ref answer [question]
  local id; id="$(node "$DQ" add --file "$Q" --source conductor --ref "$1" --question "${3:-$1?}" --option Merge --option Hold --priority critical --no-standing)"
  node "$DQ" claim --file "$Q" --id "$id" --desk desk >/dev/null
  node "$DQ" answer --file "$Q" --id "$id" --answer "$2" --desk desk >/dev/null
}
ans "merge other/app 30 $SHA" Hold; ans "merge other/app 30 ${SHA:0:12}" Merge
out="$(gate sid-noco "$(merge 30 other/app)")"; rc=$?
check "hold then go passes without a standing order (rc $rc, got: $out)" "$([[ $rc -eq 0 ]]; echo $?)"
marker acme/app 31 "$SHA" clean 2
ans "merge acme/app 31 $SHA" Hold; ans "merge acme/app 31 ${SHA:0:12}" Merge
out="$(gate sid-co "$(merge 31 acme/app)")"; rc=$?
check "hold then go passes under a standing order (rc $rc, got: $out)" "$([[ $rc -eq 0 ]]; echo $?)"
ans "merge other/app 32 $SHA" Merge; ans "merge other/app 32 ${SHA:0:12}" Hold
out="$(gate sid-noco "$(merge 32 other/app)")"; rc=$?
check "go then hold refuses (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *hold* ]]; echo $?)"
marker acme/app 33 "$SHA" clean 0
ans "merge acme/app 33 $SHA" Merge; ans "merge acme/app 33 ${SHA:0:12}" Hold
out="$(gate sid-co "$(merge 33 acme/app)")"; rc=$?
check "go then hold refuses under a standing order (rc $rc, got: $out)" "$([[ $rc -eq 3 ]]; echo $?)"
marker acme/app 34 "$SHA" clean 0
ans "merge-batch acme/app 34:$SHA 35:$SHA" Hold
out="$(gate sid-co "$(merge 34 acme/app)")"; rc=$?
check "a hold in a merge-batch row is honored under a standing order (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *hold* ]]; echo $?)"

# Holds bind in every ref form, on any head or none.
marker acme/app 50 "$SHA" clean 0; ans "Merge ACME/App 50 $SHA" Hold
out="$(gate sid-co "$(merge 50 acme/app)")"; rc=$?
check "a capitalised hold ref is honored (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *hold* ]]; echo $?)"
marker acme/app 51 "$SHA" clean 0; ans "merge acme/app 51" Hold
out="$(gate sid-co "$(merge 51 acme/app)")"; rc=$?
check "a hold with no sha is honored (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *hold* ]]; echo $?)"
marker acme/app 52 "$SHA" clean 0; ans "https://github.com/acme/app/pull/52" Hold
out="$(gate sid-co "$(merge 52 acme/app)")"; rc=$?
check "a PR-URL hold ref is honored (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *hold* ]]; echo $?)"
marker acme/app 53 "$SHA" clean 0; ans "merge acme/app 53 $OTHER" Hold
out="$(gate sid-co "$(merge 53 acme/app)")"; rc=$?
check "a hold on an old head binds after a push (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *hold* ]]; echo $?)"
marker acme/app 54 "$SHA" clean 0; ans "merge-batch acme/app 54 55:$OTHER" Hold
out="$(gate sid-co "$(merge 54 acme/app)")"; rc=$?
check "a batch hold with no sha is honored (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *hold* ]]; echo $?)"
out="$(gate sid-co "$(merge 55 acme/app)")"; rc=$?
check "a batch hold on another head is honored (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *hold* ]]; echo $?)"
ans "merge other/app 56 $OTHER" Hold; ans "merge other/app 56 $SHA" Merge
out="$(gate sid-noco "$(merge 56 other/app)")"; rc=$?
check "a newer go on the new head beats an old-head hold (rc $rc, got: $out)" "$([[ $rc -eq 0 ]]; echo $?)"
ans "merge other/app 57 $SHA" Merge; ans "merge other/app 57 $OTHER" Merge
out="$(gate sid-noco "$(merge 57 other/app)")"; rc=$?
check "an older exact-head go still counts when the newest row is a go (rc $rc, got: $out)" "$([[ $rc -eq 0 ]]; echo $?)"

# Holds fail closed on any spelling that names the repo and the PR number.
hold_case() { # pr ref [question]
  marker acme/app "$1" "$SHA" clean 0; ans "$2" Hold "${3:-}"
  out="$(gate sid-co "$(merge "$1" acme/app)")"; rc=$?
  check "hold ref '$2' blocks PR $1 (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *hold* ]]; echo $?)"
}
hold_case 60 "app-60-merge"
hold_case 61 "pr:app#61@$SHA"
hold_case 62 "app-62-merge-v2" "Hold until the plan hole is fixed"
hold_case 63 "merge-batch-approved-63" "Merge acme/app 63 now?"
hold_case 64 "acme/app#64"
hold_case 65 "merge acme/app pr 65"
hold_case 66 "merge acme/app 66 $SHA extra-word"
hold_case 67 "merge-batch acme/app 67,68"
marker acme/app 68 "$SHA" clean 0
out="$(gate sid-co "$(merge 68 acme/app)")"; rc=$?
check "a comma batch hold blocks its second PR (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *hold* ]]; echo $?)"
hold_case 69 "merge acme/app/ 69"
hold_case 70 "merge acme/app 070"
hold_case 71 "https://github.com/acme/app/pull/071"
marker acme/app 74 "$SHA" clean 0; ans "merge acme/app 740 $SHA" Hold
out="$(gate sid-co "$(merge 74 acme/app)")"; rc=$?
check "a hold on PR 740 does not block PR 74 (rc $rc, got: $out)" "$([[ $rc -eq 0 ]]; echo $?)"

# Repo-less PR markers hold for every repo; a company alias names its repo.
hold_case 81 "conductor:81-merge-gate" "PR 81 merge gate?"
hold_case 82 "conductor:staging-block-to-allow" "Staging PR 82, block?"
hold_case 83 "release-240-PR83 other-tool" "Block?"
hold_case 84 "notes pr84" "Block?"
hold_case 85 "hold #85" "Block?"
hold_case 86 "web-86-block" "Block it?"
marker acme/app 87 "$SHA" clean 0; ans "zeta-87-block" Hold "Block zeta?"
out="$(gate sid-co "$(merge 87 acme/app)")"; rc=$?
check "a hold naming another repo with no PR marker does not block (rc $rc, got: $out)" "$([[ $rc -eq 0 ]]; echo $?)"

# Ordering uses the answered time (Date.parse), not later relays or string order.
raw() { printf '%s\n' "$1" >>"$Q"; }
row() { # id ref question
  raw "{\"id\":\"$1\",\"at\":\"2026-01-01T09:00:00Z\",\"status\":\"open\",\"source\":\"conductor\",\"ref\":\"$2\",\"question\":\"$3\"}"
}
row t-go-1 "merge other/app 90 $SHA" "Merge 90?"; row t-hold-1 "merge other/app 90" "Merge 90?"
raw '{"id":"t-go-1","at":"2026-01-01T10:00:00Z","status":"answered","answer":"Merge"}'
raw '{"id":"t-hold-1","at":"2026-01-01T10:01:00Z","status":"answered","answer":"Hold"}'
raw '{"id":"t-go-1","at":"2026-01-01T10:02:00Z","status":"relayed"}'
out="$(gate sid-noco "$(merge 90 other/app)")"; rc=$?
check "a relay does not make an older go newer than a hold (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *hold* ]]; echo $?)"
row t-hold-2 "merge other/app 91" "Merge 91?"; row t-go-2 "merge other/app 91 $SHA" "Merge 91?"
raw '{"id":"t-hold-2","at":"2026-01-01T10:00:00.500Z","status":"answered","answer":"Hold"}'
raw '{"id":"t-go-2","at":"2026-01-01T10:00:00Z","status":"answered","answer":"Merge"}'
out="$(gate sid-noco "$(merge 91 other/app)")"; rc=$?
check "times compare by Date.parse, not as strings (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *hold* ]]; echo $?)"
row t-hold-3 "merge other/app 92" "Merge 92?"; row t-go-3 "merge other/app 92 $SHA" "Merge 92?"
raw '{"id":"t-hold-3","at":"not-a-time","status":"answered","answer":"Hold"}'
raw '{"id":"t-go-3","at":"2026-01-01T11:00:00Z","status":"answered","answer":"Merge"}'
out="$(gate sid-noco "$(merge 92 other/app)")"; rc=$?
check "a hold with no readable time counts as the newest (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *hold* ]]; echo $?)"
row t-hold-4 "merge other/app 93" "Merge 93?"; row t-go-4 "merge other/app 93 $SHA" "Merge 93?"
raw '{"id":"t-hold-4","at":"2026-01-01T10:00:00Z","status":"answered","answer":"Hold"}'
raw '{"id":"t-go-4","at":"2026-01-01T10:00:00.500Z","status":"answered","answer":"Merge"}'
out="$(gate sid-noco "$(merge 93 other/app)")"; rc=$?
check "a go answered after the hold still passes (rc $rc, got: $out)" "$([[ $rc -eq 0 ]]; echo $?)"

# A review approval is not a merge go; an exact go must be newer than the newest hold.
ans "review https://github.com/other/app/pull/72 $SHA" Approve
out="$(gate sid-noco "$(merge 72 other/app)")"; rc=$?
check "an approved review question is not a merge go (rc $rc, got: $out)" "$([[ $rc -eq 3 ]]; echo $?)"
ans "merge other/app 73 $SHA" Merge; ans "merge other/app 73" Hold; ans "merge other/app #73" Merge
out="$(gate sid-noco "$(merge 73 other/app)")"; rc=$?
check "an exact go older than the newest hold does not count (rc $rc, got: $out)" "$([[ $rc -eq 3 ]]; echo $?)"

# The shim refuses a merge command when the gate itself crashes.
F="$tmp/fake"; mkdir -p "$F/.claude/hooks" "$F/core/scripts"
cp "$ROOT/.claude/hooks/super-conductor-merge-gate.sh" "$F/.claude/hooks/"
printf 'process.exit(7);\n' >"$F/core/scripts/super-conductor-merge-gate.mjs"
pl() { jq -cn --arg c "$1" '{session_id:"sid-co", tool_name:"Bash", tool_input:{command:$c}}'; }
out="$(pl "$(merge 7 acme/app)" | CLAUDE_PROJECT_DIR="$R" bash "$F/.claude/hooks/super-conductor-merge-gate.sh")"
check "a crashed gate makes the shim deny a merge (got: $out)" "$([[ "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$out")" == deny ]]; echo $?)"
out="$(pl "git status" | CLAUDE_PROJECT_DIR="$R" bash "$F/.claude/hooks/super-conductor-merge-gate.sh")"
check "a crashed gate does not block a non-merge command (got: $out)" "$([[ -z "$out" ]]; echo $?)"

# Merge states other than CLEAN, and a null rollup entry.
for st in UNSTABLE BEHIND UNKNOWN; do
  gh_says '{"headRefOid":"'$SHA'","mergeStateStatus":"'$st'","statusCheckRollup":[{"__typename":"CheckRun","name":"t","status":"COMPLETED","conclusion":"SUCCESS"}]}'
  out="$(gate sid-co "$(merge 7 acme/app)")"; rc=$?
  check "merge state $st is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *"$st"* ]]; echo $?)"
done
gh_says '{"headRefOid":"'$SHA'","mergeStateStatus":"CLEAN","statusCheckRollup":[null]}'
out="$(gate sid-co "$(merge 7 acme/app)")"; rc=$?
check "a null rollup entry is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 ]]; echo $?)"
gh_says '{"headRefOid":"'$SHA'","mergeStateStatus":"CLEAN","statusCheckRollup":null}'
out="$(gate sid-co "$(merge 7 acme/app)")"; rc=$?
check "a null rollup is refused (rc $rc, got: $out)" "$([[ $rc -eq 3 ]]; echo $?)"
gh_says "$GREEN"

# A slow gh runs out the gate's budget and refuses; one merge per command.
printf '3\n' >"$tmp/gh.sleep"
t0=$SECONDS
out="$(HQ_MERGE_GATE_BUDGET_MS=1000 gate sid-co "$(merge 7 acme/app)")"; rc=$?
check "a slow gh makes the gate refuse inside its budget (rc $rc, $((SECONDS - t0))s, got: $out)" "$([[ $rc -eq 3 && $((SECONDS - t0)) -lt 3 ]]; echo $?)"
rm -f "$tmp/gh.sleep"
out="$(gate sid-co "$(merge 7 acme/app); $(merge 7 acme/app)")"; rc=$?
check "two merges in one command are refused under a standing order (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *"one merge per command"* ]]; echo $?)"
out="$(gate sid-co "$(merge 7 acme/app)")"; rc=$?
check "the clean single merge still passes after these cases (rc $rc, got: $out)" "$([[ $rc -eq 0 ]]; echo $?)"

hid="$(node "$DQ" add --file "$Q" --source conductor --ref "merge acme/app 7 $SHA" --question 'Merge acme/app 7?' --option Merge --option Hold --priority critical --no-standing)"
node "$DQ" claim --file "$Q" --id "$hid" --desk desk >/dev/null
node "$DQ" answer --file "$Q" --id "$hid" --answer Hold --desk desk >/dev/null
out="$(gate sid-co "$(merge 7 acme/app)")"; rc=$?
check "an answered hold row refuses under a standing order (rc $rc, got: $out)" "$([[ $rc -eq 3 && "$out" == *hold* ]]; echo $?)"

out="$(gate sid-co "gh api -X PUT repos/acme/app/pulls/7/merge")"; rc=$?
check "gh api merge is still refused under a standing order (rc $rc)" "$([[ $rc -eq 3 ]]; echo $?)"
out="$(gate sid-co "gh pr merge 7 -R acme/app --squash")"; rc=$?
check "--match-head-commit is still required under a standing order (rc $rc)" "$([[ $rc -eq 3 && "$out" == *match-head-commit* ]]; echo $?)"

[[ "$fail" -eq 0 ]] || exit 1
echo "super-conductor-merge-gate standing order: ok"
