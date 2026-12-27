---
id: decision-queue-one-at-a-time
title: Ask every choice with the picker, one question at a time
when: decision || question || choose
on: [UserPromptSubmit]
enforcement: soft
public: true
version: 4
created: 2026-05-08
updated: 2026-12-25
source: session-learning; user-correction
---

## Rule

ALWAYS ask a choice (a yes or no included) with the host's picker, never as a list or a question in plain text:

- Claude Code: `AskUserQuestion`.
- Codex: `request_user_input`, with 2-3 choices.
- Antigravity: `ask_question`.
- A numbered list in chat is only for a host with no picker (Grok, for example), or when the picker call is not available in the session.

ALWAYS write the finding, opinion or review behind the choice in full first, as normal text in the same turn, then open the picker. Never shorten or drop it because a picker follows. The app can fold that text after the answer, so put the one or two sentences needed to decide into the question as well.

A question that needs the person's own words (a name, a date, a file) is asked in plain text.

When there are multiple questions or decisions, present them as a **sequential queue** — one structured question call per decision, wait for the answer, update working state (plan file, brainstorm.md, etc.), then ask the next.

**Never** batch 2+ questions into a single `AskUserQuestion`, `request_user_input`, or equivalent call, even if the tool supports multiple questions per invocation.

Applies to: `/brainstorm`, `/prd`, `/deep-plan`, `/architect`, `/diagnose`, `/run-project`, `/execute-task`, `/strategize`, `/review-plan`, and any other skill or ad-hoc moment where the model needs user input on multiple separable choices.

## Rationale
The user's reasoning, as observed: each decision benefits from a focused educational insight block in context (kept by HQ's active output style) and from seeing the *previous* decisions land before evaluating the next. Batching forces the user to weigh 4 unrelated choices simultaneously, which:

1. Loses the per-decision insight-block scaffolding (you can only fit one short rationale into a batched form, or it bloats unmanageable).
2. Prevents cascading clarifications — Q3's right answer often shifts based on what was decided at Q1 and Q2; batching freezes that interaction.
3. Encourages defensive multi-select choices (the user picks "all that might apply" rather than commit to one) when they would have picked decisively given each in isolation.
4. Produces worse downstream artifacts (PRD, plan files, brainstorms) because the rationale chain isn't visible in the conversation transcript.

Sequential one-at-a-time questioning is slower per-decision but produces decisively better decisions and richer working artifacts.

## Relationship to `/brainstorm`

This policy is **additive** to the shipped [brainstorm workflow](../../.claude/skills/brainstorm/SKILL.md):

- The brainstorm workflow requires a structured picker whenever suitable and one question per call.
- This policy says: `AskUserQuestion`, Codex `request_user_input`, or any equivalent picker MUST be invoked one question per call (not batched), in any skill.

Together: the harness's interactive picker is the canonical input surface, and it's always used one question at a time.

## Hook gating

With `HQ_ALWAYS_DECISION_QUEUE=1`, the end-of-turn check in `hq-hook` sends a final message that asks for a choice in plain text back once per turn, to be asked again with the picker. Nothing checks for batched questions.
