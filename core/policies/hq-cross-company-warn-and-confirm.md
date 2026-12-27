---
id: hq-cross-company-warn-and-confirm
title: "Cross-company work by a member operator warns and confirms once per pair; only a Cognito identity outside a company's membership is refused"
when: cross-company || multi-company || tenant || tenants || (hq-session.sh && add) || (companies && (scope || locked || isolation || guard || credential || credentials || across || both || other || another || different || switch || switching || cp || mv || rsync))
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

1. **Hard boundary**: a Cognito identity must never access a company it is not a member of (enforced server-side by `hq-pro`).
2. **Member operators**: an operator in both company A and B may work across both in one session — local hooks warn and allow, never block (`HQ_SCOPE_CROSS_COMPANY_ENFORCE=1` restores local blocks).
3. **Warn & confirm once per pair**: before the first cross-company step, show a one-line warning naming both companies and confirm once per pair per session. `core/scripts/hq-session.sh add company <slug>` loads context (not a gate).
4. **Correctness & secrets**: keep each company's files in its own folder, use its own credentials/profiles (never cross-fallback), never move data/creds between companies unasked; secret/rc/env blocks still apply.

## Rationale

A member operator can already read both companies, so a local block protects nothing; membership is enforced on the server.
