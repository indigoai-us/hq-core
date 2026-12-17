---
id: hq-capture-ui-work-to-canvas
title: Post verified captures of user-facing UI work to the session's own company Canvas
when: (screenshot || playwright || simulator || preview || visual || polish || ship || merge) && (ui || frontend || screen || page || component || css || tsx || svelte || swiftui || animation)
on: [PostToolUse, UserPromptSubmit, AssistantIntent]
enforcement: hard
tier: 1
public: true
version: 1
created: 2026-12-16
updated: 2026-12-16
source: user-correction
tags: [canvas, screenshots, ui, visual-qa]
---

## Rule

When user-facing UI work passes visual QA, or ships (merged, released, deployed), post at least one verified capture of it to the session's own company Work Canvas with `/canvas` (`hq canvas post`).

1. Reuse the screenshot that proved the change (browser preview, dev harness, Playwright, simulator). For a flow or animation, post a short GIF clip (10 s or less, 10 MB or less).
2. Use `--kind shot` with `--project`, `--topic`, `--title`, and a short `--caption`. Link later versions with `--replaces <prior-id>`.
3. The company comes from the bound session. Pass `--company` only with the session's own company. Never post to another company's Canvas.
4. Synthetic or fixture data only. If the frame shows customer or personal data, email addresses, secrets, or tokens, do not post it.
5. Never fabricate a capture, and never post a placeholder or mockup as the real result.
6. Skip backend-only, infra-only, docs-only, and other non-visual work.
7. If `hq canvas` refuses because Canvas is off for that company (local `enabled: false` or the company's fleet kill), stop. Do not work around it.

## Rationale

Canvas is on by default for every company, and pushes, PRs, releases, and deploys are captured automatically. Screens are not, because only the session knows which screenshot shows the verified result. Posting it as part of the work gives reviewers a visual history of each change without asking for it.
