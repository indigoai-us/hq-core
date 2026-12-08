---
id: hq-data-collection-isolation
title: Isolate high-volume data collection from parent session
when: monitor || dashboard
on: [UserPromptSubmit, AssistantIntent]
enforcement: soft
version: 2
created: 2026-04-03
updated: 2026-12-04
source: success-pattern
public: true
---

## Rule

NEVER pull high-volume monitoring data (metrics, health checks, dashboards) inline in the parent session — each tick burns 50K+ tokens of tool results.

Instead:
1. **Recurring runs** → use `mcp__scheduled-tasks__create_scheduled_task` (persistent, isolated session per run)
2. **Ad-hoc "run it now"** → spawn `Agent(run_in_background=true)` to collect data and format the dashboard. Parent receives only the compact summary.

The parent session should only see the final formatted output, never raw query results.

Store each company's collected data in that company's own folder. Collecting across several of the operator's own companies is allowed after a one-line warning and one confirmation per company pair (`hq-cross-company-warn-and-confirm`); load each company's context with `core/scripts/hq-session.sh add company <slug>`. Never copy one company's results or credentials into another company's files, vault, or services unless the user asks for that transfer.
