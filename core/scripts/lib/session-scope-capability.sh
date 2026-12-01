#!/usr/bin/env bash
# hq-core: public
# session-scope-capability.sh — mint/read workspace/sessions/<id>/scope-capability.json
#
# Sourced by core/scripts/hq-session.sh and .claude/hooks/mandatory-scope-authorizer.sh.
# Never execute directly.

session_scope_multi_company_enabled() {
  local root="${1:-}" primary="${2:-}" flag_script
  flag_script="$root/.codex/hooks/codex-explicit-path-flag.cjs"
  # This flag is a kill switch: absent local state is not an explicit false.
  # Keep this default-on branch local and cheap on the event path.
  [ -n "$root" ] && [ -n "$primary" ] && [ -n "${HOME:-}" ] \
    && [ -f "$root/core/scripts/hqd-hook-flag-cache-lib.sh" ] && [ -f "$flag_script" ] \
    || return 0
  if ! command -v hqd_hook_flag_state_for >/dev/null 2>&1 && [ -f "$root/core/scripts/hqd-hook-flag-cache-lib.sh" ]; then
    # shellcheck source=../hqd-hook-flag-cache-lib.sh
    . "$root/core/scripts/hqd-hook-flag-cache-lib.sh"
  fi
  if command -v hqd_hook_flag_state_for >/dev/null 2>&1; then
    hqd_hook_flag_state_for multi-company-session-lock hooks.multi-company-session-lock \
      "$flag_script" "$root" "$primary" "$primary"
    [ "${HQD_FLAG_STATE:-unknown}" != false ]
    return $?
  fi
  # The cache library is part of the live HQ tree. Missing it is a lookup error,
  # so keep the gate off instead of introducing uncached Node work on a hook.
  return 1
}

# session_scope_identity_is_valid <identity>
#   Identities become path segments; accept only a conservative portable set.
session_scope_identity_is_valid() {
  local identity="${1:-}"
  [ -n "$identity" ] || return 1
  case "$identity" in
    .|..|*[!A-Za-z0-9._-]*) return 1 ;;
  esac
  return 0
}

# session_scope_capability_path <root> <session_id> [agent_id]
#   Main thread retains the legacy path. A Task subagent gets a distinct path.
session_scope_capability_path() {
  local root="${1:-}" sid="${2:-}" aid="${3:-}"
  [ -n "$root" ] && session_scope_identity_is_valid "$sid" || return 1
  if [ -n "$aid" ]; then
    session_scope_identity_is_valid "$aid" || return 1
    printf '%s/workspace/sessions/%s/agents/%s/scope-capability.json' "$root" "$sid" "$aid"
  else
    printf '%s/workspace/sessions/%s/scope-capability.json' "$root" "$sid"
  fi
}

# session_scope_read <root> <session_id> [agent_id]
#   Print company_slug from the exact caller's capability, or empty if invalid.
session_scope_read() {
  local root="${1:-}" sid="${2:-}" aid="${3:-}" cap
  cap="$(session_scope_capability_path "$root" "$sid" "$aid")" || return 0
  [ -f "$cap" ] || return 0
  jq -sr --arg sid "$sid" --arg aid "$aid" \
    'if length == 1 and (.[0] | type) == "object" then .[0] else error("capability must contain one object") end | select(.session_id == $sid and (.agent_id // "") == $aid) | .company_slug // empty' \
    "$cap" 2>/dev/null || true
}

# session_scope_read_companies <root> <session_id> [agent_id]
# Print the ordered, validated lock set. Legacy capabilities remain singleton
# locks; malformed company_slugs fail closed instead of falling back to primary.
session_scope_read_companies() {
  local root="${1:-}" sid="${2:-}" aid="${3:-}" cap lock_info primary has_set result slug out=""
  local -a slugs
  cap="$(session_scope_capability_path "$root" "$sid" "$aid")" || return 0
  [ -f "$cap" ] || return 0
  lock_info="$(jq -ser --arg sid "$sid" --arg aid "$aid" '
      # A capability file must contain exactly one complete object.
      if length == 1 and (.[0] | type) == "object" then .[0]
      else error("capability must contain one object") end
      | select(.session_id == $sid and (.agent_id // "") == $aid)
    | if (.company_slug | type) != "string" or (.company_slug | test("^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$") | not) then error("invalid primary")
      elif has("company_slugs") then
        if (.company_slugs | type) == "array" and all(.company_slugs[]; type == "string" and test("^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$"))
          and (.company_slugs | length) > 0 and .company_slugs[0] == .company_slug
          and ((.company_slugs | unique | length) == (.company_slugs | length))
          and ((.company_slug == "personal" and (.company_slugs | length) == 1)
            or (.company_slugs | all(. != "personal"))) then
          [.company_slug, "true", (.company_slugs | join(","))] | @tsv
        else error("invalid company_slugs") end
      else [.company_slug, "false", .company_slug] | @tsv end
  ' "$cap" 2>/dev/null)" || return 0
  IFS="$(printf '\t')" read -r primary has_set result <<EOF
$lock_info
EOF
  case "$primary" in ''|*[!A-Za-z0-9_-]*) return 0 ;; esac
  IFS=, read -r -a slugs <<< "$result"
  # A singleton is identical whether the gate is on or off; skip the flag
  # client on the session-start hot path.
  if [ "${#slugs[@]}" -le 1 ]; then
    if [ "$primary" = personal ] || { [ -d "$root/companies/$primary" ] && [ ! -L "$root/companies/$primary" ]; }; then
      printf '%s\n' "$primary"
    fi
    return 0
  fi
  if [ "$has_set" != true ] || ! session_scope_multi_company_enabled "$root" "$primary"; then
    if [ "$primary" = personal ] || { [ -d "$root/companies/$primary" ] && [ ! -L "$root/companies/$primary" ]; }; then
      printf '%s\n' "$primary"
    fi
    return 0
  fi
  for slug in "${slugs[@]}"; do
    case "$slug" in ''|*[!a-zA-Z0-9_-]*) return 0 ;; esac
    if [ "$slug" = personal ] || { [ -d "$root/companies/$slug" ] && [ ! -L "$root/companies/$slug" ]; }; then
      case ",$out," in *",$slug,"*) ;; *) out="${out:+$out,}$slug" ;; esac
    fi
  done
  [ -n "$out" ] && printf '%s\n' "$out" | tr ',' '\n'
}

# session_scope_resolve_agent_company <root> <session_id> <agent_id> <session_company> <event>
#   Existing tuple bindings always win. Session metadata may bind a caller only
#   on SessionStart, when that agent has not been bound before.
session_scope_resolve_agent_company() {
  local root="${1:-}" sid="${2:-}" aid="${3:-}" session_company="${4:-}" event="${5:-}" bound_company=""
  bound_company="$(session_scope_read "$root" "$sid" "$aid")"
  if [ -n "$bound_company" ]; then
    printf '%s' "$bound_company"
  elif [ "$event" = "SessionStart" ]; then
    printf '%s' "$session_company"
  fi
}

session_scope_resolve_agent_companies() {
  local root="${1:-}" sid="${2:-}" aid="${3:-}" session_companies="${4:-}" event="${5:-}" bound=""
  bound="$(session_scope_read_companies "$root" "$sid" "$aid" 2>/dev/null || true)"
  if [ -n "$bound" ]; then
    printf '%s\n' "$bound"
  elif [ "$event" = "SessionStart" ] && [ -n "$session_companies" ]; then
    printf '%s\n' "$session_companies" | tr ',' '\n' | awk 'NF && !seen[$0]++'
  fi
}

# session_scope_clear <root> <session_id> [agent_id]
#   Remove the exact caller's capability. The authorizer reads the capability
#   before meta.yaml, so an unbind that only blanks meta.yaml leaves the old
#   company enforced while hq-session reports the session as unbound.
session_scope_clear() {
  local root="${1:-}" sid="${2:-}" aid="${3:-}" cap
  cap="$(session_scope_capability_path "$root" "$sid" "$aid")" || return 1
  rm -f "$cap"
}

# __session_scope_is_subset_of_parent <root> <session_id> <agent_id> <parent_companies_csv>
#   Returns 0 iff the caller's existing regular capability file holds a valid,
#   non-empty lock set whose every recorded slug (including every member of
#   company_slugs, regardless of feature-flag state) resolves cleanly and
#   appears in <parent_companies_csv>.
__session_scope_is_subset_of_parent() {
  local root="${1:-}" sid="${2:-}" aid="${3:-}" parent_csv="${4:-}" cap result slug
  local -a slugs
  [ -n "$parent_csv" ] || return 1
  cap="$(session_scope_capability_path "$root" "$sid" "$aid")" || return 1
  [ -f "$cap" ] && [ ! -L "$cap" ] || return 1
  result="$(jq -ser --arg sid "$sid" --arg aid "$aid" '
      if length == 1 and (.[0] | type) == "object" then .[0]
      else error("capability must contain one object") end
      | select(.session_id == $sid and (.agent_id // "") == $aid)
      | if (.company_slug | type) != "string" or (.company_slug | test("^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$") | not) then error("invalid primary")
        elif has("company_slugs") then
          if (.company_slugs | type) == "array" and all(.company_slugs[]; type == "string" and test("^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$"))
            and (.company_slugs | length) > 0 and .company_slugs[0] == .company_slug
            and ((.company_slugs | unique | length) == (.company_slugs | length))
            and ((.company_slug == "personal" and (.company_slugs | length) == 1)
              or (.company_slugs | all(. != "personal"))) then
            (.company_slugs | join(","))
          else error("invalid company_slugs") end
        else .company_slug end
    ' "$cap" 2>/dev/null)" || return 1
  [ -n "$result" ] || return 1
  IFS=, read -r -a slugs <<< "$result"
  [ "${#slugs[@]}" -gt 0 ] || return 1
  for slug in "${slugs[@]}"; do
    case "$slug" in ''|*[!A-Za-z0-9_-]*) return 1 ;; esac
    if [ "$slug" != personal ]; then
      [ -d "$root/companies/$slug" ] && [ ! -L "$root/companies/$slug" ] || return 1
    fi
    case ",$parent_csv," in
      *",$slug,"*) ;;
      *) return 1 ;;
    esac
  done
  return 0
}

# session_scope_inherit_parent <root> <session_id> <agent_id>
#   Pin a Task subagent's tuple to its parent's main-thread capability. Claude
#   Code fires no SessionStart for a Task subagent, so without this the tuple is
#   never minted and every company path is denied. The only source is the
#   parent's validated scope-capability.json: never meta.yaml or a resolver, so a
#   parent with no capability leaves the child unbound. Outside SubagentStart
#   (for example PreToolUse lazy inheritance in mandatory-scope-authorizer.sh),
#   any existing tuple file — valid or malformed — is left untouched so
#   malformed tuples fail closed. On SubagentStart (EVENT=SubagentStart or via
#   session_scope_inherit_parent_subagent_start), an existing regular tuple whose
#   lock set is a valid subset of the parent's stays untouched, while a missing,
#   wider, other-company, or stale/malformed regular tuple is overwritten with
#   the parent's lock set so the child never widens past its parent. Symlinks
#   and directories are never overwritten. Returns 0 only when it minted.
session_scope_inherit_parent() {
  local root="${1:-}" sid="${2:-}" aid="${3:-}"
  session_scope_identity_is_valid "$aid" || return 1
  session_scope_inherit_parent_session "$root" "$sid" "$aid" "$sid"
}

# session_scope_inherit_parent_subagent_start <root> <session_id> <agent_id>
#   Explicit SubagentStart entry point for option (a) overwrite: overwrites a
#   non-subset or stale regular child tuple with the parent's lock set.
session_scope_inherit_parent_subagent_start() {
  local root="${1:-}" sid="${2:-}" aid="${3:-}"
  session_scope_identity_is_valid "$aid" || return 1
  session_scope_inherit_parent_session "$root" "$sid" "$aid" "$sid" 1
}

# session_scope_inherit_parent_session <root> <session_id> <agent_id> <parent_session_id> [overwrite_non_subset]
#   Same rule for a child the host runs under its own session id and reports
#   with a parent session id (Grok, Codex threads): the child's tuple, with
#   <agent_id> empty for its main thread, is minted from the parent session's
#   main-thread capability only. A parent with no capability leaves the child
#   unbound, and the child never gains a company the parent does not hold.
#   When overwrite_non_subset=1 (or EVENT=SubagentStart), an existing regular
#   file whose validated lock set is a non-empty subset of the parent's stays
#   untouched, and any other regular file is overwritten with the parent's lock
#   set. Otherwise (PreToolUse and direct callers), an existing path is never
#   overwritten. Symlinks and directories are always refused.
session_scope_inherit_parent_session() {
  local root="${1:-}" sid="${2:-}" aid="${3:-}" psid="${4:-}" overwrite="${5:-0}" cap parent lock companies rc=1
  if [ "$overwrite" != "1" ] && [ "${EVENT:-}" = "SubagentStart" ]; then
    overwrite=1
  fi
  [ -n "$root" ] && session_scope_identity_is_valid "$sid" && session_scope_identity_is_valid "$psid" || return 1
  if [ -n "$aid" ]; then
    session_scope_identity_is_valid "$aid" || return 1
  else
    # A child's own main thread needs a parent other than itself.
    [ "$psid" != "$sid" ] || return 1
  fi
  cap="$(session_scope_capability_path "$root" "$sid" "$aid")" || return 1
  parent="$(session_scope_capability_path "$root" "$psid" "")" || return 1
  if [ "$overwrite" = "1" ]; then
    [ ! -L "$cap" ] && [ ! -d "$cap" ] || return 1
    if [ -e "$cap" ] && [ ! -f "$cap" ]; then
      return 1
    fi
  else
    [ ! -e "$cap" ] && [ ! -L "$cap" ] || return 1
  fi
  [ -d "$root/workspace/sessions/$psid" ] && [ ! -L "$root/workspace/sessions/$psid" ] \
    && [ -f "$parent" ] && [ ! -L "$parent" ] || return 1
  [ ! -L "$root/workspace/sessions/$sid" ] || return 1
  if [ -n "$aid" ]; then
    [ ! -L "$root/workspace/sessions/$sid/agents" ] && [ ! -L "$root/workspace/sessions/$sid/agents/$aid" ] || return 1
  fi
  companies="$(session_scope_read_companies "$root" "$psid" "" 2>/dev/null | awk 'NF' | paste -sd, - || true)"
  [ -n "$companies" ] || return 1
  if [ "$overwrite" = "1" ] && [ -f "$cap" ] && __session_scope_is_subset_of_parent "$root" "$sid" "$aid" "$companies"; then
    return 1
  fi
  mkdir -p "$root/workspace/sessions/$sid" 2>/dev/null || return 1
  lock="$root/workspace/sessions/$sid/.company-lock-set.lock"
  __session_scope_lock_acquire "$lock" || return 1
  # Repeat the link checks under the lock, after mkdir, so a folder swapped
  # for a symlink in between is still refused.
  if [ ! -L "$cap" ] && [ ! -d "$cap" ] \
    && { [ "$overwrite" = "1" ] && { [ ! -e "$cap" ] || [ -f "$cap" ]; } || [ ! -e "$cap" ]; } \
    && [ ! -L "$root/workspace/sessions/$sid" ] \
    && [ ! -L "$root/workspace/sessions/$psid" ] && [ ! -L "$parent" ] \
    && { [ -z "$aid" ] || { [ ! -L "$root/workspace/sessions/$sid/agents" ] \
      && [ ! -L "$root/workspace/sessions/$sid/agents/$aid" ]; }; }; then
    # Re-read under the lock: the parent may have changed since the check.
    companies="$(session_scope_read_companies "$root" "$psid" "" 2>/dev/null | awk 'NF' | paste -sd, - || true)"
    if [ -n "$companies" ] \
      && { [ ! -e "$cap" ] || { [ "$overwrite" = "1" ] && ! __session_scope_is_subset_of_parent "$root" "$sid" "$aid" "$companies"; }; } \
      && session_scope_mint_set "$root" "$sid" "$companies" "$aid"; then
      rc=0
    fi
  fi
  rm -rf -- "$lock"
  return "$rc"
}

# Per-session lock shared with hq-session.sh company lock-set updates
# (company_lock_update_acquire). Same mkdir protocol and stale-owner rule.
__session_scope_lock_acquire() {
  local lock="$1" owner tries=0
  while ! mkdir "$lock" 2>/dev/null; do
    owner="$(cat "$lock/pid" 2>/dev/null || true)"
    if [[ "$owner" =~ ^[0-9]+$ ]] && ! kill -0 "$owner" 2>/dev/null; then
      rm -rf -- "$lock" 2>/dev/null || true
      continue
    fi
    tries=$((tries + 1))
    [ "$tries" -lt 300 ] || { echo "session-scope-capability: timed out waiting for company lock update" >&2; return 1; }
    sleep 0.1
  done
  printf '%s\n' "$$" > "$lock/pid"
}

# session_scope_mint <root> <session_id> <company_slug> [agent_id]
#   Write scope-capability.json for the exact caller. Main-thread writes retain
#   the legacy shape/path for one-restart compatibility.
#   Automatic re-mints read and rewrite the capability under the session's
#   company lock, so a concurrent `hq-session.sh add company` cannot be
#   overwritten by a stale preserved set. session_scope_mint_set runs while
#   hq-session.sh already holds that lock and skips it.
session_scope_mint() {
  local root="${1:-}" sid="${2:-}" rc lock
  if [ "${__session_scope_mint_replace:-0}" = 1 ]; then
    __session_scope_mint_unlocked "$@"
    return
  fi
  [ -n "$root" ] && session_scope_identity_is_valid "$sid" || return 1
  mkdir -p "$root/workspace/sessions/$sid" || return 1
  lock="$root/workspace/sessions/$sid/.company-lock-set.lock"
  __session_scope_lock_acquire "$lock" || return 1
  rc=0
  __session_scope_mint_unlocked "$@" || rc=$?
  rm -rf -- "$lock"
  return "$rc"
}

__session_scope_mint_unlocked() {
  local root="${1:-}" sid="${2:-}" slug="${3:-}" aid="${4:-}"
  [ -n "$root" ] && session_scope_identity_is_valid "$sid" && [ -n "$slug" ] || return 1
  if [ -n "$aid" ]; then
    session_scope_identity_is_valid "$aid" || {
      echo "session-scope-capability: invalid agent_id" >&2
      return 1
    }
  fi

  case "$slug" in
    ''|*[!a-zA-Z0-9_-]*)
      echo "session-scope-capability: invalid company_slug: $slug" >&2
      return 1
      ;;
  esac

  local cap dir tmp minted_at existing_companies existing_count recorded_count existing_json same_primary has_set
  cap="$(session_scope_capability_path "$root" "$sid" "$aid")" || return 1
  dir="$(dirname "$cap")"
  mkdir -p "$dir" || return 1

  # Auto-bind and hook re-registration re-mint the primary company. Preserve a
  # previously validated capability only when the primary is unchanged, every
  # member still resolves to a real company directory, and the feature flag is
  # on. A changed primary or explicit false falls back to primary-only scope.
  # A malformed or incomplete same-primary set stays untouched and fail-closed.
  # session_scope_mint_set replaces the whole record with an explicit set, so it
  # sets __session_scope_mint_replace and skips the preservation path.
  existing_json=null
  same_primary=false
  if [ "${__session_scope_mint_replace:-0}" != 1 ] && [ -f "$cap" ] \
    && [ "$(session_scope_read "$root" "$sid" "$aid" 2>/dev/null || true)" = "$slug" ]; then
    same_primary=true
  fi
  if [ "$same_primary" = true ] && session_scope_multi_company_enabled "$root" "$slug"; then
    has_set="$(jq -r --arg sid "$sid" --arg aid "$aid" '
      select(.session_id == $sid and (.agent_id // "") == $aid) | has("company_slugs")
    ' "$cap" 2>/dev/null || true)"
    if [ "$has_set" = true ]; then
      existing_companies="$(session_scope_read_companies "$root" "$sid" "$aid" 2>/dev/null || true)"
      existing_count="$(printf '%s\n' "$existing_companies" | awk 'NF { count++ } END { print count + 0 }')"
      recorded_count="$(jq -er --arg sid "$sid" --arg aid "$aid" --arg slug "$slug" '
        select(.session_id == $sid and (.agent_id // "") == $aid and .company_slug == $slug
          and (.company_slugs | type) == "array")
        | .company_slugs | length
      ' "$cap" 2>/dev/null || true)"
      if [ -z "$recorded_count" ] || [ "$recorded_count" -lt 1 ] 2>/dev/null \
        || [ "$existing_count" != "$recorded_count" ]; then
        # Do not turn a malformed or incomplete set into a primary-only grant.
        # Explicit company changes use session_scope_mint_set with a new
        # primary; same-primary automatic re-mints leave the fail-closed record.
        return 1
      fi
      existing_json="$(jq -nc --arg companies "$existing_companies" '$companies | split("\n")')" || return 1
    fi
  fi

  minted_at="$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%S'Z')"
  tmp="$(mktemp)"
  jq -n \
    --arg sid "$sid" \
    --arg aid "$aid" \
    --arg slug "$slug" \
    --arg minted_at "$minted_at" \
    --argjson company_slugs "$existing_json" \
    '{session_id: $sid, company_slug: $slug, minted_at: $minted_at}
      + (if $aid == "" then {} else {agent_id: $aid} end)
      + (if $company_slugs == null then {} else {company_slugs: $company_slugs} end)' >"$tmp" \
    || { rm -f "$tmp"; return 1; }
  mv "$tmp" "$cap"
}

# session_scope_mint_set <root> <session_id> <comma-separated-slugs> [agent_id]
session_scope_mint_set() {
  local root="${1:-}" sid="${2:-}" slugs="${3:-}" aid="${4:-}" first rest slug json
  [ -n "$slugs" ] || return 1
  first="${slugs%%,*}"
  case "$first" in ''|*[!a-zA-Z0-9_-]*) return 1 ;; esac
  rest="${slugs#"$first"}"
  while [ -n "$rest" ]; do
    case "$rest" in ,*) rest="${rest#,}" ;; *) return 1 ;; esac
    slug="${rest%%,*}"
    case "$slug" in ''|*[!a-zA-Z0-9_-]*) return 1 ;; esac
    rest="${rest#"$slug"}"
    [ "$rest" = "$slug" ] && break
  done
  json="$(jq -nc --arg slugs "$slugs" '$slugs | split(",") | reduce .[] as $slug ([]; if index($slug) == null then . + [$slug] else . end)')" || return 1
  local __session_scope_mint_replace=1
  session_scope_mint "$root" "$sid" "$first" "$aid" || return 1
  local cap tmp minted_at
  cap="$(session_scope_capability_path "$root" "$sid" "$aid")" || return 1
  minted_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  tmp="$(mktemp)"
  jq --argjson slugs "$json" --arg minted_at "$minted_at" '.company_slugs=$slugs | .minted_at=$minted_at' "$cap" >"$tmp" || { rm -f "$tmp"; return 1; }
  mv "$tmp" "$cap"
}
