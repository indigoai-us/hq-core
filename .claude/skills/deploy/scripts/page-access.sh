#!/usr/bin/env bash
# page-access.sh: read who can open a page BEFORE anything is published to it.
# A page that already exists keeps its access unless the user asked for a change
# in this run. Anything missing, unreadable or unknown ends in exit 1.
#
#   read  <app name> (--company <slug> | --personal) --by summary|regate|deploy
#         --asked none|company|private|selected|password|public
#         [--folder <dir>] [--sensitive true|false] [--default company|password]
#         [--yes-from <mode>]
#         --by names what publishes next: `hq core deploy-summary` (summary),
#         the same with HQ_DEPLOY_SUMMARY_REGATE=1 (regate), or the full /deploy
#         flow (deploy). --yes-from is the mode the page had when the user said
#         yes to changing it; it does not count for any other mode.
#         For --by deploy it writes a note and prints its run id. The note belongs
#         to that run alone: no other run can read, change or remove it by name.
#   note  <app name> (--company <slug> | --personal) --run <id> [--app-id <id>] [--company-uid <uid>]
#         Adds the id of an app this run just made, or the policy's company.
#   check <app name> (--company <slug> | --personal) --run <id> [--live]
#         Prints "<do> <mode> <gated> <existed> <company uid or ->" from the note.
#         A company or selected page kept by a plain member has "-" there: only the
#         page's owner or a company admin may read its policy, so the note holds the
#         mode and policy version from the page's record instead, and --live and
#         prove require them unchanged.
#         do: keep (write no access), set (write <mode>), open (new page, no gate).
#         --live also reads the page again: it must have the access the note says.
#   prove <app name> (--company <slug> | --personal) --run <id> [--app-id <id>] [--url <url>]
#         The last look, after the upload: the page has the access the note says.
#         Prints the same line as check. The note's age does not count here.
#   update <app name> (--company <slug> | --personal) --folder <dir>
#         Puts a new version on a page that is already limited (password, email
#         list, chosen people, company) and writes no access at all. Prints LIVE=,
#         MODE=, GATE= and, for a password page, PASSWORD_UNCHANGED=true.
#
# WHEN A PAGE IS TAKEN DOWN. Only in prove_page, and only when all of this is
# proven: this run made the page itself (its note says so), the version is
# sensitive or the user asked for a limit, the address answered everybody (200)
# and has not asked who is there since, and the record was read and nobody has
# opened it on purpose. Every attempt of the last look counts, not only the final
# one, and all of them are used before a page goes down. A page that was there
# before this run is never taken down, whatever it reads as: neither an upload
# nor this script opens one, so somebody else changed it. Something missing or
# unreadable is never a reason. In every other case the page stays as it is, the
# script says plainly what it saw, and it ends in exit 1.
set -uo pipefail

say() { printf '[deploy] %s\n' "$1" >&2; }
AFTER="Nothing was published, and who can open the page is unchanged."
[ "${1:-}" != prove ] || AFTER="The new version is up and was left as it is. Look at who can open it before you share the link."
stop() { say "$1 $AFTER"; exit 1; }

HERE="$(cd "${BASH_SOURCE[0]%/*}" && pwd)" || stop "Could not find the skill's scripts."
command -v jq >/dev/null 2>&1 || stop "jq is missing, so the page's access cannot be read."

DO="${1:-}"; NAME="${2:-}"
[ -n "$NAME" ] && [ "${NAME#-}" = "$NAME" ] || stop "No page was named. Start again with the step that reads who can open it."
shift 2
COMPANY=""; PERSONAL=false; BY=""; ASKED=""; DEFAULT=""; FOLDER=""; SENSITIVE=""; YES_FROM=""; NEW_ID=""; NEW_UID=""; RUN=""; URL=""; LIVE=false
while [ $# -gt 0 ]; do
  case "$1" in
    --personal) PERSONAL=true; shift; continue ;;
    --live) LIVE=true; shift; continue ;;
  esac
  [ $# -ge 2 ] || stop "$1 has no value."
  [ -n "$2" ] || [ "$DO" = prove ] || stop "$1 has no value." # after an upload, look with what is left
  case "$1" in
    --company) COMPANY="$2" ;;
    --by) BY="$2" ;;
    --asked) ASKED="$2" ;;
    --default) DEFAULT="$2" ;;
    --folder) FOLDER="$2" ;;
    --sensitive) SENSITIVE="$2" ;;
    --yes-from) YES_FROM="$2" ;;
    --app-id) NEW_ID="$2" ;;
    --company-uid) NEW_UID="$2" ;;
    --run) RUN="$2" ;;
    --url) URL="$2" ;;
    *) stop "Unknown option $1." ;;
  esac
  shift 2
done
if [ "$PERSONAL" = true ] && [ -z "$COMPANY" ]; then SCOPE=(--personal); SCOPE_NAME="personal"
elif [ "$PERSONAL" = false ] && [ -n "$COMPANY" ]; then SCOPE=(--company "$COMPANY"); SCOPE_NAME="company:$COMPANY"
else stop "Name one place: --company <slug> or --personal."; fi

# One note per run, readable by this user only.
NOTES="$HOME/.hq/deploy-access"

save_note() { # save_note <json>
  (umask 077; printf '%s\n' "$1" > "$NOTES/$RUN.new") && mv -f "$NOTES/$RUN.new" "$NOTES/$RUN.json" \
    || stop "Could not write the note about the page's access."
}

read_note() { # sets N: this run's note about this page, whole
  case "$RUN" in "" | *[!A-Za-z0-9]*) return 1 ;; esac
  [ -O "$NOTES/$RUN.json" ] && N="$(jq -ce --arg n "$NAME" --arg s "$SCOPE_NAME" '
    select(.name == $n and .scope == $s and (.at | type) == "number"
      and (.do | IN("keep", "set", "open")) and (.mode | type) == "string"
      and (.gated | type) == "boolean" and (.existed | type) == "boolean")' "$NOTES/$RUN.json" 2>/dev/null)"
}
load_note() { # before an upload the note must also be under an hour old
  read_note && jq -e --argjson now "$(date +%s)" '($now - .at) >= 0 and ($now - .at) < 3600' <<<"$N" >/dev/null 2>&1 \
    || stop "Who can open $NAME was not read in this run. Start again with the step that reads it, and give its run id."
}
line() { jq -r '"\(.do) \(.mode) \(.gated) \(.existed) \(.companyUid // "-")"' <<<"$N"; }

use_api() { # the address deploy-summary and the full flow use too
  HQ_DEPLOY_API_URL="$("$HERE/resolve-deploy-api.sh")" && [ -n "$HQ_DEPLOY_API_URL" ] \
    || stop "Could not tell which deploy service to ask."
  export HQ_DEPLOY_API_URL
}

# real_mode <app id>: what the edge obeys. A missing field is never read as open, and
# "password" or "private" without the flag behind it is never read as that limit.
real_mode() {
  mode_of "$1" "$(hq deploy app-info "$1" "${SCOPE[@]}" --json 2>/dev/null)"
}
mode_of() { # mode_of <app id> <its record>
  jq -r --arg id "$1" '
    if .id != $id or (has("accessMode") | not)
      or (.privateMode | type) != "boolean" or (.passwordProtected | type) != "boolean" then "unknown"
    elif .accessMode == null then
      (if .privateMode then "private" elif .passwordProtected then "password" else "unset" end)
    elif .accessMode == "password" and (.passwordProtected | not) then "password-without-flag"
    elif .accessMode == "private" and (.privateMode | not) then "private-without-flag"
    elif (.accessMode | IN("public", "private", "password", "company", "selected")) then .accessMode
    else "unknown" end' <<<"$2" 2>/dev/null
}

stop_unread() { # stop_unread <mode as read>: this page's access is not known well enough to go on
  case "$1" in
  *-without-flag) stop "The record of $NAME says '${1%-without-flag}', but nothing is set behind it. Ask the user who may open it, and set that first." ;;
  *) stop "Could not read who can open $NAME." ;;
  esac
}

find_app() { # sets ID, empty when there is no such page
  local apps ids
  apps="$(hq deploy list "$NAME" "${SCOPE[@]}" --json 2>/dev/null)" || stop "Could not list the pages, so it is not known whether $NAME exists."
  ids="$(jq -ce --arg n "$NAME" 'if (.apps | type) == "array" then [.apps[] | select(.name == $n) | .id] else error end' <<<"$apps" 2>/dev/null)" \
    || stop "Could not list the pages, so it is not known whether $NAME exists."
  [ "$(jq 'length' <<<"$ids")" -le 1 ] || stop "More than one page is named $NAME."
  ID="$(jq -r '.[0] // empty' <<<"$ids")"
  [ "$ids" = "[]" ] || [ -n "$ID" ] || stop "$NAME has no id."
}

policy_uid() { hq deploy access get "$1" "${SCOPE[@]}" --json 2>/dev/null | jq -r '.policy.companyUid // empty' 2>/dev/null; }

# policy_read <app id>: sets PUID. 0: read; 2: hq-deploy said only the page's owner or
# a company admin may read the policy (a plain member); 1: anything else.
policy_read() {
  local err out rc
  PUID=""
  err="$(mktemp)" || return 1
  out="$(hq deploy access get "$1" "${SCOPE[@]}" --json 2>"$err")"; rc=$?
  if [ "$rc" = 0 ]; then
    PUID="$(jq -r '.policy.companyUid // empty' <<<"$out" 2>/dev/null)"; rm -f "$err"
    [ -n "$PUID" ]; return
  fi
  case "$(cat "$err")" in
  *"to manage access. (FORBIDDEN)"* | *"to manage access. (HTTP_403)"*) rc=2 ;;
  *) rc=1 ;;
  esac
  rm -f "$err"; return "$rc"
}

# mode_version <app id>: "<mode> <policy version or ->" from the page's own record,
# which every member may read. Empty when it cannot be read.
mode_version() {
  local rec m
  rec="$(hq deploy app-info "$1" "${SCOPE[@]}" --json 2>/dev/null)" || return 0
  m="$(mode_of "$1" "$rec")"
  case "$m" in "" | unknown | *-without-flag) return 0 ;; esac
  printf '%s %s\n' "$m" "$(jq -r 'if (.policyVersion | type) == "number" then .policyVersion else "-" end' <<<"$rec" 2>/dev/null)"
}

edge() { curl -sS -o /dev/null -w '%{http_code}' "${1%/}/" 2>/dev/null || :; } # 302: the page asks who is there

prove_page() { # prove_page <id> <mode it must have> <company uid or ""> <url> <made by this run: true|false> [<"mode version" it must have>]
  local is="" code="" last="" hit="" open_at="" id="$1" want="$2" uid="$3" url="$4" made="$5" ver="${6:-}" answer
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
    code="$(edge "$url")"; is="$(real_mode "$id")"
    [ "$is" != unknown ] || is=""
    [ -z "$is" ] || last="$is"
    [ "$code" != 200 ] || hit="$(date -u '+%H:%M:%S UTC')"
    # open_at: when the address answered 200 while the record was read and not public.
    # Kept across attempts, so a failed last read cannot hide it; dropped when the
    # address asks who is there again, or the record says somebody opened the page.
    if [ "$code" = 302 ] || [ "$is" = public ]; then open_at=""
    elif [ "$code" = 200 ] && [ -n "$is" ]; then open_at="$hit"; fi
    if [ "$code" = 302 ] && [ "$is" = "$want" ] && { [ -z "$uid" ] || [ "$(policy_uid "$id")" = "$uid" ]; } \
      && { [ -z "$ver" ] || [ "$(mode_version "$id")" = "$ver" ]; }; then return 0; fi
    # Somebody changed it, and waiting does not help. Only when this run made the page
    # and the 200 may be an old answer, look again before anything is taken down.
    case "$is" in "" | "$want") ;; *) { [ "$made" = true ] && [ -n "$open_at" ]; } || break ;; esac
    sleep 5
  done
  [ -n "$is" ] || [ "$last" = "$want" ] || is="$last" # a failed last read must not hide a change
  case "$code" in 200) answer="answered everybody (200) at $hit" ;; "" | 000) answer="did not answer" ;; *) answer="answered $code" ;; esac
  [ -z "$open_at" ] || [ "$code" = 200 ] || answer="answered everybody (200) at $open_at, and $answer at the last look"
  # The one place that takes a page down; the rule is at the top of this file.
  if [ "$made" = true ] && [ -n "$open_at" ]; then
    if hq deploy takedown "$id" "${SCOPE[@]}" --json >/dev/null 2>&1; then
      say "$NAME is new, was meant to be limited ($want), and $url $answer. This run made it, so it was taken down. It can be switched on again in the HQ console."
    else
      say "$NAME is new, was meant to be limited ($want), and $url $answer. It could not be taken down. Deactivate it in the HQ console now."
    fi
    return 1
  fi
  if [ -z "$is" ]; then
    say "The new version of $NAME is up, but who can open it could not be read; the address $answer."
  elif [ "$is" = "$want-without-flag" ]; then
    say "The new version of $NAME is up. Its record still says '$want', but nothing is set behind it any more, and this run did not do that; the address $answer. Ask the user who may open it."
  elif [ "$is" != "$want" ]; then
    say "The new version of $NAME is up. Its access mode changed from '$want' to '$is' while this run was publishing, and this run did not do that; the address $answer. Ask the user whether that is what they want."
  elif [ "$code" != 302 ]; then
    say "The new version of $NAME is up. Its access mode is still '$want', but its address does not ask who is there: it $answer. Tell the user now."
  elif [ -n "$ver" ]; then
    say "The new version of $NAME is up and asks who is there, but this run could not prove its access is the one read before the upload ('$ver' then, '$(mode_version "$id")' now); this run did not change it."
  else
    say "The new version of $NAME is up and asks who is there, but its access policy is not this company's as before."
  fi
  say "It was left as it is: $url. To take it down: hq deploy takedown $id ${SCOPE[*]}"
  return 1
}

case "$DO" in
note)
  load_note
  # made: this run created the page, which only the step that creates one reports.
  save_note "$(jq -c --arg id "$NEW_ID" --arg uid "$NEW_UID" '
    (if $id != "" then .appId = $id | .made = (.existed | not) else . end)
    | (if $uid != "" then .companyUid = $uid else . end)' <<<"$N")"
  exit 0 ;;
check)
  load_note
  if [ "$LIVE" = true ]; then
    use_api
    WANT="$(jq -r 'if .do == "keep" then .had elif .do == "set" then .mode else "unset" end' <<<"$N")"
    IS="$(real_mode "$(jq -r '.appId // empty' <<<"$N")")"
    [ -n "$IS" ] && [ "$IS" = "$WANT" ] \
      || stop "$NAME should have the access mode '$WANT' now, but it reads as '${IS:-unknown}'."
    VER="$(jq -r '.modeVersion // empty' <<<"$N")"
    if [ -n "$VER" ]; then # the policy itself could not be read: its version must not have moved
      NOW="$(mode_version "$(jq -r '.appId // empty' <<<"$N")")"
      [ "$NOW" = "$VER" ] || stop "Who can open $NAME changed since it was read ('$VER' then, '${NOW:-unknown}' now)."
    fi
    N="$(jq -c --argjson at "$(date +%s)" '.at = $at' <<<"$N")"; save_note "$N" # proven now, so its hour starts again
  fi
  line
  exit 0 ;;
prove)
  use_api
  if ! read_note; then
    ID="$NEW_ID"; [ -n "$ID" ] || find_app
    IS=""; [ -z "$ID" ] || IS="$(real_mode "$ID")"
    stop "This run's note is missing, so nothing says who should be able to open $NAME. Its access mode reads as '${IS:-unknown}' now."
  fi
  if [ "$(jq -r '.gated' <<<"$N")" = true ]; then
    ID="$(jq -r '.appId // empty' <<<"$N")"
    [ -n "$ID" ] || stop "This run's note does not say which page it is."
    [ -n "$URL" ] || URL="$(hq deploy app-info "$ID" "${SCOPE[@]}" --json 2>/dev/null | jq -r '.url // empty' 2>/dev/null)"
    [ -n "$URL" ] || stop "Could not read the address of $NAME."
    prove_page "$ID" "$(jq -r '.mode' <<<"$N")" "$(jq -r '.companyUid // empty' <<<"$N")" "$URL" "$(jq -r '.made == true' <<<"$N")" \
      "$(jq -r '.modeVersion // empty' <<<"$N")" || exit 1
  fi
  line
  exit 0 ;;
update)
  [ -n "$FOLDER" ] && [ -f "$FOLDER/index.html" ] || stop "--folder must be the built page, with an index.html."
  use_api; find_app
  [ -n "$ID" ] || stop "There is no page named $NAME."
  REC="$(hq deploy app-info "$ID" "${SCOPE[@]}" --json 2>/dev/null)"
  HAD="$(mode_of "$ID" "$REC")"
  case "$HAD" in
  private | password | company | selected) ;;
  public | unset) stop "$NAME is open to everyone, so this is not the way to publish it." ;;
  *) stop_unread "$HAD" ;;
  esac
  SUB="$(jq -r '.subdomain // empty' <<<"$REC")"; URL="$(jq -r '.url // empty' <<<"$REC")"
  [ -n "$SUB" ] && [ -n "$URL" ] || stop "Could not read the address of $NAME."
  "$HERE/og-inject.sh" "$FOLDER" "$URL" "$NAME" "$HQ_DEPLOY_API_URL" >/dev/null 2>&1 || : # the link preview is a bonus
  PACK="$("$HERE/guardrails-check.sh" "$FOLDER" "" 2>/dev/null)"
  TARBALL="$(jq -r 'select(.pass == true) | .tarball_path // empty' <<<"$PACK" 2>/dev/null)"
  [ -n "$TARBALL" ] && [ -f "$TARBALL" ] || stop "The folder did not pass the checks ($(jq -r '.reason // "unknown"' <<<"$PACK" 2>/dev/null))."
  trap 'rm -f "$TARBALL"' EXIT
  [ "$(edge "$URL")" = 302 ] || stop "$URL does not ask who is there, though its access mode is '$HAD'."
  [ "$(real_mode "$ID")" = "$HAD" ] || stop "Who can open $NAME changed just now."
  LIVE_URL="$(hq deploy upload "$SUB" "$TARBALL" "${SCOPE[@]}" --manifest-org --json | jq -r '.url // empty' 2>/dev/null)"
  [ -n "$LIVE_URL" ] || { say "The upload did not finish, so $URL may still show the old version. Who can open it is unchanged."; exit 1; }
  prove_page "$ID" "$HAD" "" "$LIVE_URL" false || exit 1
  printf 'LIVE=%s\nMODE=%s\nGATE=302\n' "$LIVE_URL" "$HAD"
  [ "$HAD" != password ] || echo "PASSWORD_UNCHANGED=true"
  exit 0 ;;
read) ;;
*) stop "Use read, note, check, prove or update." ;;
esac

case "$BY" in summary | regate | deploy) ;; *) stop "--by must say what publishes next: summary, regate or deploy." ;; esac
case "$ASKED" in none | company | private | selected | password | public) ;; *) stop "--asked must name the access the user asked for in this run, or none." ;; esac
[ "$BY" = summary ] && [ "${HQ_DEPLOY_SUMMARY_REGATE:-}" = 1 ] && BY=regate
if [ -n "$FOLDER" ] && [ "$SENSITIVE" != true ]; then
  SENSITIVE="$("$HERE/sensitivity-check.sh" "$FOLDER" 2>/dev/null | jq -r '.sensitive' 2>/dev/null)"
  [ "$SENSITIVE" = false ] || SENSITIVE=true # a check that cannot answer counts as sensitive
fi
case "$SENSITIVE" in true | false) ;; *) stop "It is not known whether this version is sensitive." ;; esac
if [ "$BY" = deploy ]; then
  case "$DEFAULT" in company | password) ;; *) stop "--default must be company or password." ;; esac
else
  DEFAULT=company # what deploy-summary sets
fi
if [ "$PERSONAL" = true ]; then
  DEFAULT=password # no company to limit it to
  case "$ASKED" in company | selected)
    ASKED=password; printf '[deploy] personal scope: no company to gate on, using a password instead of company access.\n' >&2 ;;
  esac
fi
case "$ASKED" in none | public) ;; *) SENSITIVE=true ;; esac # a gate the user asked for is always set and proven

use_api
find_app

HAD=none; ACT="set"; MODE="$ASKED"; EXISTED=false
[ "$ASKED" = none ] && MODE="$DEFAULT"
if [ -z "$ID" ]; then
  # deploy-summary limits every new page, so only the full flow leaves one open.
  if [ "$ASKED" = public ] || { [ "$ASKED" = none ] && [ "$SENSITIVE" = false ] && [ "$BY" = deploy ]; }; then ACT=open; MODE=public; SENSITIVE=false; fi
else
  EXISTED=true
  HAD="$(real_mode "$ID")"
  case "$HAD" in
  public | unset)
    if [ "$ASKED" = none ] && [ "$SENSITIVE" = true ]; then
      stop "This version looks sensitive, and $NAME is open to everyone. Ask the user who may open it."
    elif [ "$ASKED" = none ] || [ "$ASKED" = public ]; then ACT=keep; MODE=public; SENSITIVE=false; fi ;;
  private | password | company | selected)
    if [ "$ASKED" = none ] || [ "$HAD:$ASKED" = company:company ]; then ACT=keep; MODE="$HAD"
    elif [ "$ASKED" = public ]; then stop "Publishing does not open a limited page to everyone. The user can do that with hq deploy access."
    elif [ "$HAD:$ASKED" = private:private ]; then : # the named addresses are added; those on the list stay
    elif [ "$YES_FROM" != "$HAD" ]; then
      stop "The access mode of $NAME is '$HAD' now, and the user asked for '$ASKED'. Ask the user before changing it, then add --yes-from $HAD."
    fi ;;
  *) stop_unread "$HAD" ;;
  esac
fi

other_way() { # other_way <why>: deploy-summary cannot keep this page's access, `update` can
  local dir="$FOLDER"; [ -n "$dir" ] || dir="<folder>"
  say "$1 Nothing was published yet."
  say "Run: .claude/skills/deploy/scripts/page-access.sh update $(printf '%q ' "$NAME" "${SCOPE[@]}")--folder $(printf '%q' "$dir")"
  exit 1
}
if [ "$BY" != deploy ]; then
  # deploy-summary sets company access, or a new password without a company.
  if [ "$ASKED" != none ] && [ "$ACT" != keep ] && [ "$MODE" != "$DEFAULT" ]; then
    stop "hq core deploy-summary cannot set '$ASKED' here; it only sets $DEFAULT."
  fi
  if [ "$ACT" = keep ]; then
    [ "$BY" = summary ] || [ "$HAD" = company ] || stop "HQ_DEPLOY_SUMMARY_REGATE=1 would change who can open $NAME, and the user did not ask for that."
    case "$HAD" in
    unset) stop "$NAME is open and nobody has set who can open it; hq core deploy-summary would limit it ($DEFAULT). Ask the user, then use --asked $DEFAULT." ;;
    password) other_way "hq core deploy-summary would replace the password on $NAME." ;;
    private | selected)
      # Older versions open such a page to the whole company.
      bash "$HERE/../../../../core/scripts/hq-cli-floor-check.sh" page-access 5.345.403 >/dev/null 2>&1 \
        || other_way "hq core deploy-summary would open $NAME to more people. It keeps such a page from hq 5.345.403 on, which comes with HQ's next update; this is $(hq --version 2>/dev/null | head -n 1)." ;;
    esac
  elif [ "$EXISTED" = true ] && [ "$HAD" != unset ] && [ "$BY" != regate ]; then
    stop "Run it with --by regate and HQ_DEPLOY_SUMMARY_REGATE=1, or $NAME keeps the access it has."
  fi
  printf '[deploy] %s: access now %s, publishing with %s.\n' "$NAME" "$HAD" "$MODE"
  exit 0
fi

COMPANY_UID=""; MODE_VERSION=""
if [ "$ACT" = keep ] && { [ "$MODE" = company ] || [ "$MODE" = selected ]; }; then
  policy_read "$ID"; PR=$?
  if [ "$PR" = 0 ]; then COMPANY_UID="$PUID"
  elif [ "$PR" = 2 ]; then
    # A plain member may republish a page somebody else made, but only its owner or a
    # company admin may read its policy. This run writes no access, so it proves
    # instead that the page's mode and policy version are the same before and after.
    MODE_VERSION="$(mode_version "$ID")"
    [ "${MODE_VERSION%% *}" = "$MODE" ] || stop "Could not read who can open $NAME."
    say "Only the owner of $NAME or a company admin can read its access policy; its access ($MODE_VERSION) is kept as it is and checked again after the upload."
  else stop "Could not read the access policy of $NAME."; fi
fi
(umask 077; mkdir -p "$NOTES") && [ ! -L "$NOTES" ] && [ -O "$NOTES" ] || stop "Could not write the note about the page's access."
find "$NOTES" -type f -mtime +7 -delete 2>/dev/null || : # runs long over
RUN="$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
[ "${#RUN}" -eq 24 ] || stop "Could not write the note about the page's access."
save_note "$(jq -nc --arg name "$NAME" --arg scope "$SCOPE_NAME" --arg id "$ID" --arg had "$HAD" --arg asked "$ASKED" \
  --arg act "$ACT" --arg mode "$MODE" --argjson gated "$SENSITIVE" --argjson existed "$EXISTED" --arg uid "$COMPANY_UID" --arg mv "$MODE_VERSION" --argjson at "$(date +%s)" \
  '{name: $name, scope: $scope, had: $had, asked: $asked, do: $act, mode: $mode, gated: $gated, existed: $existed, at: $at}
   + (if $id != "" then {appId: $id} else {} end) + (if $uid != "" then {companyUid: $uid} else {} end)
   + (if $mv != "" then {modeVersion: $mv} else {} end)')"
say "$NAME: access now $HAD, will $ACT $MODE."
printf '%s\n' "$RUN"
