#!/usr/bin/env bash
# Tests for core/scripts/ci/fetch-released-hq-cli-pins.sh and
# core/scripts/ci/released-hash-guard.sh. Builds a file:// registry laid out
# like registry.npmjs.org with stand-in hq-cli and hq-hook tarballs, and a
# throwaway git repository, then checks which fetches fail closed and which
# pull request diffs pass.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FETCH="$SCRIPT_DIR/../ci/fetch-released-hq-cli-pins.sh"
CHECK="$SCRIPT_DIR/../ci/released-hash-guard.sh"
[ -f "$FETCH" ] || { echo "FAIL: missing $FETCH" >&2; exit 1; }
[ -f "$CHECK" ] || { echo "FAIL: missing $CHECK" >&2; exit 1; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/released-hash-guard-test.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
unset GITHUB_ACTIONS

if command -v sha256sum >/dev/null 2>&1; then
  sha() { sha256sum "$1" | awk '{print $1}'; }
else
  sha() { shasum -a 256 "$1" | awk '{print $1}'; }
fi
# sri FILE: the registry's sha512 integrity string for FILE.
sri() { printf 'sha512-%s' "$(python3 -I -c 'import base64,hashlib,sys; print(base64.b64encode(hashlib.sha512(open(sys.argv[1],"rb").read()).digest()).decode())' "$1")"; }
text_sha() { printf '%b' "$1" > "$tmp/text"; sha "$tmp/text"; }

pass=0
failures=0
ok() { pass=$((pass + 1)); printf 'ok - %s\n' "$1"; }
not_ok() { failures=$((failures + 1)); printf 'not ok - %s\n' "$1"; }

# ---------------------------------------------------------------------------
# The file contents the repository holds, and their hashes.
GUARD_V1='#!/bin/bash\necho guard v1\n'
GUARD_V2='#!/bin/bash\necho guard v2\n'      # released
GUARD_V3='#!/bin/bash\necho guard v3\n'      # not released
ENGINE_V1='#!/bin/bash\necho engine v1\n'    # pinned in the engine binary only
ENGINE_V2='#!/bin/bash\necho engine v2\n'
NEWNAMED_V1='#!/bin/bash\necho new named\n'
guard_v1="$(text_sha "$GUARD_V1")"
guard_v2="$(text_sha "$GUARD_V2")"
guard_v3="$(text_sha "$GUARD_V3")"
engine_v1="$(text_sha "$ENGINE_V1")"
adapter_pin="$(text_sha 'adapter\n')"
RETIRED_V1='#!/bin/bash\necho retired\n'      # released; accepted missing
retired_v1="$(text_sha "$RETIRED_V1")"
empty="$(text_sha '')"

# ---------------------------------------------------------------------------
# A registry tree. make_registry DIR VERSION builds a good one.
make_cli_pkg() {
  local root="$1" version="$2" engine_version="$3"
  mkdir -p "$root/package/dist/lib/hook-engine"
  printf '{"name":"@indigoai-us/hq-cli","version":"%s","optionalDependencies":{"@indigoai-us/hq-hook-darwin-arm64":"%s","@indigoai-us/hq-hook-linux-arm64":"%s"}}\n' \
    "$version" "$engine_version" "$engine_version" > "$root/package/package.json"
  cat > "$root/package/dist/lib/hook-engine/coverage.js" <<EOF
export const GUARD_PINS = [
    { relative: '.claude/hooks/guard.sh', accepted: ['$guard_v1', '$guard_v2'] },
    {
        relative: '.claude/hooks/retired.sh',
        accepted: ['$retired_v1'],
        missing: 'allowed',
    },
    { missing: 'allowed', relative: 'core/scripts/not-a-path.txt' },
];
const NEEDED = ['core/scripts/lib/named-later.sh', \`.claude/hooks/\${id}.sh\`];
EOF
  printf "export const CLASSIFYING_ADAPTER_CORE_SHA256 = '%s';\n" "$adapter_pin" > "$root/package/dist/lib/hook-engine/adapter-core-pin.js"
  printf '{"scripts":{".claude/hooks/hook-registry.json":["%s"],"core/scripts/x.sh":["%s"],"core/scripts/retired-json.sh":["%s"]},"acceptedMissing":["core/scripts/retired-json.sh"]}\n' "$adapter_pin" "$empty" "$retired_v1" \
    > "$root/package/dist/lib/hook-engine/native-stop-compatibility.json"
}
make_engine_pkg() {
  local root="$1" platform="$2" bin
  if [ "$platform" = darwin-arm64 ]; then
    bin="$root/package/bin/hq-hook.app/Contents/MacOS/hq-hook"
  else
    bin="$root/package/bin/hq-hook"
  fi
  mkdir -p "$(dirname "$bin")"
  printf '{"name":"@indigoai-us/hq-hook-%s"}\n' "$platform" > "$root/package/package.json"
  # Hex strings packed in rodata with no separator, as rustc lays them out,
  # behind other hex bytes so neither hash starts at a multiple of 64 within
  # the run of hex characters.
  printf '\177ELF\0\0core/scripts/engine-only.sh\0c0ffee%s%s\0' "$engine_v1" "$adapter_pin" > "$bin"
}
# publish REG NAME VERSION SRC: tar SRC into the registry and write the
# per-version document.
publish() {
  local reg="$1" name="$2" version="$3" src="$4" tgz
  mkdir -p "$reg/@indigoai-us/$name/-"
  tgz="$reg/@indigoai-us/$name/-/$name-$version.tgz"
  tar -czf "$tgz" -C "$src" package
  printf '{"name":"@indigoai-us/%s","version":"%s","dist":{"tarball":"file://%s","integrity":"%s"}}\n' \
    "$name" "$version" "$tgz" "$(sri "$tgz")" > "$reg/@indigoai-us/$name/$version"
}
make_registry() {
  local reg="$1" version="$2" engine_version="${3:-$2}" p
  rm -rf "$reg" "$reg.src"
  mkdir -p "$reg.src"
  make_cli_pkg "$reg.src/cli" "$version" "$engine_version"
  publish "$reg" hq-cli "$version" "$reg.src/cli"
  cp "$reg/@indigoai-us/hq-cli/$version" "$reg/@indigoai-us/hq-cli/latest"
  for p in darwin-arm64 linux-arm64; do
    make_engine_pkg "$reg.src/$p" "$p"
    publish "$reg" "hq-hook-$p" "$engine_version" "$reg.src/$p"
  done
}

# fetch_expect NAME WANT_RC REG [ARGS...]
fetch_expect() {
  local name="$1" want="$2" reg="$3" out="$tmp/out-$RANDOM$RANDOM" rc=0
  shift 3
  bash "$FETCH" --registry "file://$reg" --out "$out" "$@" > "$tmp/fetch.log" 2>&1 || rc=$?
  if [ "$rc" -eq "$want" ]; then ok "$name (exit $rc)"; else not_ok "$name: want exit $want, got $rc"; sed 's/^/    /' "$tmp/fetch.log"; fi
}

reg="$tmp/registry"

# --- fetch: the good case --------------------------------------------------
make_registry "$reg" 1.2.3
released="$tmp/released"
if bash "$FETCH" --registry "file://$reg" --out "$released" > "$tmp/fetch.log" 2>&1; then
  ok "fetch reads a published stable version"
else
  not_ok "fetch reads a published stable version"; sed 's/^/    /' "$tmp/fetch.log"
fi
[ "$(cat "$released/version" 2>/dev/null)" = "1.2.3" ] && ok "fetch records the version" || not_ok "fetch records the version"
for h in "$guard_v1" "$guard_v2" "$engine_v1" "$adapter_pin"; do
  grep -qxF "$h" "$released/hashes" 2>/dev/null && ok "fetch lists pin ${h:0:8}" || not_ok "fetch lists pin ${h:0:8}"
done
grep -qxF "$empty" "$released/hashes" && not_ok "fetch drops the empty file's hash" || ok "fetch drops the empty file's hash"
grep -qxF "$guard_v3" "$released/hashes" && not_ok "fetch does not invent the unreleased hash" || ok "fetch does not invent the unreleased hash"
grep -qxF ".claude/hooks/guard.sh" "$released/paths" && ok "fetch lists a named path" || not_ok "fetch lists a named path"
grep -qxF "core/scripts/lib/named-later.sh" "$released/paths" && ok "fetch lists a path named in an array" || not_ok "fetch lists a path named in an array"
grep -qxF ".claude/hooks/hook-registry.json" "$released/paths" && not_ok "fetch does not list a JSON config by name" || ok "fetch does not list a JSON config by name"
grep -q '\${' "$released/paths" && not_ok "fetch skips template literals" || ok "fetch skips template literals"
grep -qxF ".claude/hooks/retired.sh" "$released/missing-allowed" && ok "fetch lists a multi-line missing: 'allowed' pin as accepted missing" || not_ok "fetch lists a multi-line missing: 'allowed' pin as accepted missing"
grep -qxF "core/scripts/retired-json.sh" "$released/missing-allowed" && ok "fetch lists a JSON acceptedMissing path" || not_ok "fetch lists a JSON acceptedMissing path"
grep -qxF ".claude/hooks/guard.sh" "$released/missing-allowed" && not_ok "fetch does not mark a pin without missing: 'allowed' as accepted missing" || ok "fetch does not mark a pin without missing: 'allowed' as accepted missing"
grep -qxF "core/scripts/not-a-path.txt" "$released/missing-allowed" && not_ok "fetch keeps only script paths in missing-allowed" || ok "fetch keeps only script paths in missing-allowed"

make_registry "$reg" 1.2.3 1.2.2
fetch_expect "a CLI release reusing the previous engine version" 0 "$reg"
fetch_expect "an explicit CLI version reusing the previous engine version" 0 "$reg" --version 1.2.3
make_registry "$reg" 1.2.3 '^1.2.2'
fetch_expect "an engine dependency range fails closed" 2 "$reg"
make_registry "$reg" 1.2.3
printf '{"name":"@indigoai-us/hq-cli","version":"1.2.3"}\n' > "$reg.src/cli/package/package.json"
publish "$reg" hq-cli 1.2.3 "$reg.src/cli"
fetch_expect "a missing engine dependency fails closed" 2 "$reg"

# --- fetch: every failure is exit 2 ------------------------------------------
make_registry "$reg" 1.2.3
fetch_expect "an explicit stable --version" 0 "$reg" --version 1.2.3
fetch_expect "a version the registry does not have fails" 2 "$reg" --version 9.9.9
fetch_expect "a prerelease --version fails" 2 "$reg" --version 1.2.3-beta.1

rm "$reg/@indigoai-us/hq-cli/latest"
fetch_expect "a registry with no latest document fails" 2 "$reg"

make_registry "$reg" 1.2.3
printf '{"version":"1.2.4-beta.0"}\n' > "$reg/@indigoai-us/hq-cli/latest"
fetch_expect "a prerelease latest fails" 2 "$reg"

make_registry "$reg" 1.2.3
printf 'not json' > "$reg/@indigoai-us/hq-cli/1.2.3"
fetch_expect "a version document that is not JSON fails" 2 "$reg"

make_registry "$reg" 1.2.3
printf 'x' >> "$reg/@indigoai-us/hq-cli/-/hq-cli-1.2.3.tgz"
fetch_expect "a tarball that fails the sha512 integrity fails" 2 "$reg"

make_registry "$reg" 1.2.3
printf 'x' >> "$reg/@indigoai-us/hq-hook-linux-arm64/-/hq-hook-linux-arm64-1.2.3.tgz"
fetch_expect "an engine tarball that fails the integrity fails" 2 "$reg"

make_registry "$reg" 1.2.3
jq '.dist.integrity = "sha1-AAAA"' "$reg/@indigoai-us/hq-cli/1.2.3" > "$tmp/doc" && mv "$tmp/doc" "$reg/@indigoai-us/hq-cli/1.2.3"
fetch_expect "a document with no sha512 integrity fails" 2 "$reg"

make_registry "$reg" 1.2.3
mkdir -p "$tmp/elsewhere"
cp "$reg/@indigoai-us/hq-cli/-/hq-cli-1.2.3.tgz" "$tmp/elsewhere/"
jq --arg u "file://$tmp/elsewhere/hq-cli-1.2.3.tgz" '.dist.tarball = $u' "$reg/@indigoai-us/hq-cli/1.2.3" > "$tmp/doc" && mv "$tmp/doc" "$reg/@indigoai-us/hq-cli/1.2.3"
fetch_expect "a tarball URL outside the registry fails" 2 "$reg"

make_registry "$reg" 1.2.3
rm -rf "$reg/@indigoai-us/hq-hook-darwin-arm64"
fetch_expect "a missing engine package fails" 2 "$reg"

make_registry "$reg" 1.2.3
rm "$reg.src/linux-arm64/package/bin/hq-hook"
printf 'x\n' > "$reg.src/linux-arm64/package/bin/README"
publish "$reg" hq-hook-linux-arm64 1.2.3 "$reg.src/linux-arm64"
fetch_expect "an engine package with no hq-hook binary fails" 2 "$reg"

make_registry "$reg" 1.2.3
rm -rf "$reg.src/cli/package/dist/lib/hook-engine"
publish "$reg" hq-cli 1.2.3 "$reg.src/cli"
cp "$reg/@indigoai-us/hq-cli/1.2.3" "$reg/@indigoai-us/hq-cli/latest"
fetch_expect "an hq-cli tarball with no hook-engine directory fails" 2 "$reg"

make_registry "$reg" 1.2.3
printf 'export const NOTHING = 1;\n' > "$reg.src/cli/package/dist/lib/hook-engine/coverage.js"
publish "$reg" hq-cli 1.2.3 "$reg.src/cli"
fetch_expect "a coverage.js that names no hash fails (format changed)" 2 "$reg"

make_registry "$reg" 1.2.3
printf '\177ELF only an empty hash %s\n' "$empty" > "$reg.src/darwin-arm64/package/bin/hq-hook.app/Contents/MacOS/hq-hook"
publish "$reg" hq-hook-darwin-arm64 1.2.3 "$reg.src/darwin-arm64"
fetch_expect "an engine binary that names no pin fails" 2 "$reg"

make_registry "$reg" 1.2.3
rc=0
bash "$FETCH" --registry "http://127.0.0.1:9" --out "$tmp/out-http" > /dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] && ok "a plain http registry is refused" || not_ok "a plain http registry is refused (exit $rc)"
rc=0
bash "$FETCH" --registry "https://127.0.0.1:9" --out "$tmp/out-down" > /dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] && ok "an unreachable registry fails closed" || not_ok "an unreachable registry fails closed (exit $rc)"
mkdir -p "$tmp/out-full" && : > "$tmp/out-full/stale"
rc=0
bash "$FETCH" --registry "file://$reg" --out "$tmp/out-full" > /dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] && ok "a non-empty --out is refused" || not_ok "a non-empty --out is refused (exit $rc)"

# ---------------------------------------------------------------------------
# The guard, against the good fetch in $released.
repo="$tmp/repo"
mkdir -p "$repo/.claude/hooks" "$repo/core/scripts/lib" "$repo/docs"
g() { git -C "$repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
g init -q -b main
printf '%b' "$GUARD_V1" > "$repo/.claude/hooks/guard.sh"
printf '%b' "$ENGINE_V1" > "$repo/core/scripts/engine-only.sh"
printf '%b' "$RETIRED_V1" > "$repo/.claude/hooks/retired.sh"
printf '%b' "$RETIRED_V1" > "$repo/core/scripts/retired-json.sh"
printf '#!/bin/bash\necho other\n' > "$repo/.claude/hooks/other.sh"
printf 'notes\n' > "$repo/docs/readme.md"
g add -A
g commit -q -m base
base="$(g rev-parse HEAD)"

branch() {
  local name="$1"
  shift
  g checkout -q -B "$name" "$base"
  "$@"
  g add -A
  g commit -q --allow-empty -m "$name"
  g rev-parse HEAD
}

# guard_expect NAME WANT_RC HEAD [GREP...]: run the guard; every GREP must
# appear in its output.
guard_expect() {
  local name="$1" want="$2" head="$3" rc=0 pattern
  shift 3
  bash "$CHECK" --repo "$repo" --base "$base" --head "$head" --released "$released" > "$tmp/guard.log" 2>&1 || rc=$?
  if [ "$rc" -ne "$want" ]; then
    not_ok "$name: want exit $want, got $rc"; sed 's/^/    /' "$tmp/guard.log"; return
  fi
  for pattern in "$@"; do
    if ! grep -qF -- "$pattern" "$tmp/guard.log"; then
      not_ok "$name: output lacks '$pattern'"; sed 's/^/    /' "$tmp/guard.log"; return
    fi
  done
  ok "$name (exit $rc)"
}

h="$(branch unreleased sh -c "printf '%b' '$GUARD_V3' > '$repo/.claude/hooks/guard.sh'")"
guard_expect "a named pinned file changed to an unreleased hash fails" 1 "$h" \
  ".claude/hooks/guard.sh" "$guard_v3" "Land the hq-cli release that carries this hash first" "1.2.3"

h="$(branch released sh -c "printf '%b' '$GUARD_V2' > '$repo/.claude/hooks/guard.sh'")"
guard_expect "a named pinned file changed to a released hash passes" 0 "$h" "$guard_v2"

h="$(branch unpinned sh -c "printf 'changed\n' > '$repo/.claude/hooks/other.sh'; printf 'more\n' >> '$repo/docs/readme.md'; printf 'new\n' > '$repo/docs/new.md'")"
guard_expect "unpinned files pass" 0 "$h" "0 pinned file(s) checked"

h="$(branch delete-named rm "$repo/.claude/hooks/guard.sh")"
guard_expect "deleting a named pinned file fails" 1 "$h" ".claude/hooks/guard.sh is deleted" "stops naming this file"

h="$(branch delete-missing-allowed rm "$repo/.claude/hooks/retired.sh")"
guard_expect "deleting a named file the release accepts missing passes with a notice" 0 "$h" \
  "notice: .claude/hooks/retired.sh is deleted" "accepts it missing"

h="$(branch delete-json-missing-allowed rm "$repo/core/scripts/retired-json.sh")"
guard_expect "deleting a path in a JSON acceptedMissing list passes with a notice" 0 "$h" \
  "notice: core/scripts/retired-json.sh is deleted" "accepts it missing"

h="$(branch delete-allowed-and-named rm "$repo/.claude/hooks/retired.sh" "$repo/.claude/hooks/guard.sh")"
guard_expect "an accepted-missing deletion does not excuse a named one" 1 "$h" \
  ".claude/hooks/guard.sh is deleted" "stops naming this file"

old_released="$tmp/released-no-missing-allowed"
cp -R "$released" "$old_released"
rm -f "$old_released/missing-allowed"
rc=0
bash "$CHECK" --repo "$repo" --base "$base" --head "$(g rev-parse delete-missing-allowed)" --released "$old_released" > "$tmp/guard.log" 2>&1 || rc=$?
[ "$rc" -eq 1 ] && ok "a fetch with no missing-allowed list accepts nothing as missing (exit 1)" \
  || { not_ok "a fetch with no missing-allowed list accepts nothing as missing: want exit 1, got $rc"; sed 's/^/    /' "$tmp/guard.log"; }

h="$(branch engine-unreleased sh -c "printf '%b' '$ENGINE_V2' > '$repo/core/scripts/engine-only.sh'")"
guard_expect "a file pinned by hash only, changed to an unreleased hash, fails" 1 "$h" "core/scripts/engine-only.sh" "Land the hq-cli release"

h="$(branch delete-engine-only rm "$repo/core/scripts/engine-only.sh")"
guard_expect "deleting a file pinned by hash only passes with a notice" 0 "$h" "notice: core/scripts/engine-only.sh is deleted"

h="$(branch add-named sh -c "printf '%b' '$NEWNAMED_V1' > '$repo/core/scripts/lib/named-later.sh'")"
guard_expect "adding a file at a named path with an unreleased hash fails" 1 "$h" "core/scripts/lib/named-later.sh"

h="$(branch mode-only chmod +x "$repo/.claude/hooks/guard.sh")"
guard_expect "a mode-only change of a pinned file passes" 0 "$h" "bytes unchanged"

h="$(branch emptied sh -c ": > '$repo/.claude/hooks/guard.sh'")"
guard_expect "emptying a pinned file fails (the empty hash is never a pin)" 1 "$h" "$empty"

h="$(branch mixed sh -c "printf '%b' '$GUARD_V2' > '$repo/.claude/hooks/guard.sh'; printf '%b' '$ENGINE_V2' > '$repo/core/scripts/engine-only.sh'")"
guard_expect "one released and one unreleased change fails, naming only the unreleased file" 1 "$h" "1 pinned file(s)" "core/scripts/engine-only.sh"
if grep -q "error: .claude/hooks/guard.sh" "$tmp/guard.log"; then not_ok "the released change is not reported as an error"; else ok "the released change is not reported as an error"; fi

# Mutation: the same diff against a released list that also carries v3 passes,
# so the failure above comes from the hash list and nothing else.
cp -R "$released" "$tmp/released-v3"
printf '%s\n' "$guard_v3" >> "$tmp/released-v3/hashes"
h="$(branch unreleased2 sh -c "printf '%b' '$GUARD_V3' > '$repo/.claude/hooks/guard.sh'")"
rc=0
bash "$CHECK" --repo "$repo" --base "$base" --head "$h" --released "$tmp/released-v3" > "$tmp/guard.log" 2>&1 || rc=$?
[ "$rc" -eq 0 ] && ok "mutation: adding the new hash to the released list flips the result to pass" || not_ok "mutation: adding the new hash flips the result (exit $rc)"

# Mutation: a hash that only shares a prefix with a pin does not match.
cp -R "$released" "$tmp/released-prefix"
grep -vxF "$guard_v2" "$released/hashes" > "$tmp/released-prefix/hashes"
printf '%s0\n' "${guard_v2:0:63}" | grep -E '^[0-9a-f]{64}$' >> "$tmp/released-prefix/hashes" || true
h="$(branch released2 sh -c "printf '%b' '$GUARD_V2' > '$repo/.claude/hooks/guard.sh'")"
rc=0
bash "$CHECK" --repo "$repo" --base "$base" --head "$h" --released "$tmp/released-prefix" > "$tmp/guard.log" 2>&1 || rc=$?
[ "$rc" -eq 1 ] && ok "mutation: a near-miss hash does not count as released" || not_ok "mutation: a near-miss hash does not count as released (exit $rc)"

# Input errors are exit 2, never a pass.
rc=0; bash "$CHECK" --repo "$repo" --base "$base" --head "$h" --released "$tmp/nowhere" > /dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] && ok "a missing released directory is an input error" || not_ok "a missing released directory is an input error (exit $rc)"
cp -R "$released" "$tmp/released-bad"
printf 'not-a-hash\n' >> "$tmp/released-bad/hashes"
rc=0; bash "$CHECK" --repo "$repo" --base "$base" --head "$h" --released "$tmp/released-bad" > /dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] && ok "a malformed hash list is an input error" || not_ok "a malformed hash list is an input error (exit $rc)"
cp -R "$released" "$tmp/released-empty"
: > "$tmp/released-empty/hashes"
rc=0; bash "$CHECK" --repo "$repo" --base "$base" --head "$h" --released "$tmp/released-empty" > /dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] && ok "an empty hash list is an input error" || not_ok "an empty hash list is an input error (exit $rc)"
cp -R "$released" "$tmp/released-beta"
printf '1.2.4-beta.0\n' > "$tmp/released-beta/version"
rc=0; bash "$CHECK" --repo "$repo" --base "$base" --head "$h" --released "$tmp/released-beta" > /dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] && ok "a prerelease version is an input error" || not_ok "a prerelease version is an input error (exit $rc)"
rc=0; bash "$CHECK" --repo "$repo" --base deadbeef --head "$h" --released "$released" > /dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] && ok "an unknown base commit is an input error" || not_ok "an unknown base commit is an input error (exit $rc)"

printf '\n%d passed, %d failed\n' "$pass" "$failures"
[ "$failures" -eq 0 ]
