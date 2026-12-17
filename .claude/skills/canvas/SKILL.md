---
name: canvas
description: "Post verified screenshots, short clips, /deploy previews, and pushes to HQ Desktop Work Canvas as you work, and reply to pinned notes with updated versions."
allowed-tools: Bash(hq canvas:*), Bash(git:*), Bash(date:*), Bash(ffmpeg:*)
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity. Requires hq CLI; ffmpeg only for clip capture."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
  hq_requires: "hq-cli"
---

# Canvas (`hq canvas`)

Post visual outputs to the active company's Work Canvas in HQ Desktop and close the feedback loop on pinned notes. Works identically across Claude Code, Codex, Grok, and Antigravity.

Canvas is on by default for every company. Nobody has to turn it on. There are two ways it is off, and the CLI refuses to post when either applies:

- **Local opt-out:** `workspace/canvas/<company>/config.json` has `"enabled": false`.
- **Fleet kill:** the same file has `"fleetKill": true` (HQ Desktop mirrors this from the company's fleet kill switch).

If `hq canvas` refuses for one of these reasons, stop capturing for that company. Do not edit the config or post another way to get around it.

## Rules

1. **Company scope is mandatory.** `hq canvas` resolves the company from your bound session (`meta.yaml`). Pass `--company <slug>` only with the session's own company. Never post to another company's Canvas, and never default to a company on an unscoped directory.
2. **Capture as you work.** Post each verified UI change as it lands (see below), not only at the end. Post before asking for visual review.
3. **Automatic captures need no command.** `git push`, PR merges, releases, and `/deploy` runs are captured by `hq-hook`. Use `hq canvas post` for screenshots, clips, and explicit preview cards.
4. **Link revisions with `--replaces` or `--deploy-slug`.** Reusing `--replaces <prior-id>` or the same `--deploy-slug` builds a version chain, so the reviewer gets before/after drag-compare in HQ Desktop.
5. **Close every pinned note.** When a `<canvas-notes>` block appears in your prompt (or via `hq canvas notes --pending`), make the fix, post the updated screenshot with `--replaces`, and run `hq canvas reply <noteId> "<summary>" --item <new-id>`.

## Capture as you work

After any UI change you have verified on screen (browser preview, dev harness, Playwright, simulator, agent-browser), post the screenshot you already took. Do not take a new one just for Canvas, and never post a placeholder or mockup as if it were the real result.

- **Stills:** post the verified `png`, `jpg`, `jpeg`, or `webp` with `hq canvas post <file> --kind shot`.
- **Flows and animations:** record a short clip (10 seconds or less), convert it to an animated GIF (10 MB or less), and post the GIF:

  ```bash
  ffmpeg -t 10 -i clip.mp4 -vf "fps=12,scale=960:-1:flags=lanczos" -loop 0 clip.gif
  hq canvas post clip.gif --kind shot --topic "Onboarding flow" --title "Step 1 to 3"
  ```

  If the GIF is over 10 MB, lower `fps` or the `scale` width and convert again.
- **Revisions:** when you fix something and capture it again, post with `--replaces <prior-id>` so the versions stay linked.
- **Skip** non-visual work (backend, infra, config, docs-only changes).

### Privacy

Capture only synthetic or fixture data. Before posting, check the frame: if it shows customer data, personal data, email addresses, secrets, tokens, API keys, or anything from a real account, do not post it. Fix the data and capture again, or skip the capture.

## Commands

```bash
# Post a screenshot (auto-detects dimensions and copies to company assets/)
hq canvas post ./dock-v2.png \
  --kind shot \
  --topic "Capture dock" \
  --title "Dock at bottom edge" \
  --caption "Light" \
  --project my-app \
  --replaces shot_prev_id

# Post a short clip as an animated GIF
hq canvas post ./dock-drag.gif --kind shot --topic "Capture dock" --title "Drag to dock"

# Post a deployed preview URL (auto-increments version by --deploy-slug)
hq canvas post https://pricing-preview.hq.work \
  --topic "Pricing page" \
  --title "Pricing v2" \
  --deploy-slug pricing-preview

# Check pending pinned notes for this session
hq canvas notes --pending --session "$HQ_SESSION_ID" --json

# Reply to a pinned note and mark it answered on Desktop Canvas
hq canvas reply <noteId-or-pin-num> "Halved hairline border weight and tightened padding" --item <new-item-id>

# Record a push manually (hq-hook does this automatically)
hq canvas push --hash "$(git rev-parse --short HEAD)" --message "feat(dock): tighten padding" --repo my-app

# Inspect today's Canvas items or status
hq canvas list --day "$(date +%Y-%m-%d)"
hq canvas status
```
