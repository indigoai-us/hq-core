#!/usr/bin/env bash
# Verify .codex/config.toml fail-closed posture across POSIX (command) and Windows (commandWindows):
# - PreToolUse is the single fail-closed event (exit 2) on missing adapter, unreadable adapter,
#   and 126/127 launch failures, while honoring HQ_CODEX_LAUNCH_FAIL_OPEN=1.
# - All other events (SessionStart, UserPromptSubmit, PostToolUse, Stop, PreCompact, SessionEnd,
#   SubagentStop) remain non-blocking (exit 0) with a clear repair line on stderr.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
CONFIG="$ROOT/.codex/config.toml"

PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL: $1 — $2"; }

TMP="$(mktemp -d)"
trap 'chmod -R u+rwx "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT

extract_field() {
  local event="$1" field="$2"
  python3 - "$CONFIG" "$event" "$field" <<'PY'
import sys, tomllib
cfg_path, event, field = sys.argv[1:4]
with open(cfg_path, "rb") as f:
    data = tomllib.load(f)
entries = data.get("hooks", {}).get(event, [])
for entry in entries:
    for hook in entry.get("hooks", []):
        if field in hook:
            print(hook[field])
            sys.exit(0)
sys.exit(1)
PY
}

# 1. PreToolUse POSIX: missing adapter -> exit 2 + repair hint; escape hatch -> exit 0
pre_cmd="$(extract_field PreToolUse command)"
[ -n "$pre_cmd" ] || { bad "PreToolUse command lookup" "missing in .codex/config.toml"; exit 1; }

EMPTY_DIR="$TMP/empty"
mkdir -p "$EMPTY_DIR"

err_file="$TMP/pre_missing.err"
set +e
(cd "$EMPTY_DIR" && HQ_ROOT="$EMPTY_DIR" HQ_CODEX_LAUNCH_FAIL_OPEN="" /bin/sh -c "$pre_cmd" <<<'{"tool_name":"Bash"}' >/dev/null 2>"$err_file")
rc=$?
set -e
if [ "$rc" -eq 2 ] && grep -q "hq rescue" "$err_file"; then
  ok "PreToolUse POSIX missing adapter fails closed (exit 2) with repair hint"
else
  bad "PreToolUse POSIX missing adapter" "expected exit 2 + repair hint, got rc=$rc stderr=$(cat "$err_file")"
fi

set +e
(cd "$EMPTY_DIR" && HQ_ROOT="$EMPTY_DIR" HQ_CODEX_LAUNCH_FAIL_OPEN=1 /bin/sh -c "$pre_cmd" <<<'{"tool_name":"Bash"}' >/dev/null 2>/dev/null)
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  ok "PreToolUse POSIX missing adapter honors HQ_CODEX_LAUNCH_FAIL_OPEN=1 (exit 0)"
else
  bad "PreToolUse POSIX escape hatch (missing)" "expected exit 0, got $rc"
fi

# 2. PreToolUse POSIX: unreadable adapter (chmod 000) -> exit 2; escape hatch -> exit 0
UNREAD_DIR="$TMP/unreadable"
mkdir -p "$UNREAD_DIR/.codex/hooks"
printf '#!/bin/bash\nexit 0\n' > "$UNREAD_DIR/.codex/hooks/hq-codex-hook-adapter.sh"
chmod 000 "$UNREAD_DIR/.codex/hooks/hq-codex-hook-adapter.sh"

err_file="$TMP/pre_unreadable.err"
set +e
(cd "$UNREAD_DIR" && HQ_ROOT="$UNREAD_DIR" HQ_CODEX_LAUNCH_FAIL_OPEN="" /bin/sh -c "$pre_cmd" <<<'{"tool_name":"Bash"}' >/dev/null 2>"$err_file")
rc=$?
set -e
if [ "$rc" -eq 2 ] && grep -q "hq rescue" "$err_file"; then
  ok "PreToolUse POSIX unreadable adapter fails closed (exit 2) with repair hint"
else
  bad "PreToolUse POSIX unreadable adapter" "expected exit 2 + repair hint, got rc=$rc stderr=$(cat "$err_file")"
fi

set +e
(cd "$UNREAD_DIR" && HQ_ROOT="$UNREAD_DIR" HQ_CODEX_LAUNCH_FAIL_OPEN=1 /bin/sh -c "$pre_cmd" <<<'{"tool_name":"Bash"}' >/dev/null 2>/dev/null)
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  ok "PreToolUse POSIX unreadable adapter honors HQ_CODEX_LAUNCH_FAIL_OPEN=1 (exit 0)"
else
  bad "PreToolUse POSIX escape hatch (unreadable)" "expected exit 0, got $rc"
fi

# 3. PreToolUse POSIX: 126 and 127 launch failures -> exit 2; escape hatch -> exit 0
for fail_code in 126 127; do
  LDIR="$TMP/launch_$fail_code"
  mkdir -p "$LDIR/.codex/hooks"
  printf '#!/bin/bash\nexit %s\n' "$fail_code" > "$LDIR/.codex/hooks/hq-codex-hook-adapter.sh"
  chmod 755 "$LDIR/.codex/hooks/hq-codex-hook-adapter.sh"

  err_file="$TMP/pre_launch_${fail_code}.err"
  set +e
  (cd "$LDIR" && HQ_ROOT="$LDIR" HQ_CODEX_LAUNCH_FAIL_OPEN="" /bin/sh -c "$pre_cmd" <<<'{"tool_name":"Bash"}' >/dev/null 2>"$err_file")
  rc=$?
  set -e
  if [ "$rc" -eq 2 ] && grep -q "hq rescue" "$err_file"; then
    ok "PreToolUse POSIX launch exit $fail_code fails closed (exit 2) with repair hint"
  else
    bad "PreToolUse POSIX launch exit $fail_code" "expected exit 2 + repair hint, got rc=$rc stderr=$(cat "$err_file")"
  fi

  set +e
  (cd "$LDIR" && HQ_ROOT="$LDIR" HQ_CODEX_LAUNCH_FAIL_OPEN=1 /bin/sh -c "$pre_cmd" <<<'{"tool_name":"Bash"}' >/dev/null 2>/dev/null)
  rc=$?
  set -e
  if [ "$rc" -eq 0 ]; then
    ok "PreToolUse POSIX launch exit $fail_code honors HQ_CODEX_LAUNCH_FAIL_OPEN=1 (exit 0)"
  else
    bad "PreToolUse POSIX launch exit $fail_code escape hatch" "expected exit 0, got $rc"
  fi
done

# 4. PreToolUse POSIX: healthy adapter exit 0 and exit 2 pass through unchanged
OK_DIR="$TMP/healthy_ok"
mkdir -p "$OK_DIR/.codex/hooks"
printf '#!/bin/bash\nexit 0\n' > "$OK_DIR/.codex/hooks/hq-codex-hook-adapter.sh"
chmod 755 "$OK_DIR/.codex/hooks/hq-codex-hook-adapter.sh"
set +e
(cd "$OK_DIR" && HQ_ROOT="$OK_DIR" /bin/sh -c "$pre_cmd" <<<'{"tool_name":"Bash"}' >/dev/null 2>/dev/null)
rc=$?
set -e
[ "$rc" -eq 0 ] && ok "PreToolUse POSIX healthy allow (exit 0)" || bad "PreToolUse POSIX healthy allow" "expected 0, got $rc"

DENY_DIR="$TMP/healthy_deny"
mkdir -p "$DENY_DIR/.codex/hooks"
printf '#!/bin/bash\nexit 2\n' > "$DENY_DIR/.codex/hooks/hq-codex-hook-adapter.sh"
chmod 755 "$DENY_DIR/.codex/hooks/hq-codex-hook-adapter.sh"
set +e
(cd "$DENY_DIR" && HQ_ROOT="$DENY_DIR" HQ_CODEX_LAUNCH_FAIL_OPEN=1 /bin/sh -c "$pre_cmd" <<<'{"tool_name":"Bash"}' >/dev/null 2>/dev/null)
rc=$?
set -e
[ "$rc" -eq 2 ] && ok "PreToolUse POSIX real guard deny (exit 2) is never bypassed by HQ_CODEX_LAUNCH_FAIL_OPEN=1" || bad "PreToolUse POSIX real guard deny" "expected 2, got $rc"

# 4b. PreToolUse POSIX: any non-2 nonzero exit (1, 139 crash) maps to exit 2 and is NOT bypassed by HQ_CODEX_LAUNCH_FAIL_OPEN=1
for err_code in 1 139; do
  EDIR="$TMP/err_${err_code}"
  mkdir -p "$EDIR/.codex/hooks"
  printf '#!/bin/bash\nexit %s\n' "$err_code" > "$EDIR/.codex/hooks/hq-codex-hook-adapter.sh"
  chmod 755 "$EDIR/.codex/hooks/hq-codex-hook-adapter.sh"

  err_file="$TMP/pre_err_${err_code}.err"
  set +e
  (cd "$EDIR" && HQ_ROOT="$EDIR" HQ_CODEX_LAUNCH_FAIL_OPEN="" /bin/sh -c "$pre_cmd" <<<'{"tool_name":"Bash"}' >/dev/null 2>"$err_file")
  rc=$?
  set -e
  if [ "$rc" -eq 2 ] && grep -q "failing closed on PreToolUse" "$err_file"; then
    ok "PreToolUse POSIX adapter exit $err_code maps to fail-closed exit 2"
  else
    bad "PreToolUse POSIX adapter exit $err_code" "expected exit 2 + fail-closed stderr, got rc=$rc stderr=$(cat "$err_file")"
  fi

  set +e
  (cd "$EDIR" && HQ_ROOT="$EDIR" HQ_CODEX_LAUNCH_FAIL_OPEN=1 /bin/sh -c "$pre_cmd" <<<'{"tool_name":"Bash"}' >/dev/null 2>/dev/null)
  rc=$?
  set -e
  if [ "$rc" -eq 2 ]; then
    ok "PreToolUse POSIX adapter exit $err_code is never bypassed by HQ_CODEX_LAUNCH_FAIL_OPEN=1"
  else
    bad "PreToolUse POSIX adapter exit $err_code escape hatch" "expected exit 2, got $rc"
  fi
done

# 5. All non-PreToolUse POSIX events stay non-blocking (exit 0) and print repair line on stderr
for event in SessionStart UserPromptSubmit PostToolUse Stop PreCompact SessionEnd SubagentStop; do
  cmd="$(extract_field "$event" command)"
  [ -n "$cmd" ] || { bad "$event command lookup" "missing in .codex/config.toml"; continue; }
  err_file="$TMP/${event}_missing.err"
  set +e
  (cd "$EMPTY_DIR" && HQ_ROOT="$EMPTY_DIR" /bin/sh -c "$cmd" <<<'{}' >/dev/null 2>"$err_file")
  rc=$?
  set -e
  if [ "$rc" -eq 0 ] && grep -q "hq rescue" "$err_file"; then
    ok "$event POSIX missing adapter stays non-blocking (exit 0) with repair hint"
  else
    bad "$event POSIX missing adapter" "expected exit 0 + repair hint, got rc=$rc stderr=$(cat "$err_file")"
  fi
done

# 6. Windows commandWindows posture: PreToolUse is the ONLY fail-closed event, honors escape hatch;
#    all other events exit /b 0 with repair hint on missing launcher
pre_win="$(extract_field PreToolUse commandWindows)"
if grep -Fq 'if defined HQ_HOOK_DENY (exit /b 2) else if defined HQ_HOOK_ERR (exit /b 2)' <<< "$pre_win" \
  && grep -Fq 'if "%HQ_CODEX_LAUNCH_FAIL_OPEN%"=="1" (exit /b 0) else (exit /b 2)' <<< "$pre_win" \
  && grep -Fq 'run hq rescue or hq reindex to repair' <<< "$pre_win" \
  && grep -Fq 'if ($LASTEXITCODE -eq 0) { exit 0 }; exit 2' <<< "$pre_win"; then
  ok "PreToolUse commandWindows fails closed (exit 2) on deny/error/missing, honors HQ_CODEX_LAUNCH_FAIL_OPEN=1, prints repair hint"
else
  bad "PreToolUse commandWindows" "missing deny/error/missing fail-closed exit 2, escape hatch, or repair hint"
fi

for event in SessionStart UserPromptSubmit PostToolUse Stop PreCompact SessionEnd SubagentStop; do
  win="$(extract_field "$event" commandWindows)"
  [ -n "$win" ] || { bad "$event commandWindows lookup" "missing in .codex/config.toml"; continue; }
  if grep -Fq 'run hq rescue or hq reindex to repair 1>&2 & exit /b 0' <<< "$win"; then
    ok "$event commandWindows missing launcher stays non-blocking (exit /b 0) with repair hint"
  else
    bad "$event commandWindows" "expected non-blocking exit /b 0 with repair hint"
  fi
done

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
