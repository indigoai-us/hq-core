#!/usr/bin/env bash
# Tests for core/scripts/ci/native-pin-check.sh. Builds a throwaway git
# repository and a stand-in hq-cli pin tree, then checks which pull request
# diffs pass and which fail.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$SCRIPT_DIR/../ci/native-pin-check.sh"
[ -f "$CHECK" ] || { echo "FAIL: missing $CHECK" >&2; exit 1; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/native-pin-check-test.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

if command -v sha256sum >/dev/null 2>&1; then
  sha() { sha256sum "$1" | awk '{print $1}'; }
else
  sha() { shasum -a 256 "$1" | awk '{print $1}'; }
fi

pass=0
failures=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
not_ok() { failures=$((failures + 1)); printf 'not ok - %s\n' "$1"; }

repo="$tmp/repo"
pins="$tmp/hq-cli"
mkdir -p "$repo/.claude/hooks" "$repo/core/scripts/lib" "$repo/docs" \
  "$pins/crates/hq-hook/src" "$pins/src/lib/hook-engine"
g() { git -C "$repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
g init -q -b main

printf '#!/bin/bash\necho guard v1\n' > "$repo/.claude/hooks/pinned-guard.sh"
printf '#!/bin/bash\necho lib v1\n' > "$repo/core/scripts/pinned-lib.sh"
printf '#!/bin/bash\necho unpinned\n' > "$repo/.claude/hooks/other.sh"
printf '#!/bin/bash\necho registered v1\n' > "$repo/.claude/hooks/registered.sh"
printf '#!/bin/bash\necho adapter v1\n' > "$repo/core/scripts/lib/hook-adapter-core.sh"
printf 'notes\n' > "$repo/docs/readme.md"
: > "$repo/docs/empty.txt"
g add -A
g commit -q -m base
base="$(g rev-parse HEAD)"

guard_v1="$(sha "$repo/.claude/hooks/pinned-guard.sh")"
lib_v1="$(sha "$repo/core/scripts/pinned-lib.sh")"
registered_v1="$(sha "$repo/.claude/hooks/registered.sh")"
adapter_v1="$(sha "$repo/core/scripts/lib/hook-adapter-core.sh")"
empty="$(sha "$repo/docs/empty.txt")"

# The stand-in hq-cli tree has the pin sources hq-cli keeps since it dropped
# crates/hq-hook/core-pins.json. Each file is pinned in one source only: the
# guard in the Stop compatibility JSON, the library in a Rust table,
# registered.sh in a coverage.ts list and the adapter core in
# adapter-core-pin.ts. The empty file's hash appears in a source and must
# never count.
cat > "$pins/src/lib/hook-engine/native-stop-compatibility.json" <<EOF
{"registry":{"guard":30},"generations":{"guard":{".claude/hooks/pinned-guard.sh":["$guard_v1"]}}}
EOF
cat > "$pins/crates/hq-hook/src/ports.rs" <<EOF
const PINS: &[(&str, &[&str])] = &[("core/scripts/pinned-lib.sh", &["$lib_v1"]), ("x", &["$empty"])];
EOF
cat > "$pins/src/lib/hook-engine/coverage.ts" <<EOF
export const REGISTERED_PINS = { '.claude/hooks/registered.sh': ['$registered_v1'] };
EOF
cat > "$pins/src/lib/hook-engine/adapter-core-pin.ts" <<EOF
export const CLASSIFYING_ADAPTER_CORE_SHA256 = '$adapter_v1';
EOF

# branch NAME MESSAGE CHANGE...: a branch off base with one commit.
branch() {
  local name="$1" message="$2"
  shift 2
  g checkout -q -B "$name" "$base"
  "$@"
  g add -A
  g commit -q --allow-empty -m "$message"
  g rev-parse HEAD
}
edit_guard() { printf '#!/bin/bash\necho guard v2\n' > "$repo/.claude/hooks/pinned-guard.sh"; }
edit_lib() { printf '#!/bin/bash\necho lib v2\n' > "$repo/core/scripts/pinned-lib.sh"; }
edit_other() { printf '#!/bin/bash\necho unpinned v2\n' > "$repo/.claude/hooks/other.sh"; printf 'more\n' >> "$repo/docs/readme.md"; }
edit_empty() { printf 'now has text\n' > "$repo/docs/empty.txt"; }
delete_guard() { rm "$repo/.claude/hooks/pinned-guard.sh"; }
rename_guard() { g mv .claude/hooks/pinned-guard.sh .claude/hooks/renamed-guard.sh; }
chmod_guard() { chmod +x "$repo/.claude/hooks/pinned-guard.sh"; }
add_new() { printf 'new\n' > "$repo/.claude/hooks/new-hook.sh"; }

# expect EXIT DESCRIPTION HEAD [BODY] [PINS]
expect() {
  local want="$1" desc="$2" head="$3" body="${4:-}" pin_dir="${5:-$pins}"
  local args=(--repo "$repo" --base "$base" --head "$head" --pins "$pin_dir")
  if [ -n "$body" ]; then
    printf '%s' "$body" > "$tmp/body.txt"
    args+=(--pr-body-file "$tmp/body.txt")
  fi
  local got=0
  env -u GITHUB_ACTIONS bash "$CHECK" "${args[@]}" > "$tmp/out.txt" 2>&1 || got=$?
  if [ "$got" = "$want" ]; then
    ok "$desc"
  else
    not_ok "$desc (exit $got, wanted $want)"
    sed 's/^/    /' "$tmp/out.txt"
  fi
}

h_guard="$(branch guard 'change the guard' edit_guard)"
expect 1 "changing a pinned hook script without an acknowledgement fails" "$h_guard"
if grep -qF ".claude/hooks/pinned-guard.sh" "$tmp/out.txt" && grep -qF "src/lib/hook-engine/native-stop-compatibility.json" "$tmp/out.txt"; then
  ok "the failure names the file and where hq-cli pins it"
else
  not_ok "the failure names the file and where hq-cli pins it"; sed 's/^/    /' "$tmp/out.txt"
fi
new_guard="$(sha "$repo/.claude/hooks/pinned-guard.sh")"
if grep -qF "$new_guard" "$tmp/out.txt"; then ok "the failure prints the new SHA-256"; else not_ok "the failure prints the new SHA-256"; fi

expect 0 "a body line 'Native-pin: pending hq-cli#N' acknowledges it" "$h_guard" $'Summary\r\n\r\nNative-pin: pending hq-cli#3480\r\n'
expect 0 "an owner/repo reference acknowledges it" "$h_guard" "Native-pin: pending indigoai-us/hq-cli#12"
expect 0 "a pull request URL acknowledges it" "$h_guard" "Native-pin: pending https://github.com/indigoai-us/hq-cli/pull/12"
expect 0 "a bash-fallback line with a reason acknowledges it" "$h_guard" "Native-pin: bash-fallback the port is being rewritten"
expect 1 "a bash-fallback line with no reason does not" "$h_guard" "Native-pin: bash-fallback"
expect 1 "'pending' with no hq-cli PR does not" "$h_guard" "Native-pin: pending"
expect 1 "a PR in another repository does not" "$h_guard" "Native-pin: pending indigoai-us/hq-core#5"
expect 1 "the line must start the line" "$h_guard" "see Native-pin: pending hq-cli#5"

h_trailer="$(branch trailer $'change the guard\n\nNative-pin: pending hq-cli#77' edit_guard)"
expect 0 "a commit message trailer acknowledges it" "$h_trailer"

h_lib="$(branch lib 'change the library' edit_lib)"
expect 1 "a file pinned only in a Rust pin table fails too" "$h_lib"

edit_registered() { printf '#!/bin/bash\necho registered v2\n' > "$repo/.claude/hooks/registered.sh"; }
edit_adapter() { printf '#!/bin/bash\necho adapter v2\n' > "$repo/core/scripts/lib/hook-adapter-core.sh"; }
h_registered="$(branch registered 'change a registered hook' edit_registered)"
expect 1 "a file pinned only in coverage.ts fails" "$h_registered"
if grep -qF "src/lib/hook-engine/coverage.ts" "$tmp/out.txt"; then
  ok "the failure names coverage.ts as where hq-cli pins it"
else
  not_ok "the failure names coverage.ts as where hq-cli pins it"; sed 's/^/    /' "$tmp/out.txt"
fi
h_adapter="$(branch adapter 'change the adapter core' edit_adapter)"
expect 1 "a file pinned only in adapter-core-pin.ts fails" "$h_adapter"
if grep -qF "src/lib/hook-engine/adapter-core-pin.ts" "$tmp/out.txt"; then
  ok "the failure names adapter-core-pin.ts as where hq-cli pins it"
else
  not_ok "the failure names adapter-core-pin.ts as where hq-cli pins it"; sed 's/^/    /' "$tmp/out.txt"
fi

# core-pins.json is gone from hq-cli; a stray copy is not a pin source.
h_unpinned_guard="$(branch unpinned-guard 'change the unpinned hook' edit_other)"
pins_stray="$tmp/hq-cli-stray"
cp -R "$pins" "$pins_stray"
other_v1="$(git -C "$repo" show "$base:.claude/hooks/other.sh" | { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi; } | awk '{print $1}')"
printf '{"releases":{"1":{"files":{".claude/hooks/other.sh":{"sha256":"%s"}}}}}\n' "$other_v1" > "$pins_stray/crates/hq-hook/core-pins.json"
expect 0 "a hash only in a leftover crates/hq-hook/core-pins.json is not read" "$h_unpinned_guard" "" "$pins_stray"

h_other="$(branch other 'unrelated change' edit_other)"
expect 0 "an unrelated change passes" "$h_other"

h_empty="$(branch empty 'fill an empty file' edit_empty)"
expect 0 "the empty file's hash is not treated as a pin" "$h_empty"

h_new="$(branch new 'add a hook' add_new)"
expect 0 "a new file passes" "$h_new"

h_chmod="$(branch chmod 'mode only' chmod_guard)"
expect 0 "a mode-only change to a pinned file passes" "$h_chmod"

h_delete="$(branch delete 'delete the guard' delete_guard)"
expect 1 "deleting a pinned file fails" "$h_delete"
expect 0 "deleting a pinned file passes with an acknowledgement" "$h_delete" "Native-pin: bash-fallback the hook is retired"

h_rename="$(branch rename 'rename the guard' rename_guard)"
expect 1 "renaming a pinned file fails (the old path disappears)" "$h_rename"

# hq-cli already pins the new bytes: the pin landed first.
pins_ahead="$tmp/hq-cli-ahead"
cp -R "$pins" "$pins_ahead"
printf '// new pin\nconst NEXT: &str = "%s";\n' "$new_guard" >> "$pins_ahead/crates/hq-hook/src/ports.rs"
expect 0 "passes when hq-cli already pins the new bytes" "$h_guard" "" "$pins_ahead"

# run_check EXIT DESCRIPTION ARGS...: run the check with explicit arguments.
run_check() {
  local want="$1" desc="$2" got=0
  shift 2
  env -u GITHUB_ACTIONS bash "$CHECK" "$@" > "$tmp/out.txt" 2>&1 || got=$?
  if [ "$got" = "$want" ]; then
    ok "$desc"
  else
    not_ok "$desc (exit $got, wanted $want)"
    sed 's/^/    /' "$tmp/out.txt"
  fi
}

# Acknowledgement lines that must not count.
expect 1 "the <reason> placeholder from the failure message does not acknowledge" "$h_guard" "Native-pin: bash-fallback <reason>"
expect 1 "a one-word bash-fallback reason does not acknowledge" "$h_guard" "Native-pin: bash-fallback ."
expect 1 "hq-cli#0 does not acknowledge" "$h_guard" "Native-pin: pending hq-cli#0"
expect 1 "a line inside an HTML comment does not acknowledge" "$h_guard" $'Summary\n<!--\nNative-pin: pending hq-cli#5\n-->\n'
expect 1 "a line inside a one-line HTML comment does not acknowledge" "$h_guard" "<!-- Native-pin: pending hq-cli#5 -->"
expect 1 "a line inside a fenced code block does not acknowledge" "$h_guard" $'```\nNative-pin: pending hq-cli#5\n```\n'
expect 0 "a line after a closed HTML comment and code fence still acknowledges" "$h_guard" $'<!-- template -->\n```\nexample\n```\nNative-pin: pending hq-cli#5\n'

# The base branch moved on after the PR branched. The check compares the
# merge result with the current base, as the pull_request merge commit does.
g checkout -q -B main "$base"
edit_lib
g add -A
g commit -q -m "main changes the library"
main_moved="$(g rev-parse HEAD)"
g merge -q --no-ff --no-edit -m "merge other" "$h_other" > /dev/null
merge_other="$(g rev-parse HEAD)"
run_check 0 "a change the base branch made after the branch point is not counted" \
  --repo "$repo" --base "$main_moved" --head "$merge_other" --pins "$pins"

# Stale branch: main rewrote a pinned file and hq-cli pins main's bytes; a
# branch cut before that edits another line of the same file. The merge
# changes main's pinned bytes, so it must fail.
printf 'line 1 v0\nline 2\nline 3\nline 4\nline 5 v0\n' > "$repo/core/scripts/multi.sh"
g checkout -q -B stale-base "$base"
g add -A
g commit -q -m "add multi.sh"
stale_base="$(g rev-parse HEAD)"
printf 'line 1 v1\nline 2\nline 3\nline 4\nline 5 v0\n' > "$repo/core/scripts/multi.sh"
g commit -q -am "main ports multi.sh v1"
stale_main="$(g rev-parse HEAD)"
multi_v1="$(sha "$repo/core/scripts/multi.sh")"
g checkout -q -B stale-pr "$stale_base"
printf 'line 1 v0\nline 2\nline 3\nline 4\nline 5 pr\n' > "$repo/core/scripts/multi.sh"
g commit -q -am "stale branch edits line 5"
stale_pr="$(g rev-parse HEAD)"
g checkout -q stale-base
g reset -q --hard "$stale_main"
g merge -q --no-ff --no-edit -m "merge stale-pr" "$stale_pr" > /dev/null
stale_merge="$(g rev-parse HEAD)"
pins_stale="$tmp/hq-cli-stale"
cp -R "$pins" "$pins_stale"
printf 'const MULTI: &str = "%s";\n' "$multi_v1" >> "$pins_stale/crates/hq-hook/src/ports.rs"
run_check 1 "a stale branch that changes the base's newly pinned bytes fails" \
  --repo "$repo" --base "$stale_main" --head "$stale_merge" --pins "$pins_stale"
g checkout -q -B stale-pr2 "$stale_base"
printf 'line 1 v0\nline 2\nline 3\nline 4\nline 5 pr2\n' > "$repo/core/scripts/multi.sh"
g commit -q -am $'stale branch edits line 5 again\n\nNative-pin: pending hq-cli#9'
g checkout -q -B stale-main2 "$stale_main"
g merge -q --no-ff --no-edit -m "merge stale-pr2" stale-pr2 > /dev/null
stale_merge2="$(g rev-parse HEAD)"
run_check 0 "a commit trailer on the merged branch acknowledges the stale-branch change" \
  --repo "$repo" --base "$stale_main" --head "$stale_merge2" --pins "$pins_stale"

# A path with commas (as core/hooks/PreToolUse/10-Edit,Write,MultiEdit--*.sh
# has) is escaped in the annotation.
g checkout -q -B comma-base "$base"
mkdir -p "$repo/core/hooks/PreToolUse"
printf 'echo comma v1\n' > "$repo/core/hooks/PreToolUse/10-Edit,Write--guard.sh"
g add -A
g commit -q -m "add comma path"
comma_base="$(g rev-parse HEAD)"
comma_v1="$(sha "$repo/core/hooks/PreToolUse/10-Edit,Write--guard.sh")"
printf 'echo comma v2\n' > "$repo/core/hooks/PreToolUse/10-Edit,Write--guard.sh"
g commit -q -am "edit comma path"
comma_head="$(g rev-parse HEAD)"
pins_comma="$tmp/hq-cli-comma"
cp -R "$pins" "$pins_comma"
printf 'const COMMA: &str = "%s";\n' "$comma_v1" >> "$pins_comma/crates/hq-hook/src/ports.rs"
got=0
GITHUB_ACTIONS=true bash "$CHECK" --repo "$repo" --base "$comma_base" --head "$comma_head" --pins "$pins_comma" > "$tmp/out.txt" 2>&1 || got=$?
if [ "$got" = 1 ] && grep -qF "::error file=core/hooks/PreToolUse/10-Edit%2CWrite--guard.sh,title=" "$tmp/out.txt"; then
  ok "a path with commas is escaped in the error annotation"
else
  not_ok "a path with commas is escaped in the error annotation (exit $got)"; sed 's/^/    /' "$tmp/out.txt"
fi

# A pinned file replaced by a directory of the same name is a removal.
g checkout -q -B to-dir "$base"
g rm -q .claude/hooks/pinned-guard.sh
mkdir -p "$repo/.claude/hooks/pinned-guard.sh"
printf 'x\n' > "$repo/.claude/hooks/pinned-guard.sh/inner"
g add -A
g commit -q -m "replace the guard with a directory"
run_check 1 "replacing a pinned file with a directory fails" \
  --repo "$repo" --base "$base" --head "$(g rev-parse HEAD)" --pins "$pins"

# A blob-less partial clone whose remote is gone cannot read the base copy of
# a changed file. That is an input error, never a pass.
g config uploadpack.allowFilter true
g config uploadpack.allowAnySHA1InWant true
partial="$tmp/partial"
git clone -q --filter=blob:none --no-checkout "file://$repo" "$partial" 2>/dev/null
mv "$repo" "$tmp/repo-moved"
if git -C "$partial" rev-parse --verify --quiet "$h_guard^{commit}" > /dev/null \
  && ! git -C "$partial" cat-file -e "$base:.claude/hooks/pinned-guard.sh" 2>/dev/null; then
  ok "the partial clone has the commits but not the blobs"
else
  not_ok "the partial clone has the commits but not the blobs"
fi
run_check 2 "a blob the partial clone cannot fetch is an input error" \
  --repo "$partial" --base "$base" --head "$h_guard" --pins "$pins"
if grep -qF "cannot read" "$tmp/out.txt"; then
  ok "the error says the files cannot be read"
else
  not_ok "the error says the files cannot be read"; sed 's/^/    /' "$tmp/out.txt"
fi
run_check 2 "an unrelated change in that clone is an input error too, not a pass" \
  --repo "$partial" --base "$base" --head "$h_other" --pins "$pins"
# In Actions, an input error raised inside a command substitution still
# reaches the log as an error annotation.
got=0
GITHUB_ACTIONS=true bash "$CHECK" --repo "$partial" --base "$base" --head "$h_guard" --pins "$pins" > /dev/null 2> "$tmp/err.txt" || got=$?
if [ "$got" = 2 ] && grep -qF "::error title=native-pin-check::cannot read" "$tmp/err.txt"; then
  ok "in Actions an input error is an error annotation on stderr"
else
  not_ok "in Actions an input error is an error annotation on stderr (exit $got)"; sed 's/^/    /' "$tmp/err.txt"
fi
mv "$tmp/repo-moved" "$repo"

empty_pins="$tmp/no-pins"
mkdir -p "$empty_pins"
expect 2 "a missing hq-cli pin tree is an input error, not a pass" "$h_other" "" "$empty_pins"

# The layout hq-cli had before it dropped core-pins.json no longer passes.
old_layout="$tmp/old-layout"
mkdir -p "$old_layout/crates/hq-hook/src"
cp "$pins/crates/hq-hook/src/ports.rs" "$old_layout/crates/hq-hook/src/"
printf '{"releases":{"1":{"files":{"x":{"sha256":"%s"}}}}}\n' "$guard_v1" > "$old_layout/crates/hq-hook/core-pins.json"
expect 2 "the old core-pins.json layout alone is an input error" "$h_other" "" "$old_layout"

# pins_without PATH: a copy of the stand-in tree with PATH removed.
pins_without() {
  local dir="$tmp/without-${1//\//_}"
  rm -rf "$dir"
  cp -R "$pins" "$dir"
  rm -rf "${dir:?}/$1"
  printf '%s' "$dir"
}
for source in crates/hq-hook/src src/lib/hook-engine/native-stop-compatibility.json \
  src/lib/hook-engine/coverage.ts src/lib/hook-engine/adapter-core-pin.ts; do
  expect 2 "a missing $source is an input error, not a pass" "$h_guard" "Native-pin: pending hq-cli#5" "$(pins_without "$source")"
  if grep -qF "no $source under" "$tmp/out.txt"; then
    ok "the error names the missing $source"
  else
    not_ok "the error names the missing $source"; sed 's/^/    /' "$tmp/out.txt"
  fi
done

bad_json="$tmp/bad-json"
cp -R "$pins" "$bad_json"
printf '{"generations": ["%s"' "$guard_v1" > "$bad_json/src/lib/hook-engine/native-stop-compatibility.json"
expect 2 "malformed native-stop-compatibility.json is an input error" "$h_other" "" "$bad_json"
if grep -qF "native-stop-compatibility.json under" "$tmp/out.txt" && grep -qF "is not JSON" "$tmp/out.txt"; then
  ok "the error says the JSON source does not parse"
else
  not_ok "the error says the JSON source does not parse"; sed 's/^/    /' "$tmp/out.txt"
fi

# A source that names no hash, or only the empty file's hash, has changed
# format; the other sources alone would under-report pins.
for source in src/lib/hook-engine/coverage.ts src/lib/hook-engine/adapter-core-pin.ts; do
  no_hash="$tmp/no-hash-${source//\//_}"
  rm -rf "$no_hash"
  cp -R "$pins" "$no_hash"
  printf 'export const NOTHING = %s;\n' "'$empty'" > "$no_hash/$source"
  expect 2 "$source naming no SHA-256 is an input error" "$h_other" "" "$no_hash"
done
no_hash_json="$tmp/no-hash-json"
cp -R "$pins" "$no_hash_json"
printf '{"registry":{}}\n' > "$no_hash_json/src/lib/hook-engine/native-stop-compatibility.json"
expect 2 "native-stop-compatibility.json naming no SHA-256 is an input error" "$h_other" "" "$no_hash_json"
no_hash_rust="$tmp/no-hash-rust"
cp -R "$pins" "$no_hash_rust"
printf 'const NONE: &[&str] = &[];\n' > "$no_hash_rust/crates/hq-hook/src/ports.rs"
expect 2 "a Rust source tree naming no SHA-256 is an input error" "$h_other" "" "$no_hash_rust"

got=0
env -u GITHUB_ACTIONS bash "$CHECK" --repo "$repo" --base "$base" > /dev/null 2>&1 || got=$?
if [ "$got" = 2 ]; then ok "missing arguments exit 2"; else not_ok "missing arguments exit 2 (exit $got)"; fi

got=0
GITHUB_ACTIONS=true bash "$CHECK" --repo "$repo" --base "$base" --head "$h_guard" --pins "$pins" > "$tmp/out.txt" 2>&1 || got=$?
if [ "$got" = 1 ] && grep -qF "::error file=.claude/hooks/pinned-guard.sh" "$tmp/out.txt"; then
  ok "in Actions the failure is an error annotation on the file"
else
  not_ok "in Actions the failure is an error annotation on the file (exit $got)"; sed 's/^/    /' "$tmp/out.txt"
fi

printf '%d passed, %d failed\n' "$pass" "$failures"
[ "$failures" -eq 0 ]
