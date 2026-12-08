---
name: be-delusional
description: "Push any goal, workflow, or prompt 10x across GTM, growth, ops, product, research, or code with a hard invariant and objective proof bar."
allowed-tools: Read, Grep, Glob, Bash(git:*), Bash(qmd:*), Bash(ls:*)
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
---

# Be delusional (think bigger)

AI thinks small by default. Ask for 10% better and you get 10% better. Nobody
pushes the ceiling up unless you do.

Inspired by Lauren Tan (`@poteto`) and the HQ operating principle that
augmentation beats automation: automation runs today's process faster;
augmentation keeps someone with taste in the loop chasing outcomes that were
not possible before.

Small asks get small tweaks. Ask to "clean up this landing page" and you get
margin nudges; ask "how do we double signups from this page?" and you rethink
the offer, proof, and funnel. Ask to "summarize these call notes" and you get
bullets; ask "which deals are we about to lose and why?" and you save pipeline.
Even landing a third of the way to a 10x target beats a 10% tweak by an order
of magnitude — as long as the big swing is locked to an unbreakable invariant
and a real proof bar.

## When to use (and when to skip)

**Use for:**
- Any goal, prompt, project, campaign, sales workflow, research question,
  tooling decision, or engineering task that feels polite, incremental, or
  stuck in today's process.
- Turning a one-off win into a full-surface system or repeatable skill.
- Checking whether a workflow or vendor tool should be replaced wholesale
  instead of patched.

**Skip for:**
- Routine one-line edits, factual lookups, or bug hotfixes where the exact
  target is already locked.
- Adding unrelated side quests or feature bloat.

## Input

The task is whatever follows `/be-delusional`. If nothing follows, use the
user's most recent request in this conversation. If there is none, ask for the
task in one line and stop.

Before rewriting, inspect the real context briefly (relevant HQ docs, pipeline
or meeting notes via `qmd`, existing workflows, metrics, or repo files) so the
bigger target uses real numbers and real surfaces instead of guesses.

## Bigger, never reckless or bloated

- **Push the same axis; zero side quests.** Escalate the real outcome, speed,
  coverage, simplicity, or rigor. Never bolt on unrelated deliverables.
- **Big swing, unbreakable invariant.** Pair every aggressive target with a
  non-negotiable guardrail (taste/brand bar, factual accuracy, existing
  behavior, zero customer-facing regressions). Without the guardrail it is
  slop; with it, it is a forcing function.
- **Concrete and falsifiable, never vague.** Ban fluff like "make it
  world-class" or "dramatically improve." Use concrete numbers (`2x`, `10x`,
  `50%` fewer steps, `0` unverified claims), universal scope (`every` active
  deal, `every` past bug, `every` customer on the list), or clear pass/fail
  criteria.
- **Plan to reject draft one.** Big swings rarely land on pass one. Build in a
  fast critique loop (expect round 3 or 4) and plan to lock what works into a
  policy (`/learn`), hook, or skill so the higher bar sticks for the whole team.

## Steps

Answer four questions concisely and concretely before rewriting the ask:

1. **The tame ceiling.** What modest tweak or old process is the current ask
   implicitly settling for?
2. **The bigger lever.** Pick the sharpest lever for this work (or combine two
   that reinforce each other) and state the specific new target:
   - **Jump to the real outcome** — Stop polishing the current artifact and aim
     straight at the business or user result behind it (double signups instead
     of "cleaner landing page"; every deal at risk and why instead of "summarize
     call notes"; 10x–100x a hard latency, cost, or conversion metric instead
     of a 10% tune).
   - **Replace the whole process** — Cut out half the workflow, layers,
     vendors, or code instead of automating today's steps (build an internal
     replacement for an expensive SaaS tool; delete 50%+ of steps, config, or
     code while keeping every required outcome).
   - **Nail one, then sweep the full surface** — Get one example to an
     unmistakable bar by hand, then run that exact bar across every account,
     call, customer, page, or past failure — and turn the finished workflow
     into a reusable skill for the whole team.
   - **Force real proof and lock the bar** — Replace guesses and spot-checks
     with primary data, exhaustive checks, property tests, or concrete
     counterexamples, then turn the lessons into a `/learn` policy or hook so
     the mistake cannot come back.
3. **The hard invariant.** What must stay strictly true so the bigger push
   cannot cheat by cutting corners, dropping taste/brand quality, faking data,
   or breaking existing behavior?
4. **The proof bar (and honest floor).** What objective evidence, metric, test
   suite, diff stat, or real-world check proves success? Also name the **honest
   floor**: if the full 10x target hits a real market, data, or technical wall,
   what evidence proves the true ceiling so we stop with a verified win instead
   of faking it?

## Rewrite

Write the upgraded prompt in a single fenced block the user can copy or run
directly. Keep it punchy, direct, and in plain everyday language. Include:

- The concrete bigger target (number or universal scope)
- The starting baseline or source of truth in HQ
- The hard invariant that cannot be violated
- The proof bar (plus the honest-floor requirement if the full target hits a
  real wall)

Stop after the rewrite. Offer in one line to:
- run it now,
- send oversized exploration through `/brainstorm` (or `/deep-plan` once
  direction is clear), or
- turn the result into a `/learn` policy or reusable skill once one example is
  nailed.

Do not start executing until the user says go.
