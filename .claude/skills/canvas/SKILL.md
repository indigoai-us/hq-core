---
name: canvas
description: "Post screenshots, /deploy previews, and pushes to HQ Desktop Work Canvas, and reply to pinned notes with updated versions."
allowed-tools: Bash(hq canvas:*), Bash(git:*), Bash(date:*)
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity. Requires hq CLI."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
  hq_requires: "hq-cli"
---

# Canvas (`hq canvas`)

Post visual outputs to the active company's Work Canvas in HQ Desktop and close the feedback loop on pinned notes. Works identically across Claude Code, Codex, Grok, and Antigravity.

## Rules

1. **Company scope is mandatory.** `hq canvas` resolves the company from your bound session (`meta.yaml`) or explicit `--company <slug>`. Never default to another company on an unscoped directory.
2. **Post before asking for visual review.** Whenever you capture a UI screenshot (`png`, `jpg`, `jpeg`, `webp`) or deploy a preview page, post it to Canvas so it appears on Today's board with version history. When Canvas is enabled, `git push`, PR merges, releases, and `hq deploy` / `/deploy` runs are captured automatically by `hq-hook`; use `hq canvas post` for screenshots or explicit preview cards.
3. **Link revisions with `--replaces` or `--deploy-slug`.** Reusing `--replaces <prior-id>` or the same `--deploy-slug` builds a version chain so the reviewer gets instant before/after drag-compare in HQ Desktop.
4. **Close every pinned note.** When a `<canvas-notes>` block appears in your prompt (or via `hq canvas notes --pending`), make the fix, post the updated screenshot with `--replaces`, and run `hq canvas reply <noteId> "<summary>" --item <new-id>`.

## Commands

```bash
# Post a screenshot (auto-detects PNG/JPEG/WebP dimensions and copies to company assets/)
hq canvas post ./dock-v2.png \
  --topic "Capture dock" \
  --title "Dock at bottom edge" \
  --caption "Light" \
  --project my-app \
  --replaces shot_prev_id

# Post a deployed preview URL (auto-increments version by --deploy-slug)
hq canvas post https://pricing-preview.hq.work \
  --topic "Pricing page" \
  --title "Pricing v2" \
  --deploy-slug pricing-preview

# Check pending pinned notes for this session
hq canvas notes --pending --session "$HQ_SESSION_ID" --json

# Reply to a pinned note and mark it answered on Desktop Canvas
hq canvas reply <noteId-or-pin-num> "Halved hairline border weight and tightened padding" --item <new-item-id>

# Record a push manually (automatic when Canvas is enabled via hq-hook)
hq canvas push --hash "$(git rev-parse --short HEAD)" --message "feat(dock): tighten padding" --repo my-app

# Inspect today's Canvas items or status
hq canvas list --day "$(date +%Y-%m-%d)"
hq canvas status
```
