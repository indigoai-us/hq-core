#!/usr/bin/env bash
# og-inject.test.sh — regression coverage for og-inject.sh.
# Asserts: tags injected, existing-image preference, author-owned pages skipped,
# subdir URL resolution, hq-deploy card image when a base URL is set (from the
# deploy API base when given, else api.<rest of the app host>, on hq.work,
# indigo-hq.com and a custom base domain), placeholder PNG validity when it is
# not, idempotency, the in-place rewrite of a legacy card.png tag to card.jpg,
# and og:video (hq-deploy preview.mp4, a build-supplied og*.mp4, none without a
# base URL, and a video-only block on author-tagged pages that have no og:video).
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OG="$SCRIPT_DIR/og-inject.sh"
# og-inject.sh forwards to `hq deploy og-inject` (hq-cli 5.345.311 or later).
bash "$SCRIPT_DIR/../../../../core/scripts/hq-cli-floor-check.sh" og-inject.test.sh 5.345.311 >/dev/null 2>&1
floor_rc=$?
[ "$floor_rc" -ne 127 ] || { echo "SKIP: needs hq-cli 5.345.311 or later on PATH (og-inject runs in the CLI)"; exit 0; }
[ "$floor_rc" -eq 0 ] || { echo "FAIL: hq-cli version check failed (exit $floor_rc)"; exit 1; }
FAIL=0
pass() { printf '  ok   %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1"; FAIL=1; }
have() { grep -q "$1" "$2" 2>/dev/null; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/sub"
cat > "$TMP/index.html" <<'H'
<!doctype html><html><head><title>Quarterly Report</title>
<meta name="description" content="Numbers for the quarter."></head><body></body></html>
H
cat > "$TMP/sub/about.html" <<'H'
<!doctype html><html><head><title>About</title></head><body><p>Paragraph fallback description.</p></body></html>
H
cat > "$TMP/owned.html" <<'H'
<!doctype html><html><head><title>Owned</title><meta property="og:title" content="Author"></head><body></body></html>
H

RES="$("$OG" "$TMP" "https://demo.hq.work" "Report App" "https://api.hq.work")"

echo "result: $RES"
[ "$(echo "$RES" | jq -r '.injected')" = "2" ] && pass "injected 2 pages (skips owned.html)" || fail "expected injected=2"
[ "$(echo "$RES" | jq -r '.image')" = "card" ] && pass "image uses hq-deploy card" || fail "expected image=card"
[ "$(echo "$RES" | jq -r '.changed')" = "true" ] && pass "changed=true" || fail "expected changed=true"

have 'property="og:title" content="Quarterly Report"' "$TMP/index.html" && pass "og:title from <title>" || fail "og:title missing"
have 'property="og:description" content="Numbers for the quarter."' "$TMP/index.html" && pass "og:description from meta" || fail "og:description missing"
have 'property="og:image" content="https://api.hq.work/api/public/apps/demo/card.jpg"' "$TMP/index.html" && pass "og:image is the generated card" || fail "og:image wrong"
have 'name="twitter:image" content="https://api.hq.work/api/public/apps/demo/card.jpg"' "$TMP/index.html" && pass "twitter:image is the generated card" || fail "twitter:image wrong"
[ ! -e "$TMP/_hq-og.png" ] && pass "no placeholder PNG written when base url set" || fail "placeholder PNG written despite base url"
have 'name="twitter:card" content="summary_large_image"' "$TMP/index.html" && pass "twitter large card" || fail "twitter:card wrong"
have 'property="og:url" content="https://demo.hq.work/"' "$TMP/index.html" && pass "root url normalized" || fail "root og:url wrong"

have 'property="og:url" content="https://demo.hq.work/sub/about.html"' "$TMP/sub/about.html" && pass "subdir url" || fail "subdir og:url wrong"
have 'content="Paragraph fallback description."' "$TMP/sub/about.html" && pass "paragraph fallback desc" || fail "fallback desc missing"

[ "$(grep -c 'hq-deploy: social preview' "$TMP/owned.html")" = "0" ] && pass "author-owned page keeps its own tags" || fail "owned.html got a second tag set"
[ "$(echo "$RES" | jq -r '.videoAdded')" = "1" ] && pass "videoAdded=1 for the author-tagged page" || fail "expected videoAdded=1"
have 'property="og:video" content="https://api.hq.work/api/public/apps/demo/preview.mp4"' "$TMP/owned.html" && pass "author-tagged page gets og:video" || fail "owned.html og:video missing"
[ "$(grep -c 'property="og:title"' "$TMP/owned.html")" = "1" ] && have 'property="og:title" content="Author"' "$TMP/owned.html" && pass "author og:title kept, not duplicated" || fail "owned.html og:title changed"
[ "$(grep -c 'og:image' "$TMP/owned.html")" = "0" ] && pass "no og:image added to the author-tagged page" || fail "og:image added to owned.html"

# An author-tagged page with its own og:video is left alone; with no other
# pages to tag, nothing else is written either.
TMPA="$(mktemp -d)"; cat > "$TMPA/index.html" <<'H'
<!doctype html><html><head><meta property="og:title" content="A"><meta property="og:video" content="https://cdn.example.com/a.mp4"></head><body></body></html>
H
cp "$TMPA/index.html" "$TMPA/before.html.txt"
RESA="$("$OG" "$TMPA" "https://demo.hq.work" "A" "https://api.hq.work")"
cmp -s "$TMPA/index.html" "$TMPA/before.html.txt" && pass "author og:video page untouched" || fail "author og:video page modified"
[ "$(echo "$RESA" | jq -r '.videoAdded')" = "0" ] && [ "$(echo "$RESA" | jq -r '.changed')" = "false" ] && pass "nothing to do reports changed=false" || fail "expected no change: $RESA"
rm -rf "$TMPA"

# Without a base URL an author-tagged page is left alone (no absolute clip URL).
TMPB="$(mktemp -d)"; cat > "$TMPB/index.html" <<'H'
<!doctype html><html><head><meta property="og:title" content="B"></head><body></body></html>
H
RESB="$("$OG" "$TMPB" "" "B" "")"
[ "$(grep -c 'og:video' "$TMPB/index.html")" = "0" ] && [ ! -e "$TMPB/_hq-og.png" ] && pass "no base url: author page untouched, no placeholder" || fail "author page changed without base url: $RESB"
rm -rf "$TMPB"

# og:video: hq-deploy's preview.mp4 next to the card image
[ "$(echo "$RES" | jq -r '.video')" = "api" ] && pass "video uses hq-deploy preview.mp4" || fail "expected video=api"
have 'property="og:video" content="https://api.hq.work/api/public/apps/demo/preview.mp4"' "$TMP/index.html" && pass "og:video is the hq-deploy clip" || fail "og:video wrong"
have 'property="og:video:secure_url" content="https://api.hq.work/api/public/apps/demo/preview.mp4"' "$TMP/index.html" && pass "og:video:secure_url set" || fail "og:video:secure_url wrong"
have 'property="og:video:type" content="video/mp4"' "$TMP/index.html" && pass "og:video:type mp4" || fail "og:video:type missing"
have 'property="og:video:width" content="1200"' "$TMP/index.html" && have 'property="og:video:height" content="630"' "$TMP/index.html" && pass "og:video size" || fail "og:video size missing"
have 'property="og:video" content="https://api.hq.work/api/public/apps/demo/preview.mp4"' "$TMP/sub/about.html" && pass "og:video on subpages" || fail "subpage og:video missing"

# A build-supplied og*.mp4 wins over the hq-deploy clip
TMPV="$(mktemp -d)"; cat > "$TMPV/index.html" <<'H'
<!doctype html><html><head><title>Own clip</title></head><body></body></html>
H
printf 'fake' > "$TMPV/og-preview.mp4"
RESV="$("$OG" "$TMPV" "https://demo.hq.work" "Own" "https://api.hq.work")"
[ "$(echo "$RESV" | jq -r '.video')" = "existing" ] && pass "build clip preferred" || fail "expected video=existing: $RESV"
have 'property="og:video" content="https://demo.hq.work/og-preview.mp4"' "$TMPV/index.html" && pass "og:video is the build clip" || fail "build og:video wrong"
rm -rf "$TMPV"

# No-base-url path: placeholder fallback, relative image
TMP2="$(mktemp -d)"; cat > "$TMP2/index.html" <<'H'
<!doctype html><html><head><title>NoBase</title></head><body></body></html>
H
RES3="$("$OG" "$TMP2" "" "NoBase" "https://api.hq.work")"
[ "$(echo "$RES3" | jq -r '.image')" = "generated" ] && pass "placeholder generated when no base url" || fail "expected image=generated without base url"
have 'property="og:image" content="/_hq-og.png"' "$TMP2/index.html" && pass "relative image when no base url" || fail "relative image path wrong"
[ "$(echo "$RES3" | jq -r '.video')" = "none" ] && pass "no video without base url" || fail "expected video=none without base url"
[ "$(grep -c 'og:video' "$TMP2/index.html")" = "0" ] && pass "no og:video tag without base url" || fail "og:video written without base url"

# Valid 1200x630 PNG
python3 - "$TMP2/_hq-og.png" <<'PY' && pass "valid 1200x630 PNG" || fail "PNG invalid"
import struct,sys
d=open(sys.argv[1],'rb').read()
ok = d[:8]==bytes([137,80,78,71,13,10,26,10])
w,h=struct.unpack('>II',d[16:24])
sys.exit(0 if (ok and w==1200 and h==630) else 1)
PY

# Idempotency: a second run injects nothing new
RES2="$("$OG" "$TMP" "https://demo.hq.work" "Report App" "https://api.hq.work")"
[ "$(echo "$RES2" | jq -r '.injected')" = "0" ] && pass "idempotent (re-run injects 0)" || fail "second run re-injected"
[ "$(grep -c 'property="og:video" ' "$TMP/index.html")" = "1" ] && pass "one og:video tag after re-run" || fail "og:video duplicated"
[ "$(echo "$RES2" | jq -r '.videoAdded')" = "0" ] && [ "$(grep -c 'property="og:video" ' "$TMP/owned.html")" = "1" ] && pass "author-tagged page not re-tagged" || fail "owned.html og:video duplicated"

rm -rf "$TMP2"

# Legacy page already carrying a card.png tag: re-run rewrites it to card.jpg
# in place and does not add a second tag. The page was published on
# indigo-hq.com by an older version; its tag host is left as it is.
TMP4="$(mktemp -d)"; cat > "$TMP4/index.html" <<'H'
<!doctype html><html><head>
  <!-- hq-deploy: social preview tags -->
  <meta property="og:title" content="Legacy">
  <meta property="og:image" content="https://api.indigo-hq.com/api/public/apps/demo/card.png">
  <meta name="twitter:image" content="https://api.indigo-hq.com/api/public/apps/demo/card.png">
<title>Legacy</title></head><body><img src="/api/public/apps/demo/card.png"></body></html>
H
RES5="$("$OG" "$TMP4" "https://demo.indigo-hq.com" "Legacy")"
[ "$(echo "$RES5" | jq -r '.rewritten')" = "1" ] && [ "$(echo "$RES5" | jq -r '.injected')" = "0" ] && pass "legacy page rewritten, not re-injected" || fail "legacy rewrite result wrong: $RES5"
[ "$(grep -c 'property="og:image" content="https://api.indigo-hq.com/api/public/apps/demo/card.jpg"' "$TMP4/index.html")" = "1" ] && pass "legacy og:image now card.jpg (one tag)" || fail "legacy og:image not rewritten to a single card.jpg tag"
[ "$(grep -c 'name="twitter:image" content="https://api.indigo-hq.com/api/public/apps/demo/card.jpg"' "$TMP4/index.html")" = "1" ] && pass "legacy twitter:image now card.jpg (one tag)" || fail "legacy twitter:image not rewritten to a single card.jpg tag"
[ "$(grep -c 'og:title' "$TMP4/index.html")" = "1" ] && pass "no second tag block added" || fail "second og block added"
have '<img src="/api/public/apps/demo/card.png">' "$TMP4/index.html" && pass "non-meta card.png reference left alone" || fail "body img was rewritten"
RES6="$("$OG" "$TMP4" "https://demo.indigo-hq.com" "Legacy")"
[ "$(echo "$RES6" | jq -r '.rewritten')" = "0" ] && [ "$(echo "$RES6" | jq -r '.changed')" = "false" ] && pass "legacy rewrite idempotent" || fail "legacy rewrite not idempotent: $RES6"
rm -rf "$TMP4"

# Existing preview image still wins over the card
TMP3="$(mktemp -d)"; cat > "$TMP3/index.html" <<'H'
<!doctype html><html><head><title>Img</title></head><body></body></html>
H
cp /dev/null "$TMP3/og.png"
RES4="$("$OG" "$TMP3" "https://demo.hq.work" "Img" "https://api.hq.work")"
[ "$(echo "$RES4" | jq -r '.image')" = "existing" ] && have 'content="https://demo.hq.work/og.png"' "$TMP3/index.html" && pass "existing og image preferred over card" || fail "existing image not preferred"
rm -rf "$TMP3"

# Card host: the API base argument wins; without it the card host is derived
# from the app URL, so older callers and old indigo-hq.com links keep working.
card_case() {  # card_case <label> <base_url> <api_base> <expected og:image> <expected og:url>
  local d res
  d="$(mktemp -d)"
  printf '%s\n' '<!doctype html><html><head><title>Card</title></head><body></body></html>' > "$d/index.html"
  res="$("$OG" "$d" "$2" "Card" "$3")"
  if [ "$(echo "$res" | jq -r '.image')" = "card" ] \
    && have "property=\"og:image\" content=\"$4\"" "$d/index.html" \
    && have "name=\"twitter:image\" content=\"$4\"" "$d/index.html" \
    && have "property=\"og:url\" content=\"$5\"" "$d/index.html"; then
    pass "$1"
  else
    fail "$1: $res $(grep -o 'og:image" content="[^"]*"' "$d/index.html")"
  fi
  rm -rf "$d"
}
card_case "hq.work app, no API base -> api.hq.work card" \
  "https://demo.hq.work" "" "https://api.hq.work/api/public/apps/demo/card.jpg" "https://demo.hq.work/"
card_case "indigo-hq.com app, no API base -> api.indigo-hq.com card (older callers)" \
  "https://demo.indigo-hq.com" "" "https://api.indigo-hq.com/api/public/apps/demo/card.jpg" "https://demo.indigo-hq.com/"
card_case "indigo-hq.com app URL from the API, deployed through api.hq.work" \
  "https://demo.indigo-hq.com" "https://api.hq.work" "https://api.hq.work/api/public/apps/demo/card.jpg" "https://demo.indigo-hq.com/"
card_case "custom base domain: card from the deploy API, og:url on the custom host" \
  "https://docs.acme.example" "https://api.hq.work/" "https://api.hq.work/api/public/apps/docs/card.jpg" "https://docs.acme.example/"
card_case "malformed API base is ignored" \
  "https://demo.hq.work" "not a url" "https://api.hq.work/api/public/apps/demo/card.jpg" "https://demo.hq.work/"
card_case "non-https API base is ignored" \
  "https://demo.hq.work" "http://api.example.test" "https://api.hq.work/api/public/apps/demo/card.jpg" "https://demo.hq.work/"
card_case "API base path is dropped, origin kept" \
  "https://demo.hq.work" "https://api.hq.work/api" "https://api.hq.work/api/public/apps/demo/card.jpg" "https://demo.hq.work/"

if [ "$FAIL" = "0" ]; then echo "ALL PASS"; exit 0; else echo "FAILURES"; exit 1; fi
