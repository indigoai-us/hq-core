#!/usr/bin/env bash
# page-access.sh reads who can open a page before anything is published to it.
# A stand-in `hq` answers from files; nothing real is called.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../../.." && pwd)"
PA="$ROOT/.claude/skills/deploy/scripts/page-access.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/tmp" "$TMP/dist"
cat > "$TMP/bin/hq" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
  --version) echo "$HQ_FAKE_VERSION" ;;
  "core deploy-resolve-api"*) echo https://api.example.test ;;
  "core deploy-sensitivity-check"*) echo "{\"sensitive\":$HQ_FAKE_SENSITIVE}" ;;
  "deploy list"*) if [ -s "$HQ_FAKE_APP" ]; then echo '{"apps":[{"id":"app_1","name":"plan"}]}'; else echo '{"apps":[]}'; fi ;;
  "deploy app-info"*)
    if [ -f "$HQ_FAKE_APP.reads" ]; then # how many more reads work
      n="$(cat "$HQ_FAKE_APP.reads")"; [ "$n" -gt 0 ] || exit 1; echo $((n - 1)) > "$HQ_FAKE_APP.reads"
    fi
    cat "$HQ_FAKE_APP" ;;
  "deploy access get"*)
    case "${HQ_FAKE_POLICY:-}" in # a plain member may not read the policy of a page somebody else made
      forbidden) echo "You need to be the app owner or a company admin in company acme to manage access. (FORBIDDEN)" >&2; exit 1 ;;
      down) echo "Could not read access (HTTP 500, HTTP_500)." >&2; exit 1 ;;
    esac
    echo '{"policy":{"companyUid":"cmp_1"}}' ;;
  "core deploy-guardrails-check"*) : > "$HQ_FAKE_APP.tgz"; echo "{\"pass\":true,\"tarball_path\":\"$HQ_FAKE_APP.tgz\"}" ;;
  "deploy upload"*) echo "$*" >> "$HQ_FAKE_APP.calls"; [ -z "${HQ_FAKE_AFTER:-}" ] || cp "$HQ_FAKE_AFTER" "$HQ_FAKE_APP"; echo '{"url":"https://plan.example.test"}' ;;
  "deploy takedown"*) echo "$*" >> "$HQ_FAKE_APP.calls" ;;
  *) exit 9 ;;
esac
FAKE
cat > "$TMP/bin/curl" <<'FAKE'
#!/usr/bin/env bash
if [ -s "$HQ_FAKE_APP.codes" ]; then
  read -r code < "$HQ_FAKE_APP.codes"; sed 1d "$HQ_FAKE_APP.codes" > "$HQ_FAKE_APP.left"; mv "$HQ_FAKE_APP.left" "$HQ_FAKE_APP.codes"
  printf '%s' "$code"; exit 0
fi
if grep -Eq '"public"|"accessMode":null,"privateMode":false,"passwordProtected":false' "$HQ_FAKE_APP"; then printf 200; else printf 302; fi
FAKE
printf '#!/bin/sh\n' > "$TMP/bin/sleep"
echo page > "$TMP/dist/index.html"
chmod +x "$TMP/bin/hq" "$TMP/bin/curl" "$TMP/bin/sleep"
export PATH="$TMP/bin:$PATH" HOME="$TMP" TMPDIR="$TMP/tmp" HQ_FAKE_APP="$TMP/app" HQ_FAKE_VERSION=5.345.403 HQ_FAKE_SENSITIVE=false
unset HQ_DEPLOY_SUMMARY_REGATE XDG_CACHE_HOME

app() { # app <accessMode as JSON> <privateMode> <passwordProtected> [<policyVersion>]
  printf '{"id":"app_1","subdomain":"plan","url":"https://plan.example.test","accessMode":%s,"privateMode":%s,"passwordProtected":%s%s}\n' \
    "$1" "$2" "$3" "${4:+,\"policyVersion\":$4}" > "$HQ_FAKE_APP"
}
fails=0
RUN="" # the run id the last read printed; empty when it refused
yes() { RUN="$("$PA" "${@:2}" 2>/dev/null)" || { echo "FAIL (refused): $1" >&2; fails=1; }; }
no() { if RUN="$("$PA" "${@:2}" 2>/dev/null)"; then echo "FAIL (went through): $1" >&2; fails=1; fi; }
full=(read plan --company acme --by deploy --default company)
quick=(read plan --company acme --folder "$TMP/dist")
said() { # said <label> <what check must print>
  local got; got="$("$PA" check plan --company acme --run "$RUN" 2>/dev/null)" || got="refused"
  [ "$got" = "$2" ] || { echo "FAIL: $1: '$got', wanted '$2'" >&2; fails=1; }
}

# An existing page keeps its access when nobody asked.
app null true false;         yes "private" "${full[@]}" --asked none --sensitive true;   said "private" "keep private true true -"
app '"company"' false false; yes "company" "${full[@]}" --asked none --sensitive true;   said "company" "keep company true true cmp_1"
app '"password"' false true; yes "password" "${full[@]}" --asked none --sensitive false; said "password" "keep password false true -"

# A change needs the user's words, then a yes that names the mode the page has.
no "password to company, no yes" "${full[@]}" --asked company --sensitive true;          said "no note after a refusal" "refused"
no "a yes for another mode" "${full[@]}" --asked company --sensitive true --yes-from private
yes "password to company" "${full[@]}" --asked company --sensitive true --yes-from password; said "set" "set company true true -"
no "limited to public" "${full[@]}" --asked public --sensitive false --yes-from password

# An open page: a sensitive version waits, the user's words beat the default.
app '"public"' false false
no "sensitive on an open page" "${full[@]}" --asked none --sensitive true
yes "asked for a password" "${full[@]}" --asked password --sensitive false;              said "password, not the default" "set password true true -"

# Missing or unknown is never read as open.
printf '{"id":"app_1","privateMode":false,"passwordProtected":false}\n' > "$HQ_FAKE_APP"
no "no accessMode" "${full[@]}" --asked none --sensitive false
app '"later"' false false; no "a mode it does not know" "${full[@]}" --asked none --sensitive false
app '"public"' false false; no "nobody said what was asked" "${full[@]}" --sensitive false

# The page must still have the access the note says.
app null true false; yes "read" "${full[@]}" --asked none --sensitive true; mine="$RUN"
yes "another run reads it too" "${full[@]}" --asked none --sensitive true
no "another run fails to read it" "${full[@]}" --asked none
yes "unchanged" check plan --company acme --run "$mine" --live
app '"public"' false false; no "opened since" check plan --company acme --run "$mine" --live
no "another company's note" check plan --company other --run "$mine"
no "no run id" check plan --company acme

# hq core deploy-summary: only where it keeps the access.
yes "public, quick" "${quick[@]}" --by summary --asked none
HQ_FAKE_SENSITIVE=true no "public and sensitive, quick" "${quick[@]}" --by summary --asked none
app null false false; no "never limited, quick" "${quick[@]}" --by summary --asked none
app '"password"' false true; no "password, quick" "${quick[@]}" --by summary --asked none
app null true false; yes "private, quick" "${quick[@]}" --by summary --asked none
no "regate nobody asked for" "${quick[@]}" --by regate --asked none
rm -rf "$TMP/.cache"
HQ_FAKE_VERSION=5.345.397 no "private, quick, older hq" "${quick[@]}" --by summary --asked none
: > "$HQ_FAKE_APP"; yes "new, quick" "${quick[@]}" --by summary --asked none

# A page that is already limited: update puts the new version up and writes no access.
calls() { cat "$HQ_FAKE_APP.calls" 2>/dev/null || :; }
expect() { [ "$2" = "$3" ] || { echo "FAIL: $1: '$2', wanted '$3'" >&2; fails=1; }; }
app '"password"' false true
out="$("$PA" "${quick[@]}" --by summary --asked none 2>&1 || :)"
case "$out" in *"Run: .claude/skills/deploy/scripts/page-access.sh update plan --company acme --folder $TMP/dist"*) ;; *) echo "FAIL: no next step: $out" >&2; fails=1 ;; esac
expect "password kept" "$("$PA" update plan --company acme --folder "$TMP/dist" 2>/dev/null | tr '\n' ' ')" "LIVE=https://plan.example.test MODE=password GATE=302 PASSWORD_UNCHANGED=true "
expect "only an upload" "$(calls | cut -d' ' -f1,2 | sort -u)" "deploy upload"
app '"public"' false false; no "update on an open page" update plan --company acme --folder "$TMP/dist"
cp "$HQ_FAKE_APP" "$TMP/opened"; app null true false; rm -f "$HQ_FAKE_APP.calls"
HQ_FAKE_AFTER="$TMP/opened" no "opened during the upload" update plan --company acme --folder "$TMP/dist"
expect "left up" "$(calls | grep -c takedown)" "0"

# After the upload. A page that was there before this run is never taken down.
prove() { # prove <label> <exit code> <words it must say> [--run <id>]
  local code=0 out; rm -f "$HQ_FAKE_APP.calls"
  out="$("$PA" prove plan --company acme --app-id app_1 --url https://plan.example.test "${@:4}" 2>&1)" || code=$?
  expect "$1, exit" "$code" "$2"
  case "$out" in *"$3"*) ;; *) echo "FAIL: $1 says: $out" >&2; fails=1 ;; esac
}
app null true false; yes "read" "${full[@]}" --asked none --sensitive true; mine="$RUN"
prove "still private" 0 "keep private true true -" --run "$mine"
prove "note gone" 1 "note is missing" --run ""
app '"company"' false false; prove "the owner changed it" 1 "changed from 'private' to 'company'" --run "$mine"
app '"public"' false false; prove "the owner opened it" 1 "changed from 'private' to 'public'" --run "$mine"
prove "public on purpose, note gone" 1 "note is missing" --run ""
printf '{}\n' > "$HQ_FAKE_APP"; prove "unreadable" 1 "could not be read" --run "$mine"
expect "left up" "$(calls | grep -c takedown)" "0"

# A page this run made, meant to be limited, that answers everybody.
: > "$HQ_FAKE_APP"; yes "new" "${full[@]}" --asked none --sensitive true; mine="$RUN"
app null false false; "$PA" note plan --company acme --run "$mine" --app-id app_1
prove "new, its limit is gone" 1 "This run made it, so it was taken down" --run "$mine"
expect "taken down" "$(calls | grep -c takedown)" "1"
app '"public"' false false; prove "new, opened on purpose" 1 "changed from 'company' to 'public'" --run "$mine"
expect "left up" "$(calls | grep -c takedown)" "0"

# Every attempt counts: one 200 with a record that was read is not hidden by later failures.
look() { # look <reads that work> <what the address answers, one attempt after the other>
  echo "$1" > "$HQ_FAKE_APP.reads"; shift
  printf '%s\n' "$@" > "$HQ_FAKE_APP.codes"
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do echo "${!#}"; done >> "$HQ_FAKE_APP.codes"
}
app '"company"' false false
look 1 200 200; prove "read once, then not" 1 "This run made it, so it was taken down" --run "$mine"
look 1 200 000; prove "read once, then no answer" 1 "and did not answer at the last look" --run "$mine"
look 1 200 302; prove "asks who is there again" 1 "could not be read; the address answered 302" --run "$mine"
expect "left up" "$(calls | grep -c takedown)" "0"
look 0 200 200; prove "never read" 1 "could not be read; the address answered everybody (200) at " --run "$mine"
expect "left up" "$(calls | grep -c takedown)" "0"
# Switched to another limit while an old 200 is still being answered: look again first.
app '"password"' false true
look 99 200 200 302; prove "switched, then asks" 1 "changed from 'company' to 'password'" --run "$mine"
expect "left up" "$(calls | grep -c takedown)" "0"
look 99 200 200; prove "switched, keeps answering everybody" 1 "answered everybody (200) at " --run "$mine"
expect "taken down" "$(calls | grep -c takedown)" "1"
rm -f "$HQ_FAKE_APP.reads" "$HQ_FAKE_APP.codes"

# The name of a limit without its flag is not that limit.
app '"password"' false false
no "password without its flag" "${full[@]}" --asked none --sensitive false
no "update, password without its flag" update plan --company acme --folder "$TMP/dist"
app '"private"' false false
no "private without its flag" "${full[@]}" --asked none --sensitive false
no "update, private without its flag" update plan --company acme --folder "$TMP/dist"

# A plain member republishes a company page somebody else made. hq-deploy lets only the
# owner or a company admin read its policy, so the page's mode and policy version stand in,
# before the upload and again after it. Nothing else gets weaker.
export HQ_FAKE_POLICY=forbidden
app '"company"' false false 4; yes "member, company page" "${full[@]}" --asked none --sensitive true; mine="$RUN"
said "member keeps company" "keep company true true -"
yes "member, unchanged" check plan --company acme --run "$mine" --live
prove "member, still company" 0 "keep company true true -" --run "$mine"
expect "member, only looks" "$(calls | grep -c takedown)" "0"
app '"company"' false false 5; no "member, policy changed since" check plan --company acme --run "$mine" --live
prove "member, policy changed during the upload" 1 "could not prove its access is the one read before" --run "$mine"
expect "member, left up" "$(calls | grep -c takedown)" "0"
app '"company"' false false; yes "member, hq without the policy version" "${full[@]}" --asked none --sensitive true; mine="$RUN"
prove "member, mode alone" 0 "keep company true true -" --run "$mine"
app '"selected"' false false 2; yes "member, selected page" "${full[@]}" --asked none --sensitive true; said "member keeps selected" "keep selected true true -"
app '"company"' false false 4; no "member asks to change it" "${full[@]}" --asked selected --sensitive true
HQ_FAKE_POLICY=down no "policy read fails another way" "${full[@]}" --asked none --sensitive true
unset HQ_FAKE_POLICY
yes "owner, company page" "${full[@]}" --asked none --sensitive true; said "owner keeps the company uid" "keep company true true cmp_1"

# A new page through deploy-summary is limited, and the line says so.
: > "$HQ_FAKE_APP"
case "$("$PA" "${quick[@]}" --by summary --asked none)" in *"publishing with company."*) ;; *) echo "FAIL: a new page is said to be open" >&2; fails=1 ;; esac

[ "$fails" = 0 ] && echo "PASS: page-access"
exit "$fails"
