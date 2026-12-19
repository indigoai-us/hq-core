---
id: mcp-process-cleanup
title: MCP Server Process Cleanup
when: mcp || .mcp.json
on: [UserPromptSubmit, AssistantIntent]
enforcement: hard
tier: 1
created: 2026-04-06
public: true
---

## Rule

The `cleanup-mcp-processes` hook MUST stay registered for SessionEnd in every profile, and its cleanup MUST stay scoped to the exiting session.

MCP servers spawned over stdio (npx/tsx) leak as orphaned processes when a session ends; the hook stops them at session exit. It stays in the minimal, standard and strict profiles. Keep these properties when changing it:

1. **SessionEnd, never Stop.** Stop fires at the end of every assistant turn, and a Stop registration reaped the live session's own helpers. The hook acts only for exit reasons `logout`, `prompt_input_exit` and `other`.
2. **Own descendants only.** It kills only descendants of the exiting session's own host process (the nearest ancestor whose executable is `claude` or `codex`). It signals nothing when no owner is found, when the owner is a server-mode host, or when another session host sits below the owner. A match outside the owner's tree is left alone however orphaned it looks.
3. **Patterns anchored to the executable or script path,** so a worker whose prompt names a server is not mistaken for one.
4. **Never kill agent workloads** (`codex exec`, the workflow runners, `agency-worker`, `claude`, `codex`, `grok`), even in-tree.
5. **Re-check identity** (start time and full command line) before TERM and again before KILL.
6. **Report** what it signalled and skipped on every run.

Never reintroduce a bare `pgrep -f` / `pkill -f` sweep here (hard policy `no-machine-wide-process-pattern-kills`). Servers that leak and get reparented away from the session survive by design. Escalate real accumulation to the operator; do not widen the sweep.

## Reference

The full text behind the Rule section above: procedure, commands, examples and edge cases.

MCP servers spawned via stdio (npx/tsx) leak as orphaned processes when Claude sessions end. The `cleanup-mcp-processes` hook stops these at session exit. It is registered for **SessionEnd**, never Stop: Stop fires at the end of every assistant turn, and the Stop registration reaped the live session's own helpers (feedback_1f67ad54). It acts only for the exit reasons `logout`, `prompt_input_exit` and `other`; `/clear` and a missing reason signal nothing. This hook MUST remain in all profiles (minimal, standard, strict).

Known leakers:
- `slack-mcp/src/server.ts` — 2 node processes per session (~200MB each)
- `advanced-gmail-mcp/src/server.ts` — disabled 2026-04-06, was leaking same pattern
- `agent-browser` — Chromium engine, 2-4 GB per leaked instance
- `detached-flush.js` — Next.js telemetry orphans (~100MB each)

**The cleanup is session-scoped, and must stay that way.** HQ runs a shared multi-agent fleet, so a Stop hook that sweeps by command-line pattern reaps other owners' live work. The hook therefore:

1. Kills **only descendants of the exiting session's own host process**: the nearest ancestor whose executable is `claude` or `codex`. An ancestor shared by several sessions (the desktop app, a terminal) never counts. It signals nothing when no owner is found, when the owner is a server-mode host (`app-server`, `exec-server`, `mcp-server`), or when another session host sits below the owner. A match outside the owner's tree is left alone no matter how orphaned it looks.
2. Matches patterns **anchored to the executable or script path**, so a worker whose prompt merely names a server is not mistaken for one.
3. **Never kills agent workloads** (`codex exec`, the workflow runners `workflow-runner.mjs` / `ultracode-workflow.mjs` / legacy `codex-workflow.mjs`, `agency-worker`, `claude`, `codex`, `grok`), even in-tree — a session that spawned workers must not reap them on its way out.
4. **Re-checks identity** (start time and full command line from the snapshot row that selected the process) before TERM and again before KILL, so a recycled or re-exec'd PID is not signalled.
5. **Reports what it signalled and skipped** on every run. The temp sweep removes only `hq-checkpoint-last-*` and `hq-screenshot-count-*` files older than 60 minutes whose PID is gone.

Never reintroduce a bare `pgrep -f` / `pkill -f` sweep here; see hard policy `no-machine-wide-process-pattern-kills`. Regression coverage: the tests of the native `cleanup-mcp-processes` SessionEnd port in hq-cli (hq-hook).

Because scoping is strict, servers that leak *and* get reparented away from the session survive this hook by design. That is the accepted trade: memory is recoverable, another operator's killed work is not. Escalate genuine accumulation to the operator rather than widening the sweep.
