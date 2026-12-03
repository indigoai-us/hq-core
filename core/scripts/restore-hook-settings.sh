#!/bin/bash
# hq-core: public
# restore-hook-settings.sh — put release hook wiring back in settings.json.
#
# `hq rescue` three-way-merges .claude/settings.json and relocates "drift"
# into .claude/settings.local.json. When the pre-rescue hook objects are not
# byte-identical to the floor (timeout, extra doctor registrations, key
# order), that relocate:
#   1. treats the shipped master-hook.sh lines as user deletions and writes
#      empty event arrays into settings.json, and
#   2. copies those lines (plus any stray hook-gate entries) into
#      settings.local.json.
# Deleting the local hooks key then silently disables every hook.
# (feedback 2282 / update-hq v15.0.117 → v15.0.137)
#
# This healer:
#   - writes the ten canonical native hq-hook registrations into
#     settings.json (using the probed pinned engine or the absolute stable
#     path under ~/.hq/bin/hq-hook/stable/...), plus the shipped Stop waiter
#     hq-monitor-session-hook.sh wait (asyncRewake, timeout 86400)
#     (other keys, including env.PATH and permissions, are preserved). When
#     the CLI gives no answer, an event that already holds a current, valid
#     registration is kept as it is (see PROBE_STATE below)
#   - deletes the hooks key from settings.local.json (permissions/env stay)
#   - copies a boolean disableArtifact from settings.local.json into
#     settings.json (Claude does not honor a local override for this key;
#     the settings-override skill still writes local.json)
# Idempotent. python-free. Always exits 0 unless a rewrite could not be saved.
#
# Usage: restore-hook-settings.sh [HQ_ROOT]

HQ_ROOT="${1:-${CLAUDE_PROJECT_DIR:-$(pwd)}}"
CLAUDE_DIR="$HQ_ROOT/.claude"
BASE="$CLAUDE_DIR/settings.json"
LOCAL="$CLAUDE_DIR/settings.local.json"

[ -f "$BASE" ] || exit 0

if [ -f "$HQ_ROOT/core/scripts/hook-lib.sh" ]; then
  . "$HQ_ROOT/core/scripts/hook-lib.sh" 2>/dev/null
else
  HQ_LIB_JQ="$(command -v jq 2>/dev/null || true)"
  HQ_LIB_NODE="$(command -v node 2>/dev/null || true)"
fi

EVENTS='["PreToolUse","PostToolUse","PreCompact","Stop","SessionStart","UserPromptSubmit","Notification","SubagentStart","SubagentStop","SessionEnd"]'

# The CLI resolves the scoped, fresh, default-off flag and pins the installed
# engine offline. Old CLIs, a disabled flag or missing package retain bash.
# The probe runs under a time limit so a hung hq cannot stall /update-hq; a
# probe that times out also keeps bash. It runs from the HQ root so the CLI
# reads that root's scoped flag, and as its own process group (set -m) so a
# timeout also stops anything hq started. The function body is a subshell, so
# set -m does not leak into the healer.
probe_engine() (
  out="" pid="" ticks=0 limit="${HQ_HOOK_ENGINE_PROBE_TIMEOUT:-15}"
  case "$limit" in '' | *[!0-9]*) limit=15 ;; esac
  out="$(mktemp "${TMPDIR:-/tmp}/hq-engine-probe.XXXXXX" 2>/dev/null)" || return 1
  # Job-control notices ("[1]+ Done") go to stderr; keep them out of the heal output.
  exec 2>/dev/null
  set -m
  (cd "$HQ_ROOT" 2>/dev/null && exec hq core hook-engine-path --for-registration) >"$out" 2>/dev/null </dev/null &
  pid=$!
  # The probe's group no longer gets the terminal's Ctrl-C; pass it on.
  # (Best effort on Windows, where native children may outlive the group kill.)
  trap 'kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null; rm -f "$out"; exit 130' INT TERM HUP
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$ticks" -ge $((limit * 10)) ]; then
      kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null
      sleep 0.2
      kill -KILL -- "-$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
      rm -f "$out"
      return 2
    fi
    sleep 0.1
    ticks=$((ticks + 1))
  done
  if wait "$pid"; then cat "$out"; rm -f "$out"; return 0; fi
  rm -f "$out"
  return 1
)

# Only the engine hq-cli pins is accepted:
# <home>/.hq/bin/hq-hook/<semver>/{hq-hook,hq-hook.exe,hq-hook.app/Contents/MacOS/hq-hook}.
# Any other path the probe prints (/bin/sh, a script elsewhere) keeps bash.
# A <home> other than this shell's is accepted with a warning. This shell's
# home follows the CLI's os.homedir(): HOME, plus USERPROFILE on Windows,
# where Git Bash's HOME can differ. cygpath maps native paths to one form.
# HOME=/ gives an empty prefix. Same rules as hqad_classify_exec.
engine_is_pinned() {
  local p="$1" prefix rest ver bin cand home ok=1
  [ -n "$p" ] || return 1
  case "$p" in *$'\n'* | *$'\r'*) return 1 ;; esac
  if command -v cygpath >/dev/null 2>&1; then
    p="$(cygpath -u "$p" 2>/dev/null)" || return 1
  fi
  case "$p" in /*/.hq/bin/hq-hook/* | /.hq/bin/hq-hook/*) ;; *) return 1 ;; esac
  case "$p/" in */../* | */./* | *//*) return 1 ;; esac
  prefix="${p%%/.hq/bin/hq-hook/*}"
  for cand in "${HOME:-}" "$( { command -v cygpath >/dev/null 2>&1 && [ -n "${USERPROFILE:-}" ] && cygpath -u "$USERPROFILE"; } 2>/dev/null)"; do
    [ -n "$cand" ] || continue
    home="$cand"
    if command -v cygpath >/dev/null 2>&1; then home="$(cygpath -u "$home" 2>/dev/null)" || continue; fi
    while [ -n "$home" ] && [ "${home%/}" != "$home" ]; do home="${home%/}"; done
    if [ -z "$home" ]; then
      [ -z "$prefix" ] && ok=0
    elif [ -n "$prefix" ] && { [ "$prefix" = "$home" ] || [ "$prefix" -ef "$home" ]; }; then
      ok=0
    fi
    [ "$ok" -eq 0 ] && break
  done
  rest="${p#"$prefix"/.hq/bin/hq-hook/}"
  ver="${rest%%/*}"
  bin="${rest#*/}"
  [ "$ver" != "$rest" ] || return 1
  printf '%s\n' "$ver" | grep -Eq '^(stable|[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?)$' || return 1
  case "$bin" in hq-hook | hq-hook.exe | hq-hook.app/Contents/MacOS/hq-hook) ;; *) return 1 ;; esac
  # The CLI printed its own pin, so a pinned layout under another home is
  # still the engine. The adapters accept it the same way; warn so the split
  # is visible.
  [ "$ok" -eq 0 ] || echo "WARN: hook engine $1 is not under this HOME; registering it anyway." >&2
  return 0
}

# On Windows (Git Bash / MSYS / Cygwin), resolve the absolute stable hq-hook.exe
# path when no pinned engine was verified on disk, because Windows Claude Code
# cannot run the POSIX `sh -c` portable wrapper.
default_windows_stable_engine() {
  local base_home="${HOME:-}"
  if command -v cygpath >/dev/null 2>&1; then
    if [ -n "${USERPROFILE:-}" ]; then
      base_home="$(cygpath -w "$USERPROFILE" 2>/dev/null || printf '%s' "$USERPROFILE")"
    elif [ -n "$base_home" ]; then
      base_home="$(cygpath -w "$base_home" 2>/dev/null || printf '%s' "$base_home")"
    fi
    base_home="${base_home%\\}"
    base_home="${base_home%/}"
    [ -n "$base_home" ] || return 1
    printf '%s\\.hq\\bin\\hq-hook\\stable\\hq-hook.exe\n' "$base_home"
    return 0
  fi
  return 1
}

# PROBE_STATE says what the CLI answered:
#   on      - it printed a pinned engine that exists (the launcher flag is on):
#             every event gets that engine;
#   off     - it answered no (flag off or unset; the CLI does not tell them
#             apart): the fail-safe, every event gets the portable form;
#   unknown - no hq on PATH, the probe timed out, or it printed a path that is
#             not a pinned engine. With no answer from the CLI, an event that
#             already holds a current, valid HQ registration is left as it is,
#             so a choice hq reindex made per event is not flattened; any other
#             event gets the portable form.
ENGINE=""
PROBE_STATE=unknown
if command -v hq >/dev/null 2>&1; then
  probe_rc=0
  ENGINE="$(probe_engine)" || probe_rc=$?
  [ "$probe_rc" -eq 1 ] && PROBE_STATE=off
  [ "$probe_rc" -eq 0 ] || ENGINE=""
fi
if [ -n "$ENGINE" ] && [ -f "$ENGINE" ] && engine_is_pinned "$ENGINE"; then
  PROBE_STATE=on
else
  ENGINE=""
fi
WIN_FALLBACK=0
if [ -z "$ENGINE" ] && command -v cygpath >/dev/null 2>&1; then
  ENGINE="$(default_windows_stable_engine)" || ENGINE=""
  [ -n "$ENGINE" ] && WIN_FALLBACK=1
fi
# The root argument must be spelled the way hq reindex spells it:
# launcherRoot(fs.realpathSync(path.resolve(root))) in hq-cli. The CLI
# recognizes its own entries by that exact token, so any other spelling would
# stop a later reindex from recognizing them. When Node is present the
# same expression runs here, so drive-letter and directory case, 8.3 names and
# spaces come out exactly as the CLI spells them (Git Bash converts the
# argument the same way it does for hq). Without Node the shell fallback
# approximates it (HQ_HOOK_ROOT_RESOLVER=shell forces it for tests). The CLI
# prints native Windows paths; jq/Node keep them as JSON strings.
ENGINE_ROOT="$HQ_ROOT"
ROOT_NODE="$(command -v node 2>/dev/null || true)"
[ "${HQ_HOOK_ROOT_RESOLVER:-}" = shell ] && ROOT_NODE=""
if [ -n "$ROOT_NODE" ]; then
  ENGINE_ROOT="$("$ROOT_NODE" -e '
    const fs = require("fs"), path = require("path");
    const real = fs.realpathSync(path.resolve(process.argv[1]));
    const trimmed = real.replace(/[\\/]+$/, "");
    process.stdout.write(trimmed === "" || /^[A-Za-z]:$/.test(trimmed) ? real : trimmed);
  ' "$HQ_ROOT" 2>/dev/null)" || ENGINE_ROOT=""
else
  ENGINE_ROOT="$(cd "$HQ_ROOT" 2>/dev/null && pwd -P)" || ENGINE_ROOT=""
  if [ -n "$ENGINE_ROOT" ] && command -v cygpath >/dev/null 2>&1; then
    ENGINE_ROOT="$(cygpath -w "$ENGINE_ROOT")"
  fi
  while :; do
    case "$ENGINE_ROOT" in
      / | [A-Za-z]:[\\/]) break ;;
      */ | *\\) ENGINE_ROOT="${ENGINE_ROOT%?}" ;;
      *) break ;;
    esac
  done
fi
[ -n "$ENGINE_ROOT" ] || ENGINE_ROOT="$HQ_ROOT"

# KEEP_CURRENT=1 (PROBE_STATE unknown) lets an event keep an entry that is
# already a current HQ registration. OK_ENGINES lists the existing pinned
# engine commands that may be kept: each must be an executable file in the
# pinned layout under ~/.hq/bin/hq-hook/ (engine_is_pinned). A pinned entry
# whose engine file is gone is replaced, so Claude never runs a missing path.
# On Windows the fallback is the absolute stable .exe, because Windows Claude
# Code cannot run the POSIX sh -c wrapper, so nothing is kept there.
KEEP_CURRENT=0
[ "$PROBE_STATE" = unknown ] && [ "$WIN_FALLBACK" -eq 0 ] && KEEP_CURRENT=1
OK_ENGINES='[]'
if [ "$KEEP_CURRENT" -eq 1 ]; then
  CANDIDATES=""
  if [ -n "${HQ_LIB_JQ:-}" ] && [ "${HQ_HOOK_ENGINE:-}" != "node" ]; then
    CANDIDATES="$("$HQ_LIB_JQ" -r '[(.hooks // {}) | objects | .[] | arrays | .[] | objects | .hooks // [] | arrays | .[] | objects | select((.args | type) == "array") | .command | strings] | unique | .[]' "$BASE" 2>/dev/null)" || CANDIDATES=""
  elif [ -n "${HQ_LIB_NODE:-}" ]; then
    CANDIDATES="$("$HQ_LIB_NODE" -e '
      const fs = require("fs");
      let d; try { d = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); } catch (e) { process.exit(0); }
      const out = new Set();
      const hooks = d && typeof d.hooks === "object" && !Array.isArray(d.hooks) ? d.hooks : {};
      for (const groups of Object.values(hooks)) {
        if (!Array.isArray(groups)) continue;
        for (const g of groups) for (const h of (g && Array.isArray(g.hooks) ? g.hooks : [])) {
          if (h && Array.isArray(h.args) && typeof h.command === "string") out.add(h.command);
        }
      }
      process.stdout.write([...out].join("\n"));
    ' "$BASE" 2>/dev/null)" || CANDIDATES=""
  fi
  OK_LIST=""
  while IFS= read -r cand; do
    [ -n "$cand" ] || continue
    if [ -f "$cand" ] && [ -x "$cand" ] && engine_is_pinned "$cand" 2>/dev/null; then
      OK_LIST="$OK_LIST$cand"$'\n'
    fi
  done <<EOF
$CANDIDATES
EOF
  if [ -n "$OK_LIST" ]; then
    if [ -n "${HQ_LIB_JQ:-}" ]; then
      OK_ENGINES="$(printf '%s' "$OK_LIST" | "$HQ_LIB_JQ" -R -s 'split("\n") | map(select(length > 0))')" || OK_ENGINES='[]'
    elif [ -n "${HQ_LIB_NODE:-}" ]; then
      OK_ENGINES="$(printf '%s' "$OK_LIST" | "$HQ_LIB_NODE" -e 'let s="";process.stdin.on("data",c=>s+=c).on("end",()=>process.stdout.write(JSON.stringify(s.split("\n").filter(Boolean))))')" || OK_ENGINES='[]'
    fi
  fi
fi

# When no pinned engine was verified on disk, emit the same fail-closed portable
# sh -c wrapper shipped in .claude/settings.json (exits 2 if hq-hook is absent,
# rather than writing a missing exec path that Claude treats as non-blocking).
JQ_CANON='
def portable_cmd($e):
  "env BASH_ENV=/dev/null sh -c \u0027h=\"$HOME/.hq/bin/hq-hook/stable/hq-hook.app/Contents/MacOS/hq-hook\"; [ -x \"$h\" ] || h=\"$HOME/.hq/bin/hq-hook/stable/hq-hook\"; [ -x \"$h\" ] || { echo \"hq-hook not found under $HOME/.hq/bin/hq-hook/stable - run: hq reindex --repo-root \\\"$CLAUDE_PROJECT_DIR\\\"\" >&2; exit 2; }; exec \"$h\" run --host claude " + $e + " --hq-root \"$CLAUDE_PROJECT_DIR\"\u0027";
def hook_with($eng; $e):
  if ($eng | length) > 0 then
    {hooks: ([{
      type: "command",
      command: $eng,
      args: ["run","--host","claude",$e,"--hq-root",$root],
      timeout: 300
    }])}
  else
    {hooks: ([{
      type: "command",
      command: portable_cmd($e),
      timeout: 300
    }])}
  end;
def master_hook($e): hook_with($engine; $e);
def stop_waiter:
  {hooks:[{
    type: "command",
    command: "env BASH_ENV=/dev/null bash \"$CLAUDE_PROJECT_DIR/.claude/hooks/hq-monitor-session-hook.sh\" wait",
    asyncRewake: true,
    timeout: 86400
  }]};
def event_with($eng; $e):
  if $e == "Stop" then [stop_waiter, hook_with($eng; $e)] else [hook_with($eng; $e)] end;
def canonical_event($e): event_with($engine; $e);
# An event is kept only when it is exactly what this script writes for it: the
# portable form, or a pinned engine from the keep list with the args
# ["run","--host","claude",$e,"--hq-root",<this root>] (the form hq reindex
# writes). Any other field (matcher, async, another timeout or root, an extra
# entry, a changed Stop waiter) means the event is rewritten.
def keepable($g; $e):
  $g == event_with(""; $e) or any($ok[]; . as $p | $g == event_with($p; $e));
def restore:
  ((.hooks // {}) | if type == "object" then . else {} end) as $orig
  | .hooks = (reduce $events[] as $e ({};
      .[$e] = (if $keep == "1" and keepable($orig[$e]; $e) then $orig[$e] else canonical_event($e) end)));
'

NODE_PROG='
const fs = require("fs");
const [file, mode, engine, root, keep, okJson] = process.argv.slice(1);
let ok = []; try { ok = JSON.parse(okJson || "[]"); } catch (e) { ok = []; }
if (!Array.isArray(ok)) ok = [];
const EVENTS = ["PreToolUse","PostToolUse","PreCompact","Stop","SessionStart","UserPromptSubmit","Notification","SubagentStart","SubagentStop","SessionEnd"];
const portableCmd = (e) => "env BASH_ENV=/dev/null sh -c \x27h=\"$HOME/.hq/bin/hq-hook/stable/hq-hook.app/Contents/MacOS/hq-hook\"; [ -x \"$h\" ] || h=\"$HOME/.hq/bin/hq-hook/stable/hq-hook\"; [ -x \"$h\" ] || { echo \"hq-hook not found under $HOME/.hq/bin/hq-hook/stable - run: hq reindex --repo-root \\\"$CLAUDE_PROJECT_DIR\\\"\" >&2; exit 2; }; exec \"$h\" run --host claude " + e + " --hq-root \"$CLAUDE_PROJECT_DIR\"\x27";
const hookWith = (eng, e) => eng
  ? ({hooks:[{
      type: "command",
      command: eng,
      args: ["run", "--host", "claude", e, "--hq-root", root],
      timeout: 300
    }]})
  : ({hooks:[{
      type: "command",
      command: portableCmd(e),
      timeout: 300
    }]});
const masterHook = (e) => hookWith(engine, e);
const stopWaiter = {hooks:[{
  type: "command",
  command: "env BASH_ENV=/dev/null bash \"$CLAUDE_PROJECT_DIR/.claude/hooks/hq-monitor-session-hook.sh\" wait",
  asyncRewake: true,
  timeout: 86400
}]};
const eventWith = (eng, e) => e === "Stop" ? [stopWaiter, hookWith(eng, e)] : [hookWith(eng, e)];
const canonicalEvent = (e) => eventWith(engine, e);
const isObj = (v) => v !== null && typeof v === "object" && !Array.isArray(v);
// Structural equality with object keys in any order, as jq == compares.
const same = (a, b) => {
  if (Array.isArray(a) || Array.isArray(b)) {
    return Array.isArray(a) && Array.isArray(b) && a.length === b.length && a.every((x, i) => same(x, b[i]));
  }
  if (isObj(a) || isObj(b)) {
    if (!isObj(a) || !isObj(b)) return false;
    const ka = Object.keys(a), kb = Object.keys(b);
    return ka.length === kb.length && ka.every((k) => Object.prototype.hasOwnProperty.call(b, k) && same(a[k], b[k]));
  }
  return a === b;
};
// An event is kept only when it is exactly what this script writes for it:
// the portable form, or a pinned engine from the keep list with this root.
const keepable = (g, e) => same(g, eventWith("", e)) || ok.some((p) => same(g, eventWith(p, e)));
const restoredHooks = (orig) => {
  const h = {};
  for (const e of EVENTS) {
    h[e] = keep === "1" && isObj(orig) && keepable(orig[e], e) ? orig[e] : canonicalEvent(e);
  }
  return h;
};
let d; try { d = JSON.parse(fs.readFileSync(file, "utf8")); } catch (e) { process.exit(1); }
if (!d || typeof d !== "object" || Array.isArray(d)) process.exit(1);
if (mode === "local") {
  if (!Object.prototype.hasOwnProperty.call(d, "hooks")) { process.stdout.write("unchanged"); process.exit(0); }
  delete d.hooks;
  process.stdout.write(JSON.stringify(d, null, 2) + "\n");
  process.exit(0);
}
const before = JSON.stringify(d);
d.hooks = restoredHooks(d.hooks);
if (JSON.stringify(d) === before) { process.stdout.write("unchanged"); process.exit(0); }
process.stdout.write(JSON.stringify(d, null, 2) + "\n");
'

NODE_ARTIFACT_PROG='
const fs = require("fs");
const [baseFile, localFile] = process.argv.slice(1);
let base, local;
try { base = JSON.parse(fs.readFileSync(baseFile, "utf8")); } catch (e) { process.exit(1); }
try { local = JSON.parse(fs.readFileSync(localFile, "utf8")); } catch (e) { process.stdout.write("unchanged"); process.exit(0); }
if (!base || typeof base !== "object" || Array.isArray(base)) process.exit(1);
if (!local || typeof local !== "object" || Array.isArray(local)) { process.stdout.write("unchanged"); process.exit(0); }
if (!Object.prototype.hasOwnProperty.call(local, "disableArtifact")) { process.stdout.write("unchanged"); process.exit(0); }
const d = local.disableArtifact;
if (d !== true && d !== false) { process.stdout.write("unchanged"); process.exit(0); }
if (base.disableArtifact === d) { process.stdout.write("unchanged"); process.exit(0); }
base.disableArtifact = d;
process.stdout.write(JSON.stringify(base, null, 2) + "\n");
'

rewrite_base() {
  if [ -n "${HQ_LIB_JQ:-}" ] && [ "${HQ_HOOK_ENGINE:-}" != "node" ]; then
    "$HQ_LIB_JQ" -r --argjson events "$EVENTS" --arg engine "$ENGINE" --arg root "$ENGINE_ROOT" \
      --arg keep "$KEEP_CURRENT" --argjson ok "$OK_ENGINES" "$JQ_CANON"'
      restore as $next
      | if . == $next then "unchanged" else $next end
    ' "$BASE" 2>/dev/null
  elif [ -n "${HQ_LIB_NODE:-}" ]; then
    "$HQ_LIB_NODE" -e "$NODE_PROG" "$BASE" base "$ENGINE" "$ENGINE_ROOT" "$KEEP_CURRENT" "$OK_ENGINES" 2>/dev/null
  fi
}

rewrite_local() {
  if [ -n "${HQ_LIB_JQ:-}" ] && [ "${HQ_HOOK_ENGINE:-}" != "node" ]; then
    "$HQ_LIB_JQ" -r '
      if has("hooks") then del(.hooks) else "unchanged" end
    ' "$LOCAL" 2>/dev/null
  elif [ -n "${HQ_LIB_NODE:-}" ]; then
    "$HQ_LIB_NODE" -e "$NODE_PROG" "$LOCAL" local 2>/dev/null
  fi
}

# Claude does not apply settings.local.json disableArtifact over the
# shipped settings.json key. Copy a boolean from local so the documented
# settings-override path survives /update-hq.
rewrite_artifact() {
  [ -f "$LOCAL" ] || { echo "unchanged"; return 0; }
  if [ -n "${HQ_LIB_JQ:-}" ] && [ "${HQ_HOOK_ENGINE:-}" != "node" ]; then
    "$HQ_LIB_JQ" -r --slurpfile local "$LOCAL" '
      ($local[0] | if type == "object" and has("disableArtifact") then .disableArtifact else null end) as $d
      | if ($d == true or $d == false) and .disableArtifact != $d
        then .disableArtifact = $d
        else "unchanged" end
    ' "$BASE" 2>/dev/null
  elif [ -n "${HQ_LIB_NODE:-}" ]; then
    "$HQ_LIB_NODE" -e "$NODE_ARTIFACT_PROG" "$BASE" "$LOCAL" 2>/dev/null
  fi
}

write_atomic() {
  local dest="$1" body="$2"
  local tmp="$dest.hq-restore-tmp.$$"
  if printf '%s\n' "$body" > "$tmp" 2>/dev/null && mv "$tmp" "$dest" 2>/dev/null; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null
  return 1
}

CHANGED=0
# The PID suffix keeps two heals within the same second from sharing a backup dir.
STAMP="$(date -u +%Y%m%dT%H%M%SZ 2>/dev/null || echo now)-$$"
BACKUP_DIR="$HQ_ROOT/workspace/.hq-update-check/settings-backups/$STAMP"

BASE_OUT="$(rewrite_base)"
[ -n "$BASE_OUT" ] || { echo "restore-hook-settings: could not parse .claude/settings.json" >&2; exit 1; }
if [ "$BASE_OUT" != "unchanged" ]; then
  mkdir -p "$BACKUP_DIR" 2>/dev/null || true
  cp -p "$BASE" "$BACKUP_DIR/settings.json" 2>/dev/null || true
  if write_atomic "$BASE" "$BASE_OUT"; then
    if [ -n "$ENGINE" ]; then
      echo "registered the pinned hook engine for the ten hook events in .claude/settings.json"
    else
      echo "restored canonical hq-hook registrations in .claude/settings.json"
    fi
    CHANGED=1
  else
    echo "restore-hook-settings: could not write .claude/settings.json" >&2
    exit 1
  fi
fi

if [ -f "$LOCAL" ]; then
  LOCAL_OUT="$(rewrite_local)"
  [ -n "$LOCAL_OUT" ] || { echo "restore-hook-settings: could not parse .claude/settings.local.json" >&2; exit 1; }
  if [ "$LOCAL_OUT" != "unchanged" ]; then
    mkdir -p "$BACKUP_DIR" 2>/dev/null || true
    cp -p "$LOCAL" "$BACKUP_DIR/settings.local.json" 2>/dev/null || true
    if write_atomic "$LOCAL" "$LOCAL_OUT"; then
      echo "removed hooks key from .claude/settings.local.json (permissions and env preserved)"
      CHANGED=1
    else
      echo "restore-hook-settings: could not write .claude/settings.local.json" >&2
      exit 1
    fi
  fi
fi

ART_OUT="$(rewrite_artifact)"
if [ -n "$ART_OUT" ] && [ "$ART_OUT" != "unchanged" ]; then
  mkdir -p "$BACKUP_DIR" 2>/dev/null || true
  cp -p "$BASE" "$BACKUP_DIR/settings.json" 2>/dev/null || true
  if write_atomic "$BASE" "$ART_OUT"; then
    echo "applied disableArtifact override from .claude/settings.local.json"
    CHANGED=1
  else
    echo "restore-hook-settings: could not write .claude/settings.json" >&2
    exit 1
  fi
fi

[ "$CHANGED" -eq 1 ] || true
exit 0
