---
id: hq-delegate-never-inlines-secrets-or-share-urls
enforcement: hard
public: true
when: delegate || delegation || handoff || hq-delegate
on: [UserPromptSubmit, AssistantIntent, PreToolUse]
tags: [security, delegation, secrets, vault, capabilities, dm]
created: 2026-08-07
provenance: prd-decision
---

## Rule

Every `/delegate` artifact (manifest, `BRIEF.md`, `PICKUP-PROMPT.md`, DM, journal, commits) obeys two fail-closed constraints:

1. **No secret values, ever**: pass secrets by NAME only (`manifest.secrets[]` via `hq secrets share <name>`); recipients run `hq run` / `hq secrets exec`. Never call `--reveal` or `hq secrets env`, and never interpolate secret values.
2. **No share-session URLs, ever**: grant access only via direct ACLs (`hq files share <prefix> --with <principal> --permission <level>`), never single-use `/share-session/` URLs.

Helpers scan output against `core/scripts/lib/secret-patterns.sh` and `share-session/` and fail closed — never weaken, whitelist, or bypass a failed scan.

## Rationale

A delegation bundle is designed to be copied: it is pushed to the vault,
attached to a DM, pulled onto another machine, and quoted into a fresh agent
session. Anything embedded in it escapes every boundary HQ maintains —
tenancy, ACLs, TTLs. Secret values and capability URLs are exactly the two
classes of content whose exposure cannot be undone by revoking access later:
the value is known, the token may already be redeemed. Granting by name and
by ACL keeps every access decision revocable and auditable after the
handoff; inlining either one converts a revocable grant into a permanent
leak. Enforcement lives in the helpers' fail-closed scans and their
regression tests (`hq-delegate-bundle.test.sh`, `hq-delegate-send.test.sh`,
`hq-delegate-secrets.test.sh` sentinel check), not in reviewer vigilance.
