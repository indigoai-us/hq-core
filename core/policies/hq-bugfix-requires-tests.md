---
id: hq-bugfix-requires-tests
title: Risk-rated verification for bugfixes and PR reviews
scope: global
trigger: bug fix, broken behavior, regression, hotfix, pr review
when: test || (review && (pr || pull)) || /review || (bug && fix) || bugfix || regression || hotfix
on: [PreToolUse, UserPromptSubmit, AssistantIntent]
enforcement: soft
tier: 1
version: 3
created: 2026-04-05
updated: 2026-11-27
source: user-correction
public: true
---

## Rule

New behavioral tests for high-impact invariants and repeat regressions; otherwise test at a real seam or state how the fix was verified.

1. **Require new behavioral tests for high-impact invariants and repeat regressions.** Add a behavioral, integration, or E2E test that fails without the fix when a bug affects:
   - tenant or cross-account isolation,
   - authentication, authorization, or access control,
   - billing, payments, or quota enforcement,
   - data corruption, data loss, or destructive migrations,
   - security boundaries or secret handling, or
   - a bug class that has already regressed before.
2. **Do not reject PRs for lacking a new unit test when risk is already bounded.** Rule 1 takes precedence over this rule. Outside the cases in Rule 1, reviewers (human or agent) must not reject or block a pull request for missing a new unit test when the change:
   - hardens types, schemas, or runtime invariants verified by typecheck, lint, or schema checks,
   - is a config, copy, workflow, or documentation change, or
   - is already covered by existing behavioral, integration, or E2E tests.
3. **Verify ordinary uncovered bugfixes at a real seam or document the check.** For a bug outside Rule 1 that is not already covered or bounded under Rule 2, add a regression test at a real seam when one exists, or state in the PR how the fix was verified.
4. **Prefer behavioral checks over source-text pinning.** When adding a test, assert observable behavior or contract invariants. Avoid tests that read source files only to match implementation text. Never skip, weaken, or fake an existing test to make a PR pass.

## Rationale

Concentrating new behavioral tests on high-impact invariants and repeat regressions protects critical paths without forcing mocked or source-text-pinning unit tests on already-bounded changes.
