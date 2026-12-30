#!/usr/bin/env bash
# hq-core: public
# Sync every vault through the hq command line, and say in plain words what
# happened to each one.
#
#   bash .claude/skills/hq-sync/scripts/hq-sync-run.sh \
#     [--direction both|push|pull] [--on-conflict keep|overwrite|abort]
#
# `hq sync push|pull|now` decide per vault: a vault that has not moved syncs
# right here, and a vault on the new sync is handed over to it. Handed over is
# exit code 3 with a message, since hq-cli 5.345.375. Exit 3 also means "sync is
# turned off here", and it always means this command moved nothing. A newer hq
# runs the new sync itself, and exits 4 when files are left and the new sync
# goes on with them. That is not a failure.
#
# Exit codes:
#   0  every vault synced, is still syncing or is with the new sync, or another
#      sync was running
#   1  the sync could not start
#   2  not signed in
#   3  at least one vault did not sync
#   4  HQ on this computer is too old, or missing; nothing was tried
set -uo pipefail

MIN_CLI="5.345.375"
export HQ_NO_UPDATE_CHECK=1 NO_COLOR=1

direction="both"
on_conflict="keep"
while [ $# -gt 0 ]; do
  case "$1" in
    --direction) direction="${2:-both}"; shift ;;
    --on-conflict) on_conflict="${2:-keep}"; shift ;;
  esac
  [ $# -gt 0 ] && shift
done
case "$direction" in
  both) legs="push pull" ;;
  push|pull) legs="$direction" ;;
  *) echo "ERROR: --direction must be both, push or pull" >&2; exit 1 ;;
esac
case "$on_conflict" in
  keep|overwrite|abort) ;;
  *) echo "ERROR: --on-conflict must be keep, overwrite or abort" >&2; exit 1 ;;
esac

# --- HQ folder -------------------------------------------------------------
hq_root=""
if [ -f "$PWD/core/core.yaml" ]; then
  hq_root="$PWD"
elif [ -f "$HOME/.hq/menubar.json" ]; then
  hq_root="$(jq -r '.hqPath // empty' "$HOME/.hq/menubar.json" 2>/dev/null || true)"
fi
if [ -z "$hq_root" ] && [ -f "$HOME/.hq/config.json" ]; then
  hq_root="$(jq -r '.hqFolderPath // empty' "$HOME/.hq/config.json" 2>/dev/null || true)"
fi
if [ -z "$hq_root" ]; then
  for d in "$HOME/HQ" "$HOME/hq" "$HOME/Documents/HQ" "$HOME/Documents/hq" "$HOME/Desktop/HQ" "$HOME/Desktop/hq"; do
    if [ -f "$d/core/core.yaml" ]; then hq_root="$d"; break; fi
  done
fi
if [ -z "$hq_root" ] || ! cd "$hq_root" 2>/dev/null; then
  echo "ERROR: no HQ folder found. Run this from inside your HQ folder." >&2
  exit 1
fi

# --- Is hq new enough to hand work to the new sync? ------------------------
if ! command -v hq >/dev/null 2>&1; then
  echo "The hq command is not installed on this computer, so nothing was synced."
  exit 4
fi
if ! bash "$hq_root/core/scripts/hq-cli-floor-check.sh" hq-sync "$MIN_CLI" >/dev/null 2>&1; then
  echo "HQ on this computer needs an update before it can sync. Nothing was synced."
  exit 4
fi

not_signed_in() {
  echo "Not signed in — run /hq-login" >&2
  exit 2
}
# Only that the file exists: hq refreshes an expired session by itself.
[ -f "$HOME/.hq/cognito-tokens.json" ] || not_signed_in

tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT
: > "$tmp/ok"; : > "$tmp/retry"; : > "$tmp/moved"; : > "$tmp/skipped"
: > "$tmp/working"; : > "$tmp/problem"; : > "$tmp/off"; : > "$tmp/failed"
: > "$tmp/going"

label() { if [ "$1" = "personal" ]; then echo "your personal vault"; else echo "$1"; fi; }

# run_hq <name> <args...>: output to $tmp/<name>.out and .err, never prompting.
run_hq() {
  local name="$1"
  shift
  hq "$@" </dev/null >"$tmp/$name.out" 2>"$tmp/$name.err"
}

# Stop the whole run for the two answers that are about the computer, not a vault.
stop_if_blocked() {
  if grep -qiF 'run `hq login`' "$tmp/$1.out" "$tmp/$1.err"; then not_signed_in; fi
  if grep -qF 'Refusing to start "' "$tmp/$1.out" "$tmp/$1.err"; then
    echo ""
    echo "Another HQ sync is already running, so this one stopped early and did not"
    echo "finish. Nothing failed. Run /hq-sync again in a few minutes."
    exit 0
  fi
}

# --- Vaults that sync right here -------------------------------------------
echo "Syncing $hq_root"
attention=0
downloaded=0
for leg in $legs; do
  run_hq "$leg" sync "$leg" --all --hq-root "$hq_root" --on-conflict "$on_conflict" --lock-timeout 30
  leg_status=$?
  stop_if_blocked "$leg"
  if [ "$leg_status" = "3" ]; then
    echo ""
    if grep -q "^Cloud sync is off for every vault" "$tmp/$leg.err"; then
      echo "Sync is turned off on this computer, so nothing was synced."
      echo "To turn it on, open HQ and go to Settings > Sync."
    else
      cat "$tmp/$leg.err"
    fi
    exit 3
  fi

  sed -nE 's/^  (✓|⚠) ([^:]+): .*/\2/p' "$tmp/$leg.out" >> "$tmp/ok"
  sed -nE 's/^  ✗ ([^:]+): .*/\1/p' "$tmp/$leg.out" >> "$tmp/retry"
  sed -nE 's/^  Skipped:  (.*) \(sync is off on this computer\)$/\1/p' "$tmp/$leg.out" \
    | tr ',' '\n' | sed 's/^ *//' >> "$tmp/skipped"

  if [ "$leg_status" != "0" ] && ! grep -qE '^  (✓|⚠|✗) ' "$tmp/$leg.out"; then
    echo ""
    echo "The sync could not start, so nothing was synced:"
    cat "$tmp/$leg.err"
    exit 1
  fi
  if grep -qE '^  (✓|⚠) ' "$tmp/$leg.out"; then
    echo ""
    if [ "$leg" = "push" ]; then echo "=== Sent from this computer ==="; else echo "=== Brought to this computer ==="; fi
    sed -nE '/^  (✓|⚠|✗) /,$p' "$tmp/$leg.out" | grep -vE '^(  ✗ |Pushed |Pulled |$)' || true
  fi
  if [ "$leg_status" != "0" ] && [ "$leg_status" != "4" ] \
    && grep -E '^  ⚠ ' "$tmp/$leg.out" | grep -qvE '^  ⚠ [^:]+: not finished yet'; then attention=1; fi
  if grep -qE ' — aborted' "$tmp/$leg.out"; then attention=1; fi
  if [ "$leg" = "pull" ]; then
    downloaded="$(sed -nE 's/^Pulled ([0-9]+) file.*/\1/p' "$tmp/pull.out" | tail -1)"
  fi
done

# --- Vaults the new sync handles, and vaults the server refused ------------
# `--all` leaves out vaults that have moved without saying so, and it does not
# hand over a vault the server refuses. Asking for each one by name does both.
run_hq status sync-core status --json || true
jq -r '
  (.held // [] | map(.uid)) as $held
  | [ ((.vaults // [])[] | select(.phase == "full") | select(.uid as $u | $held | index($u) | not)
        | if .kind == "personal" then "personal" else (.slug // empty) end),
      ((.rolloutFlagOn // [])[] | .slug) ]
  | unique | .[]' "$tmp/status.out" > "$tmp/moved" 2>/dev/null || true
if [ "$direction" = "push" ]; then
  # `push --all` still covers a personal vault that has moved.
  grep -vx "personal" "$tmp/moved" > "$tmp/moved.companies"
  mv "$tmp/moved.companies" "$tmp/moved"
fi

sort -u "$tmp/retry" > "$tmp/ask"
sort -u "$tmp/moved" | while IFS= read -r name; do
  grep -qixF -- "$name" "$tmp/ok" || grep -qixF -- "$name" "$tmp/ask" || echo "$name"
done > "$tmp/ask.moved"
cat "$tmp/ask.moved" >> "$tmp/ask"

while IFS= read -r name <&3; do
  [ -n "$name" ] || continue
  verb="$direction"
  [ "$verb" = "both" ] && verb="now"
  set -- sync "$verb"
  if [ "$name" = "personal" ]; then
    set -- "$@" --personal
  else
    set -- "$@" --company "$name"
    [ "$verb" = "push" ] && set -- "$@" "companies/$name"
  fi
  run_hq one "$@" --hq-root "$hq_root" --on-conflict "$on_conflict" --lock-timeout 30
  one_status=$?
  who="$(label "$name")"
  if [ "$one_status" = "0" ]; then
    echo "$name" >> "$tmp/ok"
    echo ""
    # A ⚠ line that names the vault: synced, but some files stay on this computer.
    # The old sync has other ⚠ lines, and those do not name it.
    if grep -qiE "^⚠ ($name|your personal vault)(:| is )" "$tmp/one.out"; then
      sed -n '/^⚠ /,$p' "$tmp/one.out" | sed 's/^⚠ //'
    else
      echo "$who synced on a second try."
    fi
    continue
  fi
  stop_if_blocked one
  said="$tmp/one.err"
  if [ "$one_status" = "4" ]; then
    left="$(sed -nE 's/^⚠ //p' "$said" | head -1)"
    echo "${left:-$who is not finished yet.}" >> "$tmp/going"
    continue
  fi
  if [ "$one_status" != "3" ]; then
    if grep -qE 'VAULT_ENGINE_MIGRATED|syncs with the new engine' "$tmp/one.out" "$tmp/one.err"; then
      echo "$who is moving to the new sync, and HQ could not finish the move here yet." >> "$tmp/problem"
    else
      why="$(cat "$tmp/one.err" "$tmp/one.out" | sed -nE 's/^✗ [^:]*: *//p' | head -1)"
      [ -n "$why" ] || why="$(sed -nE 's/^✗ //p' "$said" | head -1)"
      echo "$who: ${why:-hq stopped with exit code $one_status and no reason}" >> "$tmp/failed"
    fi
  elif grep -qE '^(Sync is off for|Cloud sync is off)' "$said"; then
    echo "$who" >> "$tmp/off"
  elif grep -qE 'started a sync now|syncing right now' "$said"; then
    echo "$who is syncing now." >> "$tmp/working"
  elif grep -qF 'finished a sync less than a minute ago' "$said"; then
    echo "$who finished syncing less than a minute ago." >> "$tmp/working"
  elif grep -qF 'Asked HQ to finish setting it up' "$said"; then
    echo "$who is moving to the new sync. HQ is setting it up, and syncing starts once that is done." >> "$tmp/working"
  elif grep -qF 'hq daemon start' "$said"; then
    echo "$who: HQ's background service is not running, so no sync started. Open the HQ app to start it." >> "$tmp/problem"
  elif grep -q '^The new sync is handling' "$said"; then
    echo "$who: HQ could not tell whether the new sync is running." >> "$tmp/problem"
  else
    # Stopped, not ready, or a message this script does not know: hq's own words.
    echo "$who: $(grep -v '^Started HQ' "$said" | sed 's/^⚠ //' | head -1)" >> "$tmp/problem"
  fi
done 3< "$tmp/ask"

if [ -s "$tmp/going" ]; then
  echo ""
  echo "=== Still syncing ==="
  sed 's/^/  - /' "$tmp/going"
fi
if [ -s "$tmp/working" ]; then
  echo ""
  echo "=== Handled by the new sync ==="
  echo "New sync runs in the background. Files arrive and leave by themselves, so"
  echo "this command moved nothing for these:"
  sed 's/^/  - /' "$tmp/working"
fi
if [ -s "$tmp/problem" ]; then
  echo ""
  echo "=== On the new sync, but needs attention ==="
  echo "Nothing moved for these. Your files are safe on this computer."
  sed 's/^/  - /' "$tmp/problem"
fi
if [ -s "$tmp/failed" ]; then
  echo ""
  echo "=== Did not sync ==="
  sed 's/^/  - /' "$tmp/failed"
fi

# Vaults hq left out that nothing above explains.
sort -u "$tmp/skipped" | while IFS= read -r name; do
  case "$name" in ''|cmp_*) continue ;; esac
  grep -qixF -- "$name" "$tmp/moved" || echo "$name"
done >> "$tmp/off"
if [ -s "$tmp/off" ]; then
  echo ""
  echo "=== Left alone ==="
  echo "HQ is set not to sync these on this computer. See Settings > Sync in HQ:"
  sort -u "$tmp/off" | sed 's/^/  - /'
fi

if ! cat "$tmp/ok" "$tmp/ask" "$tmp/skipped" | grep -vx "personal" | grep -q .; then
  echo ""
  echo "This account is not in a company yet, so no company was synced. If someone"
  echo "invited you, open the link in their email or run /accept with it."
fi

# --- Conflicts -------------------------------------------------------------
if cat "$tmp"/push.out "$tmp"/pull.out 2>/dev/null | grep -qE '^  (✓|⚠) .*[^0-9][1-9][0-9]* conflict'; then
  echo ""
  echo "Some files changed in two places. Run /resolve-conflicts to go through them."
fi
# Old engines left `.conflict-*` copies that /resolve-conflicts cannot see.
twins="$(find "$hq_root" \
  \( -type d \( -name node_modules -o -name .git \) -prune \) -o \
  \( -path "$hq_root/workspace/tmp" -prune \) -o \
  \( -type f -name '*.conflict-*' -print \) 2>/dev/null | wc -l | tr -d ' ')"
if [ "$twins" != "0" ]; then
  echo ""
  echo "$twins older .conflict-* copies are on disk, which /resolve-conflicts does not show."
  echo "Preview folding them back (changes nothing): hq sync doctor --reconcile-conflicts --hq-root $hq_root"
fi

# --- After a pull ----------------------------------------------------------
# Best effort, and never changes the result. hq rebuilds skill wrappers itself.
if [ "${downloaded:-0}" != "0" ] && [ -n "$downloaded" ]; then
  hq core qmd-reindex-after-sync "$hq_root" </dev/null >/dev/null 2>&1 || true
fi
hq core --hq-root "$hq_root" generate-workers-registry </dev/null >/dev/null 2>&1 || true

if [ -s "$tmp/going" ] || grep -qE '^  ⚠ [^:]+: not finished yet' "$tmp/push.out" "$tmp/pull.out" 2>/dev/null; then
  echo ""
  echo "Not finished yet: some files have not synced. See the lines above."
fi
if [ -s "$tmp/problem" ] || [ -s "$tmp/failed" ] || [ "$attention" = "1" ]; then
  echo ""
  echo "This sync did not finish. See the lines above for what is left."
  exit 3
fi
exit 0
