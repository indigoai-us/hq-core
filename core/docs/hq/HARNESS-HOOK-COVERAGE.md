# Harness Hook Coverage — Claude vs. Codex vs. Grok vs. Antigravity

`.claude/settings.json` is the single authoritative hook-dispatch table. Claude,
Codex (`hq-hook run --host codex`), Grok (`hq-hook run --host grok`), and Google
Antigravity (`hq-hook run --host antigravity`,
`crates/hq-hook/src/host/antigravity.rs`) run the same native `hq-hook` engine
registered by `hq reindex`, with zero bash adapter scripts. This document
records what each runtime can and cannot express, and how each gap is handled.
The enforcement twin of this document is
`core/scripts/tests/harness-settings-dispatch.test.sh`, which derives the full
(event × tool) matrix from `settings.json` and fails on any undeclared gap.

## Events

| Event (settings.json) | Claude | Codex | Grok | Antigravity | Handling |
|---|---|---|---|---|---|
| SessionStart | native | adapter | adapter (+ user bridge) | native (`hq-hook`) | full parity; Antigravity injects context via `injectSteps` |
| UserPromptSubmit | native | adapter | adapter (+ bridge) | **unsupported** (no 1:1 event) | Claude/Codex/Grok parity; Antigravity essential gap declared in parity test |
| PreToolUse | native | adapter | adapter (+ bridge) | native (`hq-hook`, blocking) | full parity (blocking); Antigravity also fails closed on opaque/unmodelled tools |
| PostToolUse | native | adapter | adapter (+ bridge) | native (`hq-hook`, side-effects only) | Antigravity runs side-effects only (cannot block or inject context) |
| Stop | native | adapter (can block) | adapter (can block) | native (`hq-hook`, can continue; gated on `stopCompatibilityHold`) | all four translate stop control into their own protocol; Antigravity omits `Stop` while `stopCompatibilityHold` holds |
| PreCompact | native | adapter | adapter (+ bridge) | **unsupported** | Antigravity essential gap declared in parity test |
| SessionEnd | native | adapter (Codex clamps hook budget to 3s) | adapter (+ bridge) | **unsupported** | master-hook fan-out runs in Claude/Codex/Grok; Antigravity essential gap |
| SubagentStart | native | not mapped | not mapped | **unsupported** | Claude: binds an Agent-tool subagent's company scope from the parent session |
| SubagentStop | native | adapter | adapter (+ bridge, can block) | **unsupported** | master-hook fan-out runs in Claude/Codex/Grok; Antigravity essential gap |
| Notification | native | **unsupported by Codex hooks** | adapter (+ bridge) | **unsupported** | Codex and Antigravity: essential gap, declared in the parity test |

## Tool matchers (PreToolUse / PostToolUse)

| Claude tool | Codex | Grok | Antigravity | Handling |
|---|---|---|---|---|
| Bash | `Bash` | `run_terminal_command`/`Shell` | `run_command` | aliased, full parity |
| Edit / Write | `Edit`/`Write`/`apply_patch` | `search_replace`/`write` | `edit_file`/`replace_file_content`/`multi_replace_file_content` (`Edit`), `write_file`/`write_to_file` (`Write`) | aliased; `apply_patch` and generic writes map to **Write** (Edit's hook set is a strict subset of Write's) |
| Read / Grep / Glob | native names | `read_file`/`grep`/`list_dir` | `read_file`/`view_file` (`Read`), `grep_search` (`Grep`), `list_dir`/`find_by_name` (`Glob`) | aliased, full parity |
| ExitPlanMode | `update_plan` | — (no plan tool) | — (no plan tool) | Codex parity; Grok and Antigravity essential gap |
| WebSearch | `web_search` (best-effort) | `web_search` | `search_web` | dispatched across all four; canonicalized to `WebSearch` |
| Agent | `spawn_agent` → Agent-matched **PreToolUse** hooks; PostToolUse keeps native `spawn_agent` launch metadata; SubagentStop is normalized into the completed Agent result hooks and retains its native master fan-out | `spawn_subagent` → Agent-matched hooks (payload canonicalized to `Agent` + full toolInput) | `invoke_subagent` → `Agent` | Codex blocking and completion-journaling parity; Grok and Antigravity alias parity |
| EnterPlanMode | — | — | — | essential gap across Codex/Grok/Antigravity (no plan-mode entry tool) |
| MultiEdit / NotebookEdit | — | — | — | tool names never emitted; their hook sets are subsets of Edit/Write, which are dispatched — no guard coverage lost |
| AskUserQuestion / WebFetch | — | — | `ask_question` (UI/IPC modelled) / `read_url_content` (`WebFetch`) | Codex/Grok essential gap; Antigravity models both natively |

## The handling policy

### Repo merge holds

The `lanes-repo-merge-hold` Bash `PreToolUse` hook sends possible merge commands
to `hq runners hold check --command … --json`, including shell-quoted token
concatenations such as `gh pr m"erge"`. hq-cli owns command parsing and the
`lanes.repo-merge-hold` hq-flags gate. The shim bounds each check to five
seconds and denies only a valid exit-3 response with `ok:false` and a non-empty
`error`. A non-empty `message` supplies the deny reason; otherwise the hook
formats the hold details or the returned error. Invalid payloads and malformed
exit-3 responses allow with one diagnostic. This check fails open by design
because hq-cli treats every check error as allow; missing or older hq-cli
versions produce one stderr diagnostic and do not spam. Claude and Codex route
through the same registry entry, and both honor the structured PreToolUse
deny.

1. **Supported ⇒ mirrored.** If a runtime's hook system supports an event, the
   adapter dispatches everything `settings.json` registers for it. "Supported
   but unregistered" is treated as a bug (this is how Codex missed SessionEnd/
   SubagentStop and Grok missed SessionEnd/SubagentStop/Notification until
   2026-08-11).
2. **Unsupported ⇒ declared.** A combination the runtime cannot express lives in
   the parity test's exception list with a one-line reason. An undeclared gap —
   including any NEW matcher added to `settings.json` — fails the build.
3. **Semantics degrade explicitly, not silently.** Grok's remaining gaps are
   `SessionStart` (stdout ignored) and `UserPromptSubmit` (can reject a prompt,
   but nothing it writes reaches the model). The adapter runs those two for
   side-effects and surfaces their output as bounded stderr diagnostics.
   Everything else is translated, not degraded: `PreToolUse`/`PostToolUse`
   `additionalContext` reaches the model, and Codex and Grok Stop blocks are
   both translated to their own stop protocols.
4. **Grok's user bridge mirrors every event; the project registration is
   PreToolUse-only.** Project `.grok/hooks` often never load (observed Grok
   0.2.93), so the user bridge installed under `~/.grok/hooks/` by `hq reindex`
   is the reliable path and registers the full event set. To avoid running a
   passive/side-effect hook twice when a build loads BOTH paths,
   `hq reindex` registers `hq-hook run --host grok` with `--in-hq-tree` under
   `~/.grok/hooks/` so every passive event fires
   exactly once. **Re-run `hq reindex` after updating HQ** so the
   installed user bridge picks up new events.
5. **Fail closed.** If `settings.json` is missing or unparseable, adapters fall
   back to a hardcoded critical-guard set rather than running zero guards.

## Native hook engine (`hq-hook`)

HQ runs hooks directly through the compiled `hq-hook` binary installed under
`~/.hq/bin/hq-hook/stable/`:

```text
~/.hq/bin/hq-hook/stable/hq-hook run --host <claude|codex|grok|antigravity> <Event> --hq-root <root>
```

- **Host registrations.** Shipped templates invoke `hq-hook` natively, and
  `hq reindex` reconciles each host's settings to absolute exec-form entries
  once `hq-hook capabilities --json` covers every hook in the workspace. Run
  `hq doctor` to inspect which core each host and event calls.
- **Custom folder hooks.** Personal, pack, and company hooks under
  `personal/hooks/`, `core/packages/*/hooks/`, and `companies/*/hooks/`
  continue to run as external commands after the native evaluators, keeping the
  same order, stdin bytes, and timeout limits.
- **Legacy path removed.** The legacy shell dispatcher, bash host adapters,
  and local kill switches (`HQ_CORE_NEXT=off`, `~/.hq/state/core-next.off`,
  `HQ_HOOK_ENGINE=off`, `~/.hq/hook-engine.off`) were removed in US-027;
  hooks run via `hq-hook run --host <claude|codex|grok> <Event>` and setting
  removed kill switches has no effect.

## Google Antigravity

Google Antigravity hooks run exclusively through the native Rust `hq-hook`
engine (`crates/hq-hook/src/host/antigravity.rs`), with **zero bash adapter
scripts**.

- **Single-surface registration (`~/.gemini/config/hooks.json`).** `hq reindex`
  registers the `"hq"` named hook spec in `~/.gemini/config/hooks.json`
  (preserving all other user-defined named hooks) and strips any duplicate
  HQ-owned `"hq"` entry from workspace `.agents/hooks.json`. Antigravity merges
  multiple hook configs for the same event and runs them sequentially, so HQ
  intentionally does **not** ship a workspace `.agents/hooks.json` that would
  double-fire against `~/.gemini/config/hooks.json`.
- **4 mapped events:** `SessionStart` (flat handler array; returns
  `injectSteps`), `PreToolUse` (matcher `"*"`; returns `decision: allow|deny|ask`),
  `PostToolUse` (matcher `"*"`; returns `{}`), and `Stop` (flat handler array;
  returns `decision: continue|allow`, omitted by `hq reindex` while
  `stopCompatibilityHold` holds).
- **23 modelled tools:**
  - Filesystem / shell / web / subagent (14): `run_command` (`Bash`),
    `view_file` and `read_file` (`Read`), `write_to_file` and `write_file`
    (`Write`), `replace_file_content`, `multi_replace_file_content`, and
    `edit_file` (`Edit`), `list_dir` and `find_by_name` (`Glob`),
    `grep_search` (`Grep`), `search_web` (`WebSearch`), `read_url_content`
    (`WebFetch`), `invoke_subagent` (`Agent`).
  - UI / IPC / scheduling (9): `update_focus`, `update_steps`, `ask_question`,
    `manage_task` (`Action` restricted to `list`, `status`, or `kill`),
    `send_message`, `manage_subagents`, `list_plugin_accounts`,
    `search_marketplace`, `schedule`.
- **Explicitly declared unsupported events, semantics, and fail-closed tools:**
  - Unmapped Antigravity events: `PreInvocation`, `PostInvocation` (no 1:1 HQ
    lifecycle event).
  - Unmapped HQ events: `UserPromptSubmit`, `PreCompact`, `SessionEnd`,
    `SubagentStart`, `SubagentStop`, `Notification`.
  - `PostToolUse` context injection: unsupported by Antigravity (returns `{}`;
    side-effects only).
  - Fail-closed opaque tools on `PreToolUse`: `run_workflow`, `swarm`,
    `define_subagent`, `manage_task` with `Action: "send_input"`,
    any unmodelled tool outside the 23 modelled tools, and any unknown or
    case-variant argument key.
- **Verification:** `hq doctor --json` checks `antigravity.hooks`,
  `host-core:antigravity-user`, and `hooks.runtime.enforcement` (`PASS` when
  wired and policy-trigger ledger is observed). In a live Antigravity session,
  `bash core/scripts/check-hq-hooks.sh --root "$PWD" --require-ledger` reports
  `OBSERVED`.
