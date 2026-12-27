---
id: hq-monitor-for-long-running-waits
title: Use hq monitor for long waits and event delivery
when: sleep || poll || watch || wait-for || monitor || run_in_background || ((loop || while || until) && (sleep || poll || wait))
on: [PreToolUse, UserPromptSubmit, AssistantIntent]
enforcement: hard
public: true
version: 2
created: 2026-09-25
updated: 2026-10-19
source: approved-design
---

## Rule

- Use `hq monitor start ... --persistent` for repeated events or waits that may exceed 10–30 min (the harness kills background Bash tasks around ~10 min, and Claude's Monitor tool expires at 30 min). Single-shot short waits may use one background command.
- Keep watch output actionable (`grep --line-buffered`, `|| true` in poll loops, >=30s between remote API calls, match all terminal states, print only actionable lines).
- Preserve prompt cache (<1h): `hq monitor` sends a short check-in every 55 min by default (`--checkin` / `--checkin off`); keep check-in turns brief.

## Reference

Claude sessions and lanes are woken by events; interactive Codex and Grok sessions receive events at their next tool call or user message. Use Monitor tool `timeout_ms` at 30 min max re-armed on expiry only when `hq monitor` is unavailable.
