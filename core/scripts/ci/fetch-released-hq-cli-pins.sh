#!/usr/bin/env bash
# fetch-released-hq-cli-pins.sh: read the file pins of the latest stable
# published hq-cli from the public npm registry, for released-hash-guard.sh.
#
# hq-cli decides whether an installed hook file is one it knows by the file's
# SHA-256. A published version carries those hashes in two places:
#
#   @indigoai-us/hq-cli             dist/lib/hook-engine/ (coverage.js,
#                                   adapter-core-pin.js and the compatibility
#                                   JSON files): the registration pins
#   @indigoai-us/hq-hook-<platform> bin/hq-hook: the native engine's pins,
#                                   compiled in as hex strings
#
# The script resolves the registry's `latest` tag, refuses a prerelease,
# downloads the hq-cli tarball and the engine tarball of each platform in
# PLATFORMS at the exact versions declared in the CLI's optionalDependencies.
# It checks each tarball against the registry's sha512 integrity and writes into --out:
#
#   version     the hq-cli version read
#   hashes      every SHA-256 named in those files, one per line, sorted (the
#               empty file's hash is dropped)
#   paths       every repository path (under .claude/hooks/, core/, .codex/
#               or .grok/, with a script extension) that the
#               hook-engine files name as a quoted string, sorted
#   missing-allowed  the paths the release accepts as missing (a pin entry
#               with missing: 'allowed', or an acceptedMissing array in a
#               hook-engine JSON file), sorted; empty for older releases
#
# The registry needs no token: hq-cli and its engine packages are public.
# Nothing in a downloaded tarball is executed; only the named members are
# extracted, into a new directory.
#
# Any failure (network, HTTP status, a prerelease `latest`, an integrity
# mismatch, a missing member, a source with no hash) exits 2, so the caller
# fails closed.
#
# Usage:
#   fetch-released-hq-cli-pins.sh --out DIR [--registry URL] [--version X.Y.Z]
#
# --registry defaults to https://registry.npmjs.org. Tests pass a file://
# tree laid out like the registry. --version reads that stable version
# instead of `latest`.
set -euo pipefail

REGISTRY="https://registry.npmjs.org"
OUT=""
VERSION=""
SCOPE="@indigoai-us"
CLI_PACKAGE="hq-cli"
# The engine platforms whose pins count: the macOS and Linux arm64 builds.
PLATFORMS=(darwin-arm64 linux-arm64)
EMPTY_SHA256="e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

usage() {
  printf 'usage: %s --out DIR [--registry URL] [--version X.Y.Z]\n' "${0##*/}" >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --out) [ "$#" -ge 2 ] || usage; OUT="$2"; shift 2 ;;
    --registry) [ "$#" -ge 2 ] || usage; REGISTRY="${2%/}"; shift 2 ;;
    --version) [ "$#" -ge 2 ] || usage; VERSION="$2"; shift 2 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; usage ;;
  esac
done
[ -n "$OUT" ] || usage

fail() {
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    printf '::error title=released-hash-guard::%s\n' "$1" >&2
  else
    printf 'fetch-released-hq-cli-pins: %s\n' "$1" >&2
  fi
  exit 2
}

case "$REGISTRY" in
  https://* | file://*) ;;
  *) fail "registry $REGISTRY is neither https:// nor file://" ;;
esac

for tool in curl jq tar base64 od; do
  command -v "$tool" >/dev/null 2>&1 || fail "$tool is not installed"
done
if command -v sha512sum >/dev/null 2>&1; then
  sha512_hex() { sha512sum < "$1" | awk '{print $1}'; }
elif command -v shasum >/dev/null 2>&1; then
  sha512_hex() { shasum -a 512 < "$1" | awk '{print $1}'; }
else
  fail "neither sha512sum nor shasum is installed"
fi

mkdir -p "$OUT"
[ -z "$(ls -A "$OUT")" ] || fail "--out $OUT is not empty"
work="$(mktemp -d "${TMPDIR:-/tmp}/released-hq-cli-pins.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# get URL FILE: download, failing on any HTTP error.
get() {
  curl --fail --silent --show-error --location --proto '=https,file' \
    --retry 3 --retry-delay 2 --max-time 300 -o "$2" "$1" 2>"$work/curl.err" \
    || fail "cannot download $1: $(head -1 "$work/curl.err")"
}

STABLE_RE='^[0-9]+\.[0-9]+\.[0-9]+$'

# fetch_package NAME VERSION DEST: download one tarball named by the
# registry's per-version document, check its integrity, and extract it.
fetch_package() {
  local name="$1" version="$2" dest="$3" doc tarball integrity want got
  doc="$work/$name.json"
  get "$REGISTRY/$SCOPE/$name/$version" "$doc"
  jq -e . "$doc" > /dev/null 2>&1 || fail "$SCOPE/$name@$version: the registry document is not JSON"
  [ "$(jq -r '.version // empty' "$doc")" = "$version" ] || fail "$SCOPE/$name@$version: the registry document names another version"
  tarball="$(jq -r '.dist.tarball // empty' "$doc")"
  integrity="$(jq -r '.dist.integrity // empty' "$doc")"
  case "$tarball" in
    "$REGISTRY/$SCOPE/$name/-/"*.tgz) ;;
    *) fail "$SCOPE/$name@$version: tarball URL '$tarball' is not under $REGISTRY/$SCOPE/$name/-/" ;;
  esac
  case "$integrity" in
    sha512-?*) ;;
    *) fail "$SCOPE/$name@$version: the registry gives no sha512 integrity" ;;
  esac
  get "$tarball" "$work/$name.tgz"
  want="$(printf '%s' "${integrity#sha512-}" | base64 -d 2>/dev/null | od -An -v -tx1 | tr -d ' \n')" \
    || fail "$SCOPE/$name@$version: the integrity value is not base64"
  got="$(sha512_hex "$work/$name.tgz")"
  [ "${#want}" -eq 128 ] && [ "$want" = "$got" ] \
    || fail "$SCOPE/$name@$version: the tarball does not match the registry's sha512 integrity"
  mkdir -p "$dest"
  shift 3
  tar -xzf "$work/$name.tgz" -C "$dest" --no-same-owner --no-same-permissions "$@" 2>"$work/tar.err" \
    || fail "$SCOPE/$name@$version: cannot extract $*: $(head -1 "$work/tar.err")"
}

if [ -z "$VERSION" ]; then
  get "$REGISTRY/$SCOPE/$CLI_PACKAGE/latest" "$work/latest.json"
  VERSION="$(jq -r '.version // empty' "$work/latest.json" 2>/dev/null || true)"
  [ -n "$VERSION" ] || fail "the registry's latest $SCOPE/$CLI_PACKAGE document names no version"
fi
[[ "$VERSION" =~ $STABLE_RE ]] || fail "$SCOPE/$CLI_PACKAGE@$VERSION is not a stable version"

fetch_package "$CLI_PACKAGE" "$VERSION" "$work/cli" package/package.json package/dist/lib/hook-engine
cli_manifest="$work/cli/package/package.json"
engine_dir="$work/cli/package/dist/lib/hook-engine"
[ -d "$engine_dir" ] && [ ! -L "$engine_dir" ] || fail "$SCOPE/$CLI_PACKAGE@$VERSION has no dist/lib/hook-engine directory"
for f in coverage.js adapter-core-pin.js native-stop-compatibility.json; do
  [ -f "$engine_dir/$f" ] || fail "$SCOPE/$CLI_PACKAGE@$VERSION has no dist/lib/hook-engine/$f"
done
if [ -n "$(find "$work/cli" ! -type f ! -type d -print -quit)" ]; then
  fail "$SCOPE/$CLI_PACKAGE@$VERSION holds something other than regular files and directories"
fi

# collect_hashes FILE...: the 64-hex strings in the files, minus the empty
# file's hash. A source with none is an error: its format changed.
#
# hex_windows: every 64-character window of each run of 64 or more lowercase
# hex characters on stdin. A binary can store hashes back to back, or next to
# other hex bytes, so splitting a run into 64-character tokens from its start
# misreads every hash after the first one that does not start at a multiple of
# 64. Taking each offset keeps every embedded hash; a window that is not a real
# hash only adds a value no file will match.
hex_windows() {
  LC_ALL=C grep -aoE '[0-9a-f]{64,}' \
    | LC_ALL=C awk '{ n = length($0); for (i = 1; i <= n - 63; i++) print substr($0, i, 64) }'
}

collect_hashes() {
  local f
  for f in "$@"; do
    hex_windows < "$f" | grep -vxF "$EMPTY_SHA256" > "$work/one" || true
    [ -s "$work/one" ] || fail "${f#"$work"/} names no SHA-256; the pin format may have changed"
    cat "$work/one" >> "$work/hashes"
  done
}

: > "$work/hashes"
collect_hashes "$engine_dir/coverage.js" "$engine_dir/adapter-core-pin.js" "$engine_dir/native-stop-compatibility.json"
# The other hook-engine files may or may not name a hash; take what they name.
find "$engine_dir" -type f \( -name '*.js' -o -name '*.json' \) -print0 \
  | xargs -0 cat | hex_windows | grep -vxF "$EMPTY_SHA256" >> "$work/hashes" || true

engines=()
for platform in "${PLATFORMS[@]}"; do
  engine_package="$SCOPE/hq-hook-$platform"
  engine_version="$(jq -er --arg name "$engine_package" '.optionalDependencies[$name] | strings' "$cli_manifest")" \
    || fail "$SCOPE/$CLI_PACKAGE@$VERSION does not declare $engine_package in optionalDependencies"
  [[ "$engine_version" =~ $STABLE_RE ]] \
    || fail "$SCOPE/$CLI_PACKAGE@$VERSION does not declare an exact stable version for $engine_package"
  engines+=("$platform@$engine_version")
  fetch_package "hq-hook-$platform" "$engine_version" "$work/engine-$platform" package/bin
  # Linux ships bin/hq-hook; macOS ships it inside bin/hq-hook.app.
  if [ -n "$(find "$work/engine-$platform" ! -type f ! -type d -print -quit)" ]; then
    fail "$engine_package@$engine_version holds something other than regular files and directories"
  fi
  bin="$(find "$work/engine-$platform/package/bin" -type f -name hq-hook 2>/dev/null | head -1)"
  [ -n "$bin" ] || fail "$engine_package@$engine_version has no hq-hook binary under bin/"
  collect_hashes "$bin"
done

sort -u "$work/hashes" > "$OUT/hashes"

# Quoted repository script paths in the hook-engine files. JSON files the
# engine parses (hook-registry.json, settings.json) are configuration, not
# pinned bytes, so they are not listed by name. Template literals and
# paths built at run time are not listed; released-hash-guard.sh also treats a
# file as pinned when its base bytes hash to a released pin.
PATH_RE="(\\.claude/hooks|core|\\.codex|\\.grok)/[A-Za-z0-9_.,@+/-]+\\.(sh|cjs|mjs|js|py)"
find "$engine_dir" -type f \( -name '*.js' -o -name '*.json' \) -print0 \
  | xargs -0 cat | LC_ALL=C grep -oE "['\"]${PATH_RE}['\"]" | tr -d "'\"" | sort -u > "$OUT/paths" || true
[ -s "$OUT/paths" ] || fail "$SCOPE/$CLI_PACKAGE@$VERSION names no pinned path; the pin format may have changed"

# Paths the released hq-cli accepts as missing: a pin entry in a hook-engine
# .js file that carries both relative: '<path>' and missing: 'allowed' in one
# object literal, and any acceptedMissing array of paths in a hook-engine
# .json file. Deleting one of these is not a mismatch for that release. Older
# releases name none, so the file may be empty.
{
  find "$engine_dir" -type f -name '*.js' -print0 | xargs -0 cat \
    | LC_ALL=C perl -0777 -ne '
        while (/\{([^{}]*)\}/g) {
          my $o = $1;
          next unless $o =~ /\bmissing\s*:\s*[\x27"]allowed[\x27"]/;
          print "$1\n" if $o =~ /\brelative\s*:\s*[\x27"]([^\x27"]+)[\x27"]/;
        }'
  find "$engine_dir" -type f -name '*.json' -print0 \
    | xargs -0 -I{} jq -r '[.. | objects | .acceptedMissing? // empty | .[]? | strings] | .[]' {} 2>/dev/null
} | LC_ALL=C grep -xE "${PATH_RE}" | sort -u > "$OUT/missing-allowed" || true

printf '%s\n' "$VERSION" > "$OUT/version"
printf 'released hq-cli %s: %s pinned hashes, %s named paths, %s accepted missing (engines: %s)\n' \
  "$VERSION" "$(wc -l < "$OUT/hashes" | tr -d ' ')" "$(wc -l < "$OUT/paths" | tr -d ' ')" \
  "$(wc -l < "$OUT/missing-allowed" | tr -d ' ')" "${engines[*]}"
