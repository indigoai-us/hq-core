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
  "$ROOT/core/scripts/setup-past-work.mjs" "$HQ/core/scripts/"
ln -s "$(command -v node)" "$TMP/bin/node"

signed_in() {
  printf '#!/bin/sh\necho %s\n' "'{\"authenticated\":$1,\"email\":\"sara@example.com\"}'" > "$TMP/bin/hq"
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

# A company with a real website description.
sed -i.bak 's/"deterministic"/"website"/; s/^Shared HQ workspace.*/Refill packs for coffee shops./' \
  "$HQ/companies/northwind/knowledge/company-profile.md"
is f.company.about '"Refill packs for coffee shops."' "a description from their website is known"

# Someone who was set up before, on a new computer.
printf '\n## How we work\n\nThe Lumen update takes Friday mornings.\n' \
  >> "$HQ/companies/northwind/knowledge/company-profile.md"
mkdir -p "$HQ/companies/northwind/skills/lumen-update" "$HQ/companies/northwind/projects/spring-launch"
is f.company.howWeWork '"The Lumen update takes Friday mornings."' "returning person"
is f.company.skills '["lumen-update"]' "what they made before"
is f.company.projects '["spring-launch"]' "their projects"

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

echo "OK: setup facts"
