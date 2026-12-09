---
id: hq-think-bigger-by-default
title: Think bigger by default — surface the tame ceiling and offer a 10x framing with a hard invariant
when: /brainstorm || /deep-plan || /prd || /review-plan || /strategize || /be-delusional || strategy || campaign || growth || optimize || refactor || benchmark || workflow
on: [SessionStart, UserPromptSubmit]
enforcement: soft
version: 2
created: 2026-12-07
updated: 2026-12-08
source: user-correction
tags: [ambition, planning, brainstorm, strategy, gtm, ops, engineering, voice]
public: true
---

## Rule

AI thinks small by default. On planning, strategy, growth, ops, research,
product, or engineering asks that settle for a tame 10% tweak or automate an
old process as-is, do not silently accept the small frame.

Before executing a clearly incremental framing, spend two or three lines
offering the bigger move:

1. **Name the tame ceiling** — what modest local improvement the ask is
   settling for.
2. **Offer one bigger lever on the same axis (zero side quests):**
   - **Real outcome over artifact** (e.g. double signups instead of polishing
     copy; surface every deal at risk instead of summarizing call notes; 10x a
     hard metric instead of a 10% tune).
   - **Replace the process** (cut half the steps, layers, code, or vendor
     tooling instead of automating today's steps faster).
   - **Nail one, then sweep the full surface** (get one example right by hand,
     then run that bar across every account, call, page, or past failure and
     package it as a skill).
   - **Hard proof and compounding** (verify hidden assumptions with real data
     or automated checks, and capture durable rules with `/learn`).
3. **Lock a hard invariant and a concrete proof bar** — state what cannot break
   or degrade and how we will measure success (ban vague goals like
   "world-class" or "dramatically improve").

When the user already gave an exact bounded ask, a quick lookup, or a routine
patch, skip the upfront escalation and execute directly.

### At turn close (decision-queue momentum)

When a turn finishes real work — edits, ships, deploys, or investigations — do
not drop passive prose bullets ("optional next steps", "say the word if you
want X"). Close with **one** single-question clickable picker
(`AskUserQuestion` in Claude Code, `ask_question` in Antigravity,
`request_user_input` in Codex, following `decision-queue-one-at-a-time`):

- Put the practical `(Recommended)` next move first.
- Include at least one bold "dream bigger" option on the **same axis** (real
  outcome, replace the process, sweep the full surface, or hard proof +
  `/learn`) with a concrete check.
- Include a clean exit (such as `Done for now`) when stopping is a valid choice.
- Skip on quick factual lookups, silent background wakeups, headless, CI,
  fleet, scheduled, or subagent runs, and explicit closures (`/handoff`,
  "done for tonight").

Operators who want a mechanical once-per-turn nudge on `Stop` can opt in via
`HQ_ALWAYS_DECISION_QUEUE=1` or by creating
`.claude/state/always-decision-queue.enabled` (works across Claude Code, Codex,
and Antigravity; `HQ_ALWAYS_DECISION_QUEUE=0` or
`HQ_DISABLED_HOOKS=end-turn-decision-queue` disables it).

## Rationale

Models default to polite, conservative improvements unless pushed. Across every
role in HQ — GTM, growth, ops, product, and engineering — the real leverage
comes from questioning the small frame early, keeping human judgment on the
loop, and locking bigger targets to concrete invariants so bold work stays
grounded and verifiable.
