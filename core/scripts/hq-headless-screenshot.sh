#!/usr/bin/env bash
# hq-core: public
# hq-headless-screenshot.sh — capture one screenshot with a throwaway Chrome profile.
#
# Usage:
#   hq-headless-screenshot.sh <url-or-file> <output.png>
#
# Always passes --user-data-dir to a temp directory and deletes it on exit so
# default Chrome-headless scoped_dir caches are not left behind.
#
# Env:
#   CHROME_BIN — Chrome/Chromium binary (optional)
#   HQ_HEADLESS_CHROME_MAC_APP — macOS app binary to try first
#     (default /Applications/Google Chrome.app/Contents/MacOS/Google Chrome)
#   HQ_HEADLESS_CHROME_WINDOW — window size WxH (default 1280,800)

set -euo pipefail

usage() { sed -n '3,15p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

die() { echo "hq-headless-screenshot: $*" >&2; exit 1; }

find_chrome() {
  if [ -n "${CHROME_BIN:-}" ]; then
    [ -x "$CHROME_BIN" ] || die "CHROME_BIN is not executable"
    printf '%s\n' "$CHROME_BIN"
    return 0
  fi
  local c
  for c in \
      "${HQ_HEADLESS_CHROME_MAC_APP:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}" \
      google-chrome \
      google-chrome-stable \
      chromium \
      chromium-browser
  do
    if [ -x "$c" ]; then
      printf '%s\n' "$c"
      return 0
    fi
    if command -v "$c" >/dev/null 2>&1; then
      command -v "$c"
      return 0
    fi
  done
  return 1
}

[ "$#" -eq 2 ] || { usage >&2; exit 2; }
src=$1
out=$2
[ -n "$src" ] && [ -n "$out" ] || { usage >&2; exit 2; }

chrome=$(find_chrome) || die "Chrome/Chromium not found; set CHROME_BIN"

case "$src" in
  http://*|https://*|file://*|data:*) ;;
  *)
    [ -f "$src" ] || die "input file not found: $src"
    case "$src" in
      */*)
        src_dir=${src%/*}
        src_base=${src##*/}
        [ -n "$src_dir" ] || src_dir=/
        ;;
      *)
        src_dir=.
        src_base=$src
        ;;
    esac
    src_dir=$(cd "$src_dir" && pwd) || die "could not resolve input path: $src"
    src="file://${src_dir}/${src_base}"
    ;;
esac

profile=$(mktemp -d "${TMPDIR:-/tmp}/hq-chrome-profile.XXXXXX") || die "could not create temp profile"
cleanup() { rm -rf -- "$profile"; }
trap cleanup EXIT

window="${HQ_HEADLESS_CHROME_WINDOW:-1280,800}"

"$chrome" \
  --headless=new \
  --disable-gpu \
  --no-first-run \
  --user-data-dir="$profile" \
  --window-size="$window" \
  --screenshot="$out" \
  "$src"
