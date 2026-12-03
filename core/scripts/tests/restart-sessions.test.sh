#!/usr/bin/env bash
# Tests core/scripts/restart-sessions.mjs against a fixture session store.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SCRIPT="$ROOT/core/scripts/restart-sessions.mjs"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/restart-sessions.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
run() { node "$SCRIPT" "$@"; }

STORE="$TMP/store"
SRC="$STORE/acct-old/org-1"
DST="$STORE/acct-new/org-1"
PROJ="$TMP/projects"
mkdir -p "$SRC" "$DST" "$PROJ/p"

rec() { # dir name title last cli archived
  printf '{"sessionId":"%s","title":"%s","lastActivityAt":%s,"cliSessionId":"%s","isArchived":%s}\n' \
    "$2" "$3" "$4" "$5" "$6" > "$1/$2.json"
}
rec "$SRC" local_a "Open A" 300 cli-a false
rec "$SRC" local_b "Open B" 200 cli-b false
rec "$SRC" local_c "Old C" 100 cli-c true
printf '{"v":1,"archived":["local_c"]}\n' > "$SRC/archived-sessions.idx"
rec "$DST" local_me "Current" 400 cli-me false
touch "$PROJ/p/cli-a.jsonl" "$PROJ/p/cli-b.jsonl" "$PROJ/p/cli-c.jsonl" "$PROJ/p/cli-me.jsonl"
SRC_SUM="$(cat "$SRC"/* | shasum)"

out="$(run scan --root "$STORE")"
case "$out" in *"$SRC"*"total=3"*"open=2"*"Open A"*) ;; *) fail "scan output: $out" ;; esac

out="$(run list --src "$SRC")"
[ "$(printf '%s\n' "$out" | head -1 | cut -f3)" = "local_a.json" ] || fail "list not newest first: $out"
case "$out" in *archived*local_c.json*) ;; *) fail "list missing archived state: $out" ;; esac

# Default copies open sessions only.
out="$(run copy --src "$SRC" --dst "$DST" --projects "$PROJ")"
case "$out" in *"copied 2 already there 0 differ from source 0 missing conversation 0"*) ;; *) fail "copy: $out" ;; esac
[ ! -e "$DST/local_c.json" ] || fail "archived session copied by default"
[ ! -e "$DST/archived-sessions.idx" ] || fail "archived index written for open-only copy"

# --ids picks named sessions only.
DST2="$STORE/acct-new/org-2"; mkdir -p "$DST2"
out="$(run copy --src "$SRC" --dst "$DST2" --projects "$PROJ" --only all --ids local_b,local_c.json)"
case "$out" in *"copied 2 already there 0"*) ;; *) fail "ids copy: $out" ;; esac
[ ! -e "$DST2/local_a.json" ] || fail "--ids copied an unnamed session"

out="$(run copy --src "$SRC" --dst "$DST" --projects "$PROJ" --only all)"
case "$out" in *"copied 1 already there 2"*) ;; *) fail "copy all: $out" ;; esac
grep -q local_c "$DST/archived-sessions.idx" || fail "archived index not merged"

out="$(run copy --src "$SRC" --dst "$DST" --projects "$PROJ" --only all)"
case "$out" in *"copied 0 already there 3"*) ;; *) fail "second copy: $out" ;; esac

[ "$SRC_SUM" = "$(cat "$SRC"/* | shasum)" ] || fail "source folder was modified"

# A missing conversation file is reported.
rm "$PROJ/p/cli-b.jsonl"
out="$(run copy --src "$SRC" --dst "$DST" --projects "$PROJ")"
case "$out" in *"no conversation file: Open B"*"missing conversation 1"*) ;; *) fail "missing conv: $out" ;; esac

# Presets merge skips duplicates by id or name.
PF="$TMP/presets.json"
printf '{"byAccount":{"acct-old":{"presets":[{"id":"1","name":"x"},{"id":"2","name":"y"}]},"acct-new":{"presets":[{"id":"9","name":"y"}]}}}\n' > "$PF"
out="$(run presets --src-account acct-old --dst-account acct-new --file "$PF")"
case "$out" in *"['x']"*) ;; *) fail "presets: $out" ;; esac
out="$(run presets --src-account acct-old --dst-account acct-new --file "$TMP/none.json")"
case "$out" in *skipped*) ;; *) fail "missing presets file: $out" ;; esac

echo "PASS restart-sessions"
