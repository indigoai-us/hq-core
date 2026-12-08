---
id: hq-codex-decision-gate-fallback
title: Codex questions must preserve decision gates with a render-aware text fallback
when: /brainstorm || /plan || /prd || /review-plan || /run-project || /conduct || request_user_input
on: [PreToolUse, UserPromptSubmit, AssistantIntent]
enforcement: soft
version: 4
created: 2026-05-01
updated: 2026-12-04
source: user-correction
public: false
skip-promotion: true
---

## Rule

When a Claude-origin HQ command or skill requires a user question or decision through `AskUserQuestion`, the Codex adaptation must preserve the gate even if Codex cannot call that exact primitive.

Codex adaptation order:

1. Use Codex `request_user_input` when it is actually callable in the current runtime and the question can be expressed as 2-3 selectable choices. Present exactly one question per call.
2. If Codex `request_user_input` is not callable, use any other structured interactive question tool that is actually callable in the current runtime, still exactly one question per call.
3. If no structured question tool is callable, ask a concise plain-text question with the same options and wait for the user's answer.
4. When a structured question tool returns an accepted result without an explicit render confirmation, treat visibility as unconfirmed. Immediately print the same question and every choice in plain text, then wait for the user's answer. An accepted result alone does not confirm that the prompt was rendered.
5. If the tool explicitly confirms that the question and choices were rendered to the user, do not print the text fallback.
6. Never replace a required gate with a passive summary like "Next: promote to PRD, edit, or park" and then end the turn.
7. Never tell the user that a picker, card, or prompt is open, or that they can click a choice, unless the tool explicitly confirmed the question was rendered. When rendering is unconfirmed or no structured tool was called, the plain-text question in the reply is the only question; write it so the user can answer by typing.

This preference applies to all user-facing HQ questions with enumerated choices, not only formal lifecycle gates. Free-form discovery questions may remain plain text when forcing them into choices would lose useful information.

This especially applies to artifact lifecycle gates:

- After `/brainstorm`: ask whether to promote to PRD, refine, park, or end.
- During `/prd` open-question resolution: ask, defer as a pre-flight story, or explicitly record the user chose to leave it unresolved.
- During `/review-plan`: ask for the selected response to each blocking issue.
- During `/run-project`: ask before changing execution semantics between interactive/session/headless modes.

## Rationale

Claude HQ workflows rely on `AskUserQuestion` as a real queue of decisions. Codex sessions do not always expose that same primitive, and some Codex-facing skills were forked by deleting the interactive gate instead of adapting it. That silently drops important workflow state: brainstorms do not get promoted, PRDs keep unresolved questions, and run-project mode choices become implicit.

The invariant is not "always use AskUserQuestion"; the invariant is "required decisions must be surfaced and answered." A plain-text fallback is less ergonomic, but it preserves the lifecycle.
