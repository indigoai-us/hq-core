#!/usr/bin/env bash
# refresh-pricing.sh — rewrite the shipped pricing copy from the live endpoint.
#
# Fetches GET /v1/pricing on the HQ API base (HQ_PRO_API_URL -> HQ_API_URL ->
# HQ_VAULT_API_URL -> https://hqapi.hq.computer), writes it verbatim to
# core/knowledge/public/hq-core/pricing.json, and regenerates:
#   core/knowledge/public/hq-core/pricing-and-billing.md between
#     <!-- pricing:numbers:start --> and <!-- pricing:numbers:end -->
#   core/knowledge/public/hq-core/plans-and-pricing.md and
#   core/workers/public/setup/skills/pricing.md between
#     <!-- pricing:packs:start --> / <!-- pricing:packs:end --> and
#     <!-- pricing:cloudbots:start --> / <!-- pricing:cloudbots:end -->
# Everything outside those markers is hand-written and left untouched.
# The generated copy lists only Prepaid Credits packs and rough monthly Cloud
# Bot estimates. It never lists per-unit rates for workspace services.
#
# Usage: bash core/scripts/refresh-pricing.sh [--from-file <path>]
# Env:   HQ_PRICING_URL  override the endpoint URL
# Exit codes: 0 refreshed · 2 endpoint unreachable or invalid
#             3 usage, missing tool, or missing markers
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
URL="${HQ_PRICING_URL:-${HQ_PRO_API_URL:-${HQ_API_URL:-${HQ_VAULT_API_URL:-https://hqapi.hq.computer}}}/v1/pricing}"
DIR="$ROOT/core/knowledge/public/hq-core"
JSON="$DIR/pricing.json"
MD="$DIR/pricing-and-billing.md"
PLANS="$DIR/plans-and-pricing.md"
SKILL="$ROOT/core/workers/public/setup/skills/pricing.md"
FROM_FILE=""

while [ $# -gt 0 ]; do
  case "$1" in
    --from-file) FROM_FILE="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "refresh-pricing: unknown argument: $1" >&2; exit 3 ;;
  esac
done

command -v jq >/dev/null 2>&1 || { echo "refresh-pricing: jq is required" >&2; exit 3; }

has_markers() { # file marker-name
  grep -q "^<!-- pricing:$2:start -->\$" "$1" && grep -q "^<!-- pricing:$2:end -->\$" "$1"
}
for f in "$MD" "$PLANS" "$SKILL"; do
  [ -f "$f" ] || { echo "refresh-pricing: missing $f" >&2; exit 3; }
done
has_markers "$MD" numbers || { echo "refresh-pricing: numbers markers not found in $MD" >&2; exit 3; }
for f in "$PLANS" "$SKILL"; do
  for m in packs cloudbots; do
    has_markers "$f" "$m" || { echo "refresh-pricing: $m markers not found in $f" >&2; exit 3; }
  done
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if [ -n "$FROM_FILE" ]; then
  [ -f "$FROM_FILE" ] || { echo "refresh-pricing: file not found: $FROM_FILE" >&2; exit 3; }
  cp "$FROM_FILE" "$TMP/live.json"
else
  code="$(curl -sS --max-time 20 -o "$TMP/live.json" -w '%{http_code}' "$URL" 2>"$TMP/curl.err")" \
    || { echo "refresh-pricing: cannot reach $URL: $(tr -d '\n' <"$TMP/curl.err")" >&2; exit 2; }
  [ "$code" = "200" ] || { echo "refresh-pricing: $URL answered HTTP $code; nothing changed" >&2; exit 2; }
fi

jq -e '.version == 1 and (.plans | type == "array")' "$TMP/live.json" >/dev/null 2>&1 \
  || { echo "refresh-pricing: response is not a version-1 pricing statement; nothing changed" >&2; exit 2; }

# Refuse to drop a primary pricing block that the shipped copy already carries.
for block in prepaid usage signup; do
  if [ -f "$JSON" ] && jq -e --arg b "$block" '.[$b] != null' "$JSON" >/dev/null 2>&1 \
    && ! jq -e --arg b "$block" '.[$b] != null' "$TMP/live.json" >/dev/null 2>&1; then
    echo "refresh-pricing: the endpoint publishes no \`$block\` block but the shipped copy has one; nothing changed" >&2
    echo "refresh-pricing: wait until the endpoint publishes the block, then run this again" >&2
    exit 2
  fi
done

# Shared jq helpers: compact credits (25K, 2.5M) and comma dollars ($2,125).
DEFS='
  def trimz: tostring | sub("\\.0+$"; "");
  def compact: if . >= 1000000 then "\((. / 100000 | round) / 10 | trimz)M"
               elif . >= 1000 then "\(. / 1000 | round)K" else tostring end;
  def commas: (. | round | tostring) as $s
    | [$s | explode | reverse | _nwise(3) | reverse | implode] | reverse | join(",");
  def usd: if . == null then "contract" else "$\(commas)" end;
  def bots: [(.prepaid.skus // [])[] | select(.category == "compute")]
    | map({name: (.publicName | sub("^Cloud Machine, "; "")), cr: .creditsPerUnit});
  def botline: "- \(.name): about \(.cr | compact) credits ($\(.cr / 1000 | commas)) a month";
'

jq -r "$DEFS"'
  (.prepaid.packs // [])[] | "| \(.name) | \(.creditsGranted | compact) | \(.priceUsd | usd) | \(.discountPct)% |"
' "$TMP/live.json" >"$TMP/plans-packs.md"
jq -r "$DEFS"'
  (.prepaid.packs // [])[]
  | "- \(.name): \(.creditsGranted | compact) credits for \(.priceUsd | usd)\(if .discountPct > 0 then " (\(.discountPct)% off)" else "" end)"
' "$TMP/live.json" >"$TMP/skill-packs.md"
jq -r "$DEFS"'bots[] | botline' "$TMP/live.json" >"$TMP/bots.md"

jq -r "$DEFS"'
  def lim: if . == null then "unlimited" else tostring end;
  def gb: if . == null then "unlimited" else "\(. / 1073741824 | floor) GB" end;
  def free: {"deploys": "deploys", "dms": "DMs", "background-ai": "background AI"}[.] // .;
  "_Generated from pricing.json (statement generated \(.generatedAt)). Do not edit by hand; run core/scripts/refresh-pricing.sh._",
  "",
  (if .prepaid == null then empty else
    "### Prepaid Credits",
    "",
    "- Seat fee: \(.prepaid.seatPriceUsd | usd) (unlimited people and local bots).",
    "- \(.prepaid.creditsPerUsd | commas) credits = $1.00 at list price.",
    "- Starter credits: \(.prepaid.starterCreditsPerVault | compact) (\(.prepaid.starterCreditsPerVaultUsd | usd)), once per new vault. No monthly free allowance.",
    "- Expiry: starting December 28, 2026, credits expire 30 days after purchase or grant. HQ uses the soonest-expiring credits first.",
    "- Zero balance: cloud services pause while local HQ work, local search, sign-in and DMs keep running.",
    "",
    "#### Credit packs",
    "",
    "| Pack | Credits | Price | Discount |",
    "|---|---:|---:|---:|",
    ((.prepaid.packs // [])[] | "| \(.name) | \(.creditsGranted | compact) | \(.priceUsd | usd) | \(.discountPct)% |"),
    "",
    "#### Usage categories",
    "",
    "Cloud Bots, Workspace & Sync, Meetings and Hosted AI. Rough monthly cost of a Cloud Bot that runs all month:",
    "",
    (bots[] | botline),
    ""
  end),
  (if .usage == null then empty else
    "### Domains",
    "",
    "- Custom domains: \(.usage.domains.standardUsd | usd) standard, \(.usage.domains.premiumUsd | usd) premium, per \(.interval).",
    (if .usage.domains.purchase == null then empty else
      "- Domain purchase: registrar price plus \(.usage.domains.purchase.markupUsdPerYear | usd) a year, renewing \(.usage.domains.purchase.renewal) on the same basis\(if .usage.domains.purchase.chargedBeforeRenewal then ", charged before each renewal" else "" end)\(if .usage.domains.purchase.refundGraceDays then "; no refunds after a \(.usage.domains.purchase.refundGraceDays)-day grace period" else "" end)."
    end),
    "- Always free: \(.usage.free | map(free) | join(", ")), local files, local search, and sign-in.",
    ""
  end),
  (if .signup == null then empty else
    "### Signup",
    "",
    (.signup.options[] | "- \(.label) (`\(.id)`)"),
    (if .signup.selfHosted == null then empty else "- \(.signup.selfHosted.label): \(.signup.selfHosted.url)" end),
    ""
  end),
  "### Legacy plans (closed to new signups; existing accounts only, per \(.interval), \(.currency | ascii_upcase))",
  "",
  "| Plan | Price | Included agents | Members | Secrets | Deployments | Storage | Integrations | New signups |",
  "|---|---|---|---|---|---|---|---|---|",
  (.plans[] | "| \(.displayName) | \(.monthlyUsd | usd) | \(.includedAgents) | \(.included.users | lim) | \(.included.secrets | lim) | \(.included.deployments | lim) | \(.included.storageBytes | gb) | \(.included.integrations | lim) | \(if (.newSignupsUntil // null) == null then "open" else "closed from \(.newSignupsUntil[0:10])" end) |"),
  "",
  (if ((.addOns.outpost.diskTiers // []) | length) == 0 then empty else
    "### Legacy Outpost disk tiers (existing legacy subscriptions only, per \(.interval))",
    "",
    "| Disk | Price |",
    "|---|---|",
    (.addOns.outpost.diskTiers[] | "| \(.diskGb) GB | \(.monthlyUsd | usd) |"),
    ""
  end),
  "### Legacy add-ons and grandfathered Workforce",
  "",
  "- Legacy Outpost base: \(.addOns.outpost.monthlyUsd | usd) per \(.interval) (existing $80 Outposts keep $80 until they move).",
  (if .addOns.meetingHours == null then "- Legacy meeting hours: not priced."
   else "- Legacy Workforce meeting hours: \(.addOns.meetingHours.perHourUsd | usd) per hour, \(.addOns.meetingHours.includedHours) hours included." end),
  "- Grandfathered Workforce v1: \(.grandfather.monthlyUsd | usd) per \(.interval), \(.grandfather.includedAgents) included agent boxes (legacy subscribers only)."
' "$TMP/live.json" >"$TMP/numbers.md"

splice() { # in-file marker-name content-file out-file
  awk -v f="$3" -v s="<!-- pricing:$2:start -->" -v e="<!-- pricing:$2:end -->" '
    $0 == s { print; while ((getline l < f) > 0) print l; close(f); skip = 1; next }
    $0 == e { skip = 0 }
    !skip { print }
  ' "$1" >"$4"
}

splice "$MD" numbers "$TMP/numbers.md" "$TMP/md"
splice "$PLANS" packs "$TMP/plans-packs.md" "$TMP/plans.1"
splice "$TMP/plans.1" cloudbots "$TMP/bots.md" "$TMP/plans.md"
splice "$SKILL" packs "$TMP/skill-packs.md" "$TMP/skill.1"
splice "$TMP/skill.1" cloudbots "$TMP/bots.md" "$TMP/skill.md"

cp "$TMP/live.json" "$JSON"
cp "$TMP/md" "$MD"
cp "$TMP/plans.md" "$PLANS"
cp "$TMP/skill.md" "$SKILL"
echo "refresh-pricing: updated $JSON and the generated sections of $MD, $PLANS and $SKILL"
