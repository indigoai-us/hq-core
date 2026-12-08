---
name: import-claude
description: "Deprecated alias for /import-context — bootstrap HQ from your prior AI footprint (Claude Code, Codex, Grok, claude.ai history plus on-disk artifacts)."
disable-model-invocation: true
allowed-tools: Skill, Read
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity. On Grok Build 1.0.77+, /import-claude collides with the built-in slash command."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
  hq_collisions: "grok:import-claude"
---

# /import-claude — Deprecated Alias

This skill was renamed to `/import-context`: it now covers the full prior AI footprint (Claude Code, Codex, Grok, Antigravity, and claude.ai conversation history in addition to on-disk Claude artifacts), so the old name undersold it.

Print one line — `/import-claude is now /import-context — running it.` — then dispatch to `import-context` with all of `$ARGUMENTS` passed through unchanged:

- **Claude Code:** invoke the `import-context` skill via `Skill(skill: "import-context")`.
- **Codex CLI, Grok Build, and Google Antigravity** (where Claude's `Skill(...)` tool is unavailable): read the sibling `import-context/SKILL.md` file directly and follow its instructions with all of `$ARGUMENTS` passed through unchanged.

Do not duplicate any import logic here.
