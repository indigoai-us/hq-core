#!/usr/bin/env bash
# restore-hook-settings.sh on a settings file whose events use different
# current HQ registrations (pinned engine on some, portable sh -c on others).
#
# - When the CLI gives no answer (no hq, a timed-out probe, or a printed path
#   that is not a pinned engine), each event that already holds a valid HQ
#   registration is kept: the mixed file comes back byte-identical.
# - A pinned entry is kept only when its engine file exists and sits in the
#   pinned layout under ~/.hq/bin/hq-hook/. Otherwise that event gets the
#   portable form.
# - Legacy master-hook.sh and removed launcher-argv entries are replaced.
# - An explicit "no" from the CLI (flag off) is the fail-safe: every event gets
#   the portable form. "on" gives every event the pinned engine.
# - permissions.defaultMode and other keys are never touched.
# Runs in both JSON backends (jq, node).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SCRIPT="$ROOT/core/scripts/restore-hook-settings.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" USERPROFILE="$TMP/home"
mkdir -p "$HOME" "$TMP/bin"

PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok   [$1]"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL [$1]: ${2:-}"; }

IS_WINDOWS=0
case "$(uname -s 2>/dev/null || true)" in
  MINGW*|MSYS*|CYGWIN*) IS_WINDOWS=1 ;;
esac

if [ "$IS_WINDOWS" = 1 ]; then
  PIN="$HOME/.hq/bin/hq-hook/1.2.3/hq-hook.exe"
  FOREIGN="$TMP/elsewhere/hq-hook.exe"
else
  PIN="$HOME/.hq/bin/hq-hook/1.2.3/hq-hook"
  FOREIGN="$TMP/elsewhere/hq-hook"
fi
mkdir -p "$(dirname "$PIN")"
printf '#!/bin/sh\nexit 0\n' > "$PIN"; chmod +x "$PIN"
# A real executable outside the pinned layout: never kept.
mkdir -p "$(dirname "$FOREIGN")"
printf '#!/bin/sh\nexit 0\n' > "$FOREIGN"; chmod +x "$FOREIGN"
PIN_NATIVE="$PIN"
FOREIGN_NATIVE="$FOREIGN"
if [ "$IS_WINDOWS" = 1 ] && command -v cygpath >/dev/null 2>&1; then
  PIN_NATIVE="$(cygpath -w "$PIN")"
  FOREIGN_NATIVE="$(cygpath -w "$FOREIGN")"
fi

# Stub hq: HQ_TEST_MODE=on prints the pin, off exits 1 (flag off or unset),
# none prints a path that is not a pinned engine (no usable answer).
cat > "$TMP/bin/hq" <<'STUB'
#!/usr/bin/env bash
[ "$*" = 'core hook-engine-path --for-registration' ] || exit 3
case "${HQ_TEST_MODE:-none}" in
  on) printf '%s\n' "$HQ_TEST_PIN" ;;
  off) exit 1 ;;
  *) echo /bin/sh ;;
esac
STUB
chmod +x "$TMP/bin/hq"
# A PATH directory with jq and node but no hq.
NOHQ_BIN="$TMP/nohq-bin"
mkdir -p "$NOHQ_BIN"
ln -s "$(command -v jq)" "$NOHQ_BIN/jq" 2>/dev/null || cp "$(command -v jq)" "$NOHQ_BIN/jq"
ln -s "$(command -v node)" "$NOHQ_BIN/node" 2>/dev/null || cp "$(command -v node)" "$NOHQ_BIN/node"
export PATH="$TMP/bin:$PATH" HQ_TEST_PIN="$PIN_NATIVE"

run_restore() { # backend mode fixture
  HQ_HOOK_ENGINE="$1" HQ_TEST_MODE="$2" bash "$SCRIPT" "$3"
}

count_pinned() { jq --arg pin "$2" '[.hooks[][] .hooks[] | select(.command == $pin and (.args | type) == "array")] | length' "$1"; }
count_portable() {
  if [ "$IS_WINDOWS" = 1 ]; then
    jq '[.hooks[][] .hooks[] | select((.args | type) == "array" and (.command | contains("hq-hook\\stable\\hq-hook.exe")))] | length' "$1"
  else
    jq '[.hooks[][] .hooks[] | select((has("args") | not) and (.command | contains("hq-hook/stable/")) and (.command | contains("exit 2")))] | length' "$1"
  fi
}

for backend in jq node; do
  F="$TMP/$backend"
  mkdir -p "$F/.claude"
  # The --hq-root token hq reindex writes: the resolved real path.
  FR="$(cd "$F" && pwd -P)"
  if [ "$IS_WINDOWS" = 1 ] && command -v cygpath >/dev/null 2>&1; then
    FR="$(cygpath -w "$FR")"
  fi
  printf '%s\n' '{"hooks":{}}' > "$F/.claude/settings.json"
  run_restore "$backend" off "$F" >/dev/null
  [ "$(count_portable "$F/.claude/settings.json")" = 10 ] \
    || { fail "$backend: portable seed" "$(jq -c '.hooks.PreToolUse' "$F/.claude/settings.json")"; continue; }
  PORTABLE="$TMP/$backend-portable.json"
  cp "$F/.claude/settings.json" "$PORTABLE"

  # Mixed layout: PreToolUse and SessionStart on the pinned engine, the rest
  # portable, plus permissions.defaultMode and env that must survive.
  jq --arg pin "$PIN_NATIVE" --arg root "$FR" '
    .permissions = {"defaultMode":"plan","allow":["Bash(ls)"]}
    | .env = {"KEEP":"yes"}
    | .hooks.PreToolUse = [{"hooks":[{"type":"command","command":$pin,"args":["run","--host","claude","PreToolUse","--hq-root",$root],"timeout":300}]}]
    | .hooks.SessionStart = [{"hooks":[{"type":"command","command":$pin,"args":["run","--host","claude","SessionStart","--hq-root",$root],"timeout":300}]}]
  ' "$PORTABLE" | tr -d '\r' > "$TMP/$backend-mixed.json"
  MIXED="$TMP/$backend-mixed.json"

  # On Windows, restore-hook-settings.sh intentionally sets WIN_FALLBACK=1 and
  # KEEP_CURRENT=0 (Windows Claude Code cannot run the POSIX sh -c wrapper), so
  # verify the Windows stable-exe fallback, flag-on pin, and key preservation,
  # and skip the POSIX-only KEEP_CURRENT=1 mixed-layout assertions.
  if [ "$IS_WINDOWS" = 1 ]; then
    cp "$MIXED" "$F/.claude/settings.json"
    run_restore "$backend" none "$F" >/dev/null
    if [ "$(count_portable "$F/.claude/settings.json")" = 10 ] && [ "$(count_pinned "$F/.claude/settings.json" "$PIN_NATIVE")" = 0 ] \
       && jq -e '.permissions.defaultMode == "plan" and .permissions.allow == ["Bash(ls)"] and .env.KEEP == "yes"' "$F/.claude/settings.json" >/dev/null; then
      ok "$backend: windows WIN_FALLBACK=1 writes stable hq-hook.exe on unknown probe, defaultMode untouched"
    else
      fail "$backend: windows unknown probe fallback" "$(jq -c '.hooks.PreToolUse' "$F/.claude/settings.json")"
    fi

    cp "$MIXED" "$F/.claude/settings.json"
    run_restore "$backend" off "$F" >/dev/null
    if [ "$(count_portable "$F/.claude/settings.json")" = 10 ] && [ "$(count_pinned "$F/.claude/settings.json" "$PIN_NATIVE")" = 0 ] \
       && jq -e '.permissions.defaultMode == "plan" and .permissions.allow == ["Bash(ls)"] and .env.KEEP == "yes"' "$F/.claude/settings.json" >/dev/null; then
      ok "$backend: windows flag off writes stable hq-hook.exe, defaultMode untouched"
    else
      fail "$backend: windows flag off fallback" "$(jq -c '.hooks.PreToolUse' "$F/.claude/settings.json")"
    fi

    cp "$MIXED" "$F/.claude/settings.json"
    run_restore "$backend" on "$F" >/dev/null
    if [ "$(count_pinned "$F/.claude/settings.json" "$PIN_NATIVE")" = 10 ] \
       && jq -e '.permissions.defaultMode == "plan"' "$F/.claude/settings.json" >/dev/null; then
      ok "$backend: windows flag on registers pinned hq-hook.exe, defaultMode untouched"
    else
      fail "$backend: windows flag on" "$(jq -c '.hooks.PostToolUse' "$F/.claude/settings.json")"
    fi
    continue
  fi

  # 1. No usable CLI answer: the mixed file comes back byte-identical.
  cp "$MIXED" "$F/.claude/settings.json"
  out="$(run_restore "$backend" none "$F")"
  if cmp -s "$MIXED" "$F/.claude/settings.json" && [ -z "$out" ]; then
    ok "$backend: mixed pinned/portable layout is kept unchanged"
  else
    fail "$backend: mixed pinned/portable layout is kept unchanged" "out=$out diff=$(diff "$MIXED" "$F/.claude/settings.json" | head -5)"
  fi

  # 2. A pinned entry whose engine file is missing is replaced with the
  #    portable form; the other pinned event and every other key stay.
  cp "$MIXED" "$F/.claude/settings.json"
  mv "$PIN" "$PIN.gone"
  run_restore "$backend" none "$F" >/dev/null
  mv "$PIN.gone" "$PIN"
  if jq -e --slurpfile p "$PORTABLE" '
       .hooks.PreToolUse == $p[0].hooks.PreToolUse
       and .hooks.SessionStart == $p[0].hooks.SessionStart
       and .permissions.defaultMode == "plan" and .env.KEEP == "yes"' "$F/.claude/settings.json" >/dev/null \
     && [ "$(count_portable "$F/.claude/settings.json")" = 10 ]; then
    ok "$backend: pinned entry with a missing engine file gets the portable form"
  else
    fail "$backend: pinned entry with a missing engine file gets the portable form" "$(jq -c '.hooks.PreToolUse' "$F/.claude/settings.json")"
  fi

  # 3. A pinned-shaped entry whose engine exists but sits outside the pinned
  #    layout is replaced; the valid pinned SessionStart is kept.
  jq --arg bad "$FOREIGN_NATIVE" '.hooks.PreToolUse[0].hooks[0].command = $bad' "$MIXED" > "$F/.claude/settings.json"
  run_restore "$backend" none "$F" >/dev/null
  if jq -e --slurpfile p "$PORTABLE" --slurpfile m "$MIXED" '
       .hooks.PreToolUse == $p[0].hooks.PreToolUse
       and .hooks.SessionStart == $m[0].hooks.SessionStart' "$F/.claude/settings.json" >/dev/null; then
    ok "$backend: engine outside ~/.hq/bin/hq-hook/<version>/ is replaced, valid pinned event kept"
  else
    fail "$backend: engine outside the pinned layout is replaced" "$(jq -c '.hooks.PreToolUse' "$F/.claude/settings.json")"
  fi

  # 4. Legacy master-hook.sh and removed launcher argv are replaced; nothing
  #    that runs them remains.
  jq --arg pin "$PIN_NATIVE" --arg root "$FR" '
    .hooks.Notification = [{"hooks":[{"type":"command","command":"env BASH_ENV=/dev/null bash \"$CLAUDE_PROJECT_DIR/.claude/hooks/master-hook.sh\" Notification","timeout":300}]}]
    | .hooks.SubagentStop = [{"hooks":[{"type":"command","command":$pin,"args":["SubagentStop","--hq-root",$root,"--runtime","claude"],"timeout":300}]}]
  ' "$MIXED" > "$F/.claude/settings.json"
  run_restore "$backend" none "$F" >/dev/null
  if jq -e --slurpfile p "$PORTABLE" --slurpfile m "$MIXED" '
       .hooks.Notification == $p[0].hooks.Notification
       and .hooks.SubagentStop == $p[0].hooks.SubagentStop
       and .hooks.PreToolUse == $m[0].hooks.PreToolUse
       and ([.hooks[][] .hooks[] | select((.command | contains("master-hook.sh")) or ((.args // []) | index("--runtime")))] | length == 0)
       and .permissions.defaultMode == "plan"' "$F/.claude/settings.json" >/dev/null; then
    ok "$backend: master-hook.sh and launcher-argv entries are replaced, current entries kept"
  else
    fail "$backend: legacy entries are replaced" "$(jq -c '{n: .hooks.Notification, s: .hooks.SubagentStop}' "$F/.claude/settings.json")"
  fi

  # 5. Flag off is the fail-safe: the mixed file goes all portable.
  cp "$MIXED" "$F/.claude/settings.json"
  run_restore "$backend" off "$F" >/dev/null
  if [ "$(count_portable "$F/.claude/settings.json")" = 10 ] && [ "$(count_pinned "$F/.claude/settings.json" "$PIN_NATIVE")" = 0 ] \
     && jq -e '.permissions.defaultMode == "plan" and .permissions.allow == ["Bash(ls)"] and .env.KEEP == "yes"' "$F/.claude/settings.json" >/dev/null; then
    ok "$backend: flag off rewrites every event to the portable form, defaultMode untouched"
  else
    fail "$backend: flag off fail-safe" "$(jq -c '.hooks.PreToolUse' "$F/.claude/settings.json")"
  fi

  # 6. Flag on: every event gets the pinned engine, defaultMode untouched.
  cp "$MIXED" "$F/.claude/settings.json"
  run_restore "$backend" on "$F" >/dev/null
  if [ "$(count_pinned "$F/.claude/settings.json" "$PIN_NATIVE")" = 10 ] \
     && jq -e '.permissions.defaultMode == "plan"' "$F/.claude/settings.json" >/dev/null; then
    ok "$backend: flag on registers the pinned engine for every event, defaultMode untouched"
  else
    fail "$backend: flag on" "$(jq -c '.hooks.PostToolUse' "$F/.claude/settings.json")"
  fi

  # 7. No hq on PATH is "no answer" too: the mixed file is kept. The PATH
  #    holds only jq, node and the system directories.
  cp "$MIXED" "$F/.claude/settings.json"
  HQ_HOOK_ENGINE="$backend" PATH="$NOHQ_BIN:/usr/bin:/bin" bash "$SCRIPT" "$F" >/dev/null
  if PATH="$NOHQ_BIN:/usr/bin:/bin" command -v hq >/dev/null 2>&1; then
    fail "$backend: no-hq PATH still finds hq" "$(PATH="$NOHQ_BIN:/usr/bin:/bin" command -v hq)"
  elif cmp -s "$MIXED" "$F/.claude/settings.json"; then
    ok "$backend: no hq on PATH keeps the mixed layout"
  else
    fail "$backend: no hq on PATH keeps the mixed layout" "$(diff "$MIXED" "$F/.claude/settings.json" | head -5)"
  fi

  # 8. Only the exact registration is kept. Each variant below would stop the
  #    hook from firing, from blocking, or from finding this HQ, so the event
  #    is rewritten. The valid pinned SessionStart is kept every time.
  stale_root="$TMP/moved-away-root"
  for variant in \
    'matcher|.hooks.PreToolUse[0].matcher = "NoSuchTool"' \
    'async|.hooks.PreToolUse[0].hooks[0].async = true' \
    'timeout|.hooks.PreToolUse[0].hooks[0].timeout = 1' \
    'extra-entry|.hooks.PreToolUse[0].hooks += [{"type":"command","command":"true"}]' \
    'stale-root|.hooks.PreToolUse[0].hooks[0].args[5] = $stale' \
    'waiter-no-rewake|del(.hooks.Stop[0].hooks[0].asyncRewake)' \
    'waiter-timeout|.hooks.Stop[0].hooks[0].timeout = 1' \
    'two-waiters|.hooks.Stop = [.hooks.Stop[0]] + .hooks.Stop'; do
    name="${variant%%|*}" filter="${variant#*|}"
    jq --arg stale "$stale_root" "$filter" "$MIXED" > "$F/.claude/settings.json"
    run_restore "$backend" none "$F" >/dev/null
    if [ "$name" = "${name#waiter}" ] && [ "$name" != two-waiters ]; then want_event=PreToolUse; else want_event=Stop; fi
    if jq -e --slurpfile p "$PORTABLE" --slurpfile m "$MIXED" --arg ev "$want_event" '
         .hooks[$ev] == $p[0].hooks[$ev] and .hooks.SessionStart == $m[0].hooks.SessionStart
         and .permissions.defaultMode == "plan"' "$F/.claude/settings.json" >/dev/null; then
      ok "$backend: $name variant is rewritten, valid pinned event kept"
    else
      fail "$backend: $name variant is rewritten" "$(jq -c --arg ev "$want_event" '.hooks[$ev]' "$F/.claude/settings.json")"
    fi
  done

  # 9. A pinned engine without the exec bit is replaced (POSIX only; NTFS has no exec bit).
  if [ "$IS_WINDOWS" = 1 ]; then
    echo "SKIP [$backend: chmod -x unavailable on Windows]"
  else
    cp "$MIXED" "$F/.claude/settings.json"
    chmod -x "$PIN"
    run_restore "$backend" none "$F" >/dev/null
    chmod +x "$PIN"
    if jq -e --slurpfile p "$PORTABLE" '.hooks.PreToolUse == $p[0].hooks.PreToolUse and .hooks.SessionStart == $p[0].hooks.SessionStart' \
         "$F/.claude/settings.json" >/dev/null; then
      ok "$backend: a pinned engine that is not executable is replaced"
    else
      fail "$backend: a pinned engine that is not executable is replaced" "$(jq -c '.hooks.PreToolUse' "$F/.claude/settings.json")"
    fi
  fi
done

echo
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
