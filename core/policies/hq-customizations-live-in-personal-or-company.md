---
id: hq-customizations-live-in-personal-or-company
title: Customizations live in personal/ or companies/{co}/ — never edit core/ to personalize
when: /learn || /create-skill || /newworker || (core && (customize || customization || customizations || personalize || personalization || scaffold || ((policy || policies || skill || skills || worker || workers || knowledge || settings || hooks) && (add || adding || write || writing || edit || editing || create || creating || change || changing || put || new || update || cp || mv || tee || mkdir || touch || rsync || ln))))
on: [UserPromptSubmit, AssistantIntent, PreToolUse]
enforcement: hard
public: true
version: 2
created: 2026-05-29
updated: 2026-07-24
source: user-correction
---

## Rule

Never edit `core/` (or release-shipped `.claude/`, `.codex/`, `.agents/`) to personalize HQ — `/update-hq` replaces those trees wholesale. Route customizations by scope:

- **Personal**: `personal/{policies,knowledge,workers,skills,hooks,settings}/` (read directly at runtime, upgrade-safe).
- **Company**: `companies/{co}/{policies,knowledge,workers,projects}/` (tenant-isolated, synced to that company's vault).
- **Repo**: `repos/{repo}/.claude/policies/`.
- **Shipped core changes**: stage through `hq-core-staging` and `/promote-hq-core` (never direct PRs to public `hq-core`). When unsure of scope, ask before writing.

## Rationale

`/update-hq` performs a wholesale replace of the release-shipped trees: whatever file ships in the upstream hq-core release is copied into the install as-is, replacing whatever sat at that path. Operator- or company-specific content placed in `core/` is therefore lost without warning at the next upgrade. The `personal/` overlay exists precisely so that operator content loads at runtime (read directly from `personal/`, not mirrored into `core/`) while living in an upgrade-safe location. Company content lives under `companies/{co}/` so it stays isolated per tenant and syncs to the correct vault.

This rule generalizes the older, skills-only `hq-core-vs-personal-skill-location-and-rename` (soft) to every overlay type — policies, knowledge, workers, hooks, and settings — and is the authoritative statement of where customizations belong. It is surfaced to every command via the SessionStart policy trigger hook (`inject-policy-on-trigger.sh`) and reinforced at edit time by an advisory reminder in the same hook. The existing `core/`-edit protection (`HQ_BYPASS_CORE_PROTECT`) remains the broad mechanical guard; this policy supplies the positive routing — *where the customization should go instead*. For the most common leak — `/learn` (or a hand-edit) creating a new policy in `core/policies/` — `hq-hook` path rules (`new-core-policy`) add a narrow, always-on block on creating a new `.md` under `core/policies/` (independent of the broad bypass, since that bypass is often left on; override with `HQ_ALLOW_CORE_POLICY_WRITE=1`). `/learn` itself now routes operator-global and command-scoped rules to `personal/policies/` by default.

## See also

- `core/policies/hq-core-vs-personal-skill-location-and-rename.md` (soft, skills-only precursor)
- `personal/policies/hq-update-hq-wholesale-replace-overwrites-operator-files.md` (the wholesale-replace hazard)
- `core/policies/hq-company-scoped-writes-verify-company.md` (sibling rule: company-scoped writes must reach the correct company)
- `core/knowledge/public/hq-core/quick-reference.md` (personal overlay semantics table)
- `.claude/skills/learn/SKILL.md` (routing: global/command → `personal/policies/`; never `core/policies/`)
- `hq-hook` path rules (`core.rules.toml` rule `new-core-policy`: the targeted always-on guard against new `core/policies/` files)
- `core/knowledge/public/hq-core/policies-spec.md` (scope/precedence + personal-overlay default)
