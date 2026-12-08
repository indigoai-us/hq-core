---
id: hq-cross-company-warn-and-confirm
title: "Cross-company work by a member operator warns and confirms once per pair; only a Cognito identity outside a company's membership is refused"
when: (company || companies || cross-company || multi-company || tenant) && (session || scope || locked || isolation || add || guard || block || credential)
on: [SessionStart, PreToolUse, UserPromptSubmit]
enforcement: hard
public: true
version: 1
created: 2026-12-04
updated: 2026-12-04
source: user-correction
tags: [hq-core, company-isolation, session, scope-guard]
---

## Rule

1. **The tenant boundary is identity versus membership.** A Cognito identity
   must never reach a company it is not a member of. hq-pro enforces this on
   the server (ACL, vault and STS decisions against company membership). That
   is the one cross-company case that is refused.
2. **An operator who is a member of company A and company B may work across
   both** in one session, one file, or one command. Local hooks, scope guards
   and locked-company checks do not block it.
3. **Warn and confirm.** Before the first step that crosses from one of the
   operator's companies into another, show a one-line warning that names both
   companies and ask the user to confirm they want cross-company work. After
   they confirm, proceed and do not ask again for the same pair in that
   session. The session scope guard (`mandatory-scope-authorizer`) emits this
   warning and allows the call; it never refuses it.
4. `core/scripts/hq-session.sh add company <slug>` loads a company's context
   and policies into the session. It is not a gate.
5. Correctness rules still apply: write each company's files in that company's
   own folder, use each company's own credentials and profiles for its work,
   never fall back to another company's credentials when one fails, and do not
   move data or credentials between companies unless the user asks.
6. Secret protection is separate and still blocks (sensitive paths such as rc,
   SSH, AWS, GPG, env and netrc files; secret scanners).

Operators who want the old local block can set
`HQ_SCOPE_CROSS_COMPANY_ENFORCE=1` for the scope guard.

## Rationale

A member operator can already read both companies, so a local block protects nothing; membership is enforced on the server.
