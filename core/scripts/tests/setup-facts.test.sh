#!/usr/bin/env bash
# /setup decides what to say from this one command, so it must tell a new
# person, a returning one and a teammate apart, and must never pass on the
# filler the desktop app writes when a company has no website.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

HQ="$TMP/hq"
mkdir -p "$HQ/core/scripts" "$HQ/companies/northwind/knowledge" "$HQ/personal/knowledge" \
  "$TMP/home/.hq" "$TMP/bin"
cp "$ROOT/core/scripts/setup-facts.sh" "$ROOT/core/scripts/setup-facts.mjs" \
  "$ROOT/core/scripts/setup-ai-apps.mjs" "$ROOT/core/scripts/setup-past-work.mjs" "$HQ/core/scripts/"
ln -s "$(command -v node)" "$TMP/bin/node"

signed_in() {
  cat > "$TMP/bin/hq" <<SH
#!/bin/sh
case "\$*" in
  "whoami --renew --json") echo '{"authenticated":$1,"email":"sara@example.com","personUid":"prs_sara"}' ;;
  "billing status --personal --json") cat "$TMP/billing.json" ;;
  "sync mode --show") cat "$TMP/memberships.txt" ;;
  "members list --company northwind --json") cat "$TMP/members.json" ;;
  *) exit 2 ;;
esac
SH
  chmod +x "$TMP/bin/hq"
}
facts() {
  env -i HOME="$TMP/home" PATH="$TMP/bin:/usr/bin:/bin" bash "$HQ/core/scripts/setup-facts.sh"
}
is() { # expression, expected JSON, what it protects
  local got
  got="$(facts | node -e '
    const f = JSON.parse(require("fs").readFileSync(0, "utf8"));
    console.log(JSON.stringify(eval(process.argv[1])));' "$1")"
  [ "$got" = "$2" ] || fail "$3: $1 was $got, expected $2"
}

signed_in true
cat > "$HQ/companies/manifest.yaml" <<'YAML'
companies:
  northwind:
    name: "Northwind"
    cloud: true
  lumen:
    name: Lumen
YAML
cat > "$TMP/home/.hq/onboarding-v2.json" <<'JSON'
{"displayName":"Sara Lind","state":{"path":"company"},"companyDraft":{"name":"Northwind","companySlug":"northwind"}}
JSON
cat > "$HQ/companies/northwind/knowledge/company-profile.md" <<'MD'
---
company: "Northwind"
industry: "Technology & Operations"
source: "deterministic"
---

# Northwind

## Overview

Shared HQ workspace for Northwind.
MD

# A new person.
is f.signedIn true "sign-in"
is f.person.firstName '"Sara"' "the name HQ already has must not be asked for"
is f.company.name '"Northwind"' "the company from the app"
is f.company.about null "filler must not be presented as fact"
is f.company.howWeWork null "a new company has not been set up"
is f.otherCompanies '["Lumen"]' "other companies"
is f.setupNote null "no earlier setup"
facts | grep -q "Technology & Operations" && fail "the made-up industry leaked into the facts"

# Credits are only mentioned when HQ itself says this person can earn them.
is '"rewards" in f' false "billing can't be read"
echo '{"billingMode":"credits","balance":{}}' > "$TMP/billing.json"
is '"rewards" in f' false "HQ offers this person no credits"
echo '{"billingMode":"credits","setupRewards":{"steps":[{"step":"invite","creditsLabel":"10K credits ($10)","paid":true}]}}' > "$TMP/billing.json"
is f.rewards.steps '[{"step":"invite","creditsLabel":"10K credits ($10)","paid":true}]' "what each step earns"
signed_in false
is '"rewards" in f' false "signed out"
signed_in true

# A company with a real website description.
sed -i.bak 's/"deterministic"/"website"/; s/^Shared HQ workspace.*/Refill packs for coffee shops./' \
  "$HQ/companies/northwind/knowledge/company-profile.md"
is f.company.about '"Refill packs for coffee shops."' "a description from their website is known"

# Someone a teammate invited goes through a different setup from the one who made the
# company, and only HQ's own team list tells them apart.
is f.joinedATeam null "HQ could not list the team"
is '"team" in f' false "HQ could not list the team"
member() { printf '{"person_id":"%s","name":"%s","role":"%s","status":"%s","email":"private@example.com"}' "$@"; }
echo "{\"members\":[$(member prs_ana 'Ana Ruiz' owner active)],\"outposts\":[]}" > "$TMP/members.json"
is f.joinedATeam null "a list without them in it says nothing about them"
echo "{\"members\":[$(member prs_sara 'Sara Lind' owner active),$(member prs_ana 'Ana Ruiz' member active)],\"outposts\":[]}" > "$TMP/members.json"
is f.joinedATeam false "she set the company up, and others joined her"
echo "{\"members\":[$(member prs_ana 'Ana Ruiz' owner active),$(member prs_sara 'Sara Lind' member active),$(member agt_bot Bot member active),$(member prs_old 'Old Friend' member revoked)],\"outposts\":[]}" > "$TMP/members.json"
is f.joinedATeam true "Ana invited her"
is f.team '{"yourRole":"member","others":[{"name":"Ana Ruiz","role":"owner"}]}' "people who are there now, without their addresses"
facts | grep -q "private@example.com" && fail "a teammate's address leaked into the facts"
mv "$TMP/home/.hq/onboarding-v2.json" "$TMP/onboarding.json"
is f.person.firstName '"Sara"' "HQ's team list knows her name when the app does not"
mv "$TMP/onboarding.json" "$TMP/home/.hq/onboarding-v2.json"
signed_in false
is f.joinedATeam null "signed out"
signed_in true

# Someone who was set up before, on a new computer.
printf '\n## How we work\n\nThe Lumen update takes Friday mornings.\n' \
  >> "$HQ/companies/northwind/knowledge/company-profile.md"
mkdir -p "$HQ/companies/northwind/skills/lumen-update" "$HQ/companies/northwind/projects/spring-launch"
is f.company.howWeWork '"The Lumen update takes Friday mornings."' "returning person"
is f.company.skills '["lumen-update"]' "what they made before"
is f.company.projects '["spring-launch"]' "their projects"

# With a company on this computer, nobody is asked to create one.
is f.companyState '"ready"' "the desktop app already made the company"
is '"companiesNotHereYet" in f' false "nothing is missing"

# An agent installed HQ, so there may be no company. Only HQ can say, and a company that
# has not reached this computer must never be created a second time.
mv "$HQ/companies/manifest.yaml" "$TMP/manifest.yaml"
is f.company null "no company on this computer"
is f.companyState '"unknown"' "HQ could not be asked"
echo 'something else' > "$TMP/memberships.txt"
is f.companyState '"unknown"' "an answer we can't read is not 'none'"
echo 'No memberships found. Run `hq onboard` or accept an invite first.' > "$TMP/memberships.txt"
is f.companyState '"none"' "HQ says they belong to no company"
cat > "$TMP/memberships.txt" <<'TABLE'
COMPANY    MODE           UPDATED                   MEMBERSHIP
─────────  ─────────────  ────────────────────────  ──────────
lumen      shared         2026-09-06T19:24:07.924Z  mem_2
northwind  all (default)  —                         mem_1
TABLE
is f.companyState '"ready"' "its folder is here, though the manifest does not list it yet"
is f.company.slug '"northwind"' "the company whose folder arrived"
mv "$HQ/companies/northwind" "$TMP/northwind"
is f.companyState '"not-here-yet"' "the company exists but has not synced"
is f.companiesNotHereYet '["lumen","northwind"]' "which companies are on their way"
mv "$TMP/northwind" "$HQ/companies/northwind"
signed_in false
is f.companyState '"unknown"' "signed out"
signed_in true
mv "$TMP/manifest.yaml" "$HQ/companies/manifest.yaml"

# Signed out, broken files, or no node: still an answer, never a failure.
signed_in false
printf 'not json' > "$TMP/home/.hq/onboarding-v2.json"
is f.signedIn false "signed out"
is f.setUpByApp false "an unreadable app file"
rm "$TMP/bin/hq"
is f.signedIn false "hq missing"
is 'f.missingTools.includes("hq")' true "hq missing"
rm "$TMP/bin/node"
[ "$(env -i HOME="$TMP/home" PATH="$TMP/bin:/usr/bin:/bin" bash "$HQ/core/scripts/setup-facts.sh")" = '{"missingTools":["node"]}' ] \
  || fail "no node must still give an answer"

# What the skill and the Setup bot point at must exist.
SKILL="$ROOT/.claude/skills/setup"
for heading in "Phase 0a" "Phase 0b" "Phase 0d" "Phase 1.5" "Phase 4:" "Phase 6" ; do
  grep -q "^## $heading" "$SKILL/reference.md" || fail "reference.md lost '$heading'"
done
for heading in "5b.5" "5b.6" "5c" "5d" "5e" "5f"; do
  grep -q "^### $heading" "$SKILL/reference.md" || fail "reference.md lost '$heading'"
done
grep -q "skills/setup/reference.md" "$ROOT/core/workers/public/setup/worker.yaml" \
  || fail "the Setup bot no longer points at the reference"
grep -q "(joining.md)" "$SKILL/SKILL.md" && [ -f "$SKILL/joining.md" ] \
  || fail "SKILL.md must send invited people to joining.md"

echo "OK: setup facts"
