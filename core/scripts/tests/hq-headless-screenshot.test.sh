#!/usr/bin/env bash
# hq-headless-screenshot.sh uses a throwaway profile and deletes it.

set -euo pipefail

SRC_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$SRC_ROOT/scripts/hq-headless-screenshot.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$TMP/bin"
cat > "$TMP/bin/fake-chrome" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "${FAKE_CHROME_ARGS:?}"
out=""
profile=""
prev=""
for a in "$@"; do
  case "$prev" in
    --screenshot=*) ;;
  esac
  case "$a" in
    --screenshot=*) out="${a#--screenshot=}" ;;
    --user-data-dir=*) profile="${a#--user-data-dir=}" ;;
  esac
  prev=$a
done
if [ -z "$out" ]; then
  echo "fake-chrome: missing --screenshot" >&2
  exit 1
fi
if [ -z "$profile" ] || [ ! -d "$profile" ]; then
  echo "fake-chrome: missing --user-data-dir" >&2
  exit 1
fi
printf 'ok\n' > "$out"
printf '%s\n' "$profile" > "${FAKE_CHROME_PROFILE:?}"
exit 0
EOF
chmod +x "$TMP/bin/fake-chrome" "$SCRIPT"

export CHROME_BIN="$TMP/bin/fake-chrome"
export FAKE_CHROME_ARGS="$TMP/args"
export FAKE_CHROME_PROFILE="$TMP/profile-used"
export TMPDIR="$TMP/tmp"
mkdir -p "$TMPDIR"

html="$TMP/page.html"
printf '<html><body>hi</body></html>\n' > "$html"
shot="$TMP/out.png"

bash "$SCRIPT" "$html" "$shot" || fail "helper exited nonzero"

[ -f "$shot" ] || fail "screenshot was not written"
grep -q -- '--headless=new' "$FAKE_CHROME_ARGS" || fail "missing --headless=new"
grep -q -- '--no-first-run' "$FAKE_CHROME_ARGS" || fail "missing --no-first-run"
grep -q -- '--user-data-dir=' "$FAKE_CHROME_ARGS" || fail "missing --user-data-dir"
grep -q -- "--screenshot=$shot" "$FAKE_CHROME_ARGS" || fail "missing --screenshot path"
grep -q -- 'file://' "$FAKE_CHROME_ARGS" || fail "local file was not file:// prefixed"

used=$(cat "$FAKE_CHROME_PROFILE")
[ -n "$used" ] || fail "fake chrome did not record the profile"
[ ! -e "$used" ] || fail "throwaway profile was not deleted: $used"

# Relative paths must become absolute file:// URLs, not file://page.html.
rel_dir="$TMP/relcwd"
mkdir -p "$rel_dir"
printf '<html><body>rel</body></html>\n' > "$rel_dir/page.html"
rm -f "$FAKE_CHROME_ARGS"
(
  cd "$rel_dir"
  bash "$SCRIPT" page.html "$TMP/rel.png"
) || fail "relative path helper failed"
[ -f "$TMP/rel.png" ] || fail "relative-path screenshot was not written"
grep -q -- "file://$rel_dir/page.html" "$FAKE_CHROME_ARGS" \
  || fail "relative path was not resolved to an absolute file:// URL: $(tr '\\n' ' ' < "$FAKE_CHROME_ARGS")"
if grep -q -- 'file://page.html$' "$FAKE_CHROME_ARGS" || grep -q -- 'file://page.html ' "$FAKE_CHROME_ARGS"; then
  fail "relative path was passed as file://page.html"
fi

if bash "$SCRIPT" "$TMP/no-such.html" "$TMP/no.png" >/dev/null 2>"$TMP/missing-file-err"; then
  fail "helper succeeded for a missing file"
fi
grep -q 'not found' "$TMP/missing-file-err" \
  || fail "missing file error was unclear: $(cat "$TMP/missing-file-err")"

# Control the Chrome lookup so these cases do not depend on whether the host
# has Chrome at /Applications or google-chrome/chromium on PATH (CI runners do).
# PATH holds only the tools the helper and fake Chrome need, never a browser.
BASH_BIN=$(command -v bash)
mkdir -p "$TMP/sys-bin"
for tool in bash mktemp rm; do
  ln -s "$(command -v "$tool")" "$TMP/sys-bin/$tool"
done
unset CHROME_BIN

# The macOS app seam is honored when CHROME_BIN is unset.
rm -f "$FAKE_CHROME_ARGS"
HQ_HEADLESS_CHROME_MAC_APP="$TMP/bin/fake-chrome" PATH="$TMP/sys-bin" \
  "$BASH_BIN" "$SCRIPT" "$html" "$TMP/seam.png" \
  || fail "helper did not use HQ_HEADLESS_CHROME_MAC_APP"
[ -f "$TMP/seam.png" ] || fail "seam screenshot was not written"

# No Chrome anywhere: missing app path and an empty PATH.
if HQ_HEADLESS_CHROME_MAC_APP="$TMP/no-such-chrome" PATH="$TMP/sys-bin" \
    "$BASH_BIN" "$SCRIPT" "$html" "$TMP/missing.png" >/dev/null 2>"$TMP/err"; then
  fail "helper succeeded without Chrome"
fi
[ ! -e "$TMP/missing.png" ] || fail "helper wrote a screenshot without Chrome"
grep -q 'not found' "$TMP/err" || fail "missing chrome error was unclear: $(cat "$TMP/err")"

echo "PASS: hq-headless-screenshot.test.sh"
