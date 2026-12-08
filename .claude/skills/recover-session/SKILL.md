---
name: recover-session
description: Recover sessions that hit context limits without a handoff.
allowed-tools: Read, Write, Bash, Glob, Grep, AskUserQuestion
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
---

# /recover-session - Dead Session Recovery

Find and recover sessions across all four HQ harnesses (Claude Code, Codex CLI, Grok Build, and Google Antigravity) that died from context limits ("Prompt is too long", "Conversation too long", "Error during compaction", or context-window exceeded errors) without running `/handoff`. Reconstructs thread JSON from JSONL session data so work is tracked in HQ.

**User's input:** $ARGUMENTS

## Arguments

- No args: scan last 7 days, interactive selection
- `--days N`: scan last N days (default 7)
- `--session UUID`: recover specific session by ID
- `--dry-run`: show what would be recovered, don't write anything

## Process

### 1. Scan for Dead Sessions

Parse arguments. Set `DAYS` from `--days` or default to 7.

**Supported harness stores** (all four scanned read-only):

| Harness | Store path | Notes |
|---|---|---|
| `claude-code` | `~/.claude/projects/**/*.jsonl` | Excludes `*/subagents/*` |
| `codex` | `~/.codex/sessions/**/*.jsonl` | Rollout JSONL files (`YYYY/MM/DD/rollout-*.jsonl`) |
| `grok` | `~/.grok/sessions/**/updates.jsonl` | URL-encoded cwd + `<session-id>/updates.jsonl` |
| `antigravity` | `~/.gemini/antigravity/brain/*/.system_generated/logs/transcript.jsonl` | Conversation ID from `brain/<id>/` |

**Death signals** (the session ends with these patterns in its last 20 lines):
- `"Prompt is too long"` (API rejects the request)
- `"Conversation too long"` or `"Error during compaction"` (`/compact` failure)
- `"context_length_exceeded"`, `"context window exceeded"`, or `"maximum context length"`
- No productive content follows the error (session is truly dead; sessions that compacted and continued are excluded)

**Running-session exclusion:** Always exclude the currently running session by checking `HQ_SESSION_ID`, `CLAUDE_CODE_SESSION_ID`, `CLAUDE_SESSION_ID`, `CODEX_SESSION_ID`, `CODEX_THREAD_ID`, `GROK_SESSION_ID`, and `ANTIGRAVITY_CONVERSATION_ID`.

**Step 1a: Stream-scan candidates across all 4 harnesses** — never read full transcripts wholesale into memory; run the native Rust streaming scanner (`hq-hook session-scan`), which checks tail death signals, extracts lightweight metadata, excludes the running session, and cross-references `workspace/threads/` to skip already-recovered sessions:

```bash
hq-hook session-scan scan \
  --threads-dir workspace/threads \
  --exclude-running \
  --json
```

Filter the returned `sessions` array to the last `DAYS` days (by `last_timestamp`), or to the matching `session_id` if `--session <UUID>` was provided.

If the filtered `sessions` array is empty, report "No unrecovered dead sessions found" and stop.

### 2. Present Candidates

If `--session UUID` was provided, skip to step 3 with that session.

Otherwise display a table:

```
Dead Sessions Found (last {DAYS} days):

  # | Harness     | Died       | Slug                     | Project | Size
  1 | claude-code | 2026-02-12 | linked-watching-lovelace | HQ      | 3.4MB
  2 | antigravity | 2026-02-11 | 8d18a362-a2d9-4043-a15d  | {company} | 858KB
```

Use `AskUserQuestion` to let user pick which to recover (number, or "all").

### 3. Extract State from JSONL

**CRITICAL: Never read the full JSONL into context or load huge files wholesale into memory. Always stream line-by-line via `hq-hook session-scan`.**

For each selected session, run the native Rust streaming extractor via Bash. It streams line-by-line across Claude Code, Codex CLI, Grok Build, and Google Antigravity transcript shapes and outputs a compact (<5KB) summary JSON:

```bash
hq-hook session-scan extract \
  --file "/abs/path/to/session.jsonl" \
  --json
```

Read the compact JSON summary (`harness`, `session_id`, `path`, `cwd`, `tools_used`, `head_messages`, `tail_messages`). Skip any session that is a subagent or matches a running session ID.

### 4. Detect Company

Decode `project_dir_encoded` and inspect `cwd` + `files_edited`/`files_written`:

- `cwd` contains `repos/private/{company}` → {company}
- `cwd` contains `repos/private/{company}-` → {company}
- `files_touched` include `companies/{co}/` → that company
- Fallback: "personal"

Decode project dir for display:
- `-Users-{your-username}-Documents-HQ` → "HQ"
- `-Users-{your-username}-Documents-HQ-repos-private-{company}` → "{company}"
- etc. (replace leading path + `-` with readable name)

### 5. Generate Thread JSON

Using extracted data, generate a summary and next_steps from:
- `first_user_message` — what the session set out to do
- `last_5_summaries` — what it was doing when it died
- `files_edited` + `files_written` — scope of work

Build thread in HQ format:

```json
{
  "id": "T-{YYYYMMDD}-{HHMMSS}-recovered-{slug-fragment}",
  "created_at": "{died_at}",
  "summary": "{1-2 sentence AI-generated summary}",
  "status": "interrupted",
  "category": "recovered",
  "company": "{detected company}",
  "git": {
    "branch": "{git_branch}",
    "repos": {}
  },
  "files_touched": ["{relativized file paths}"],
  "next_actions": ["{inferred from death context}"],
  "recovery": {
    "harness": "{harness}",
    "original_session_id": "{session_id}",
    "original_slug": "{slug}",
    "death_timestamp": "{died_at}",
    "death_count": 0,
    "total_lines": 0,
    "project_dir": "{decoded project name}"
  }
}
```

Use the death timestamp (not current time) for the thread ID — represents when work happened.

Relativize file paths: strip `~/HQ/` prefix.

If `--dry-run`, display what would be written and stop here. Do NOT write any files.

Write to `workspace/threads/{thread_id}.json`.

### 6. Update Handoff Artifacts

**Update `workspace/threads/recent.md`:**
Regenerate table of last 15 threads (sorted by date descending):
```markdown
| Thread | Created | Summary | Status |
|--------|---------|---------|--------|
| T-...-recovered-... | 2026-02-12 | ... | interrupted |
```

**Update `workspace/threads/INDEX.md`:**
Add recovered thread to the full threads table.

**Write `workspace/threads/handoff.json`:**
```json
{
  "created_at": "{now ISO8601}",
  "message": "Recovered dead session: {slug}",
  "last_thread": "{thread_id}",
  "thread_path": "workspace/threads/{thread_id}.json",
  "context_notes": "{summary}. Died from context limits. {next_actions[0] if any}"
}
```

**Skip** (unsafe in recovery context):
- Auto-committing repos (can't know what was dirty at death vs now)
- Personal/core knowledge repo commits (company knowledge changes sync through the company vault)
- qmd reindex (user can run `qmd update`)

### 7. Report

```
Session Recovery Complete
═════════════════════════

Thread:   {thread_id}
Harness:  {harness}
Died:     {death timestamp}
Session:  {slug} ({session_id})
Company:  {company}
Summary:  {conversation_summary}
Files:    {N} files touched
Commits:  {N} git commands found in session

Thread saved: workspace/threads/{thread_id}.json

Next:
  - Review: Read workspace/threads/{thread_id}.json
  - Continue: /nexttask (recovered thread will appear)
  - Reindex: qmd update (if needed)
```

If multiple sessions recovered, show summary table then per-session details.

## Rules

- NEVER cat/read entire JSONL files — always stream via `hq-hook session-scan`
- Always exclude the currently running session via `HQ_SESSION_ID`, `CLAUDE_CODE_SESSION_ID`, `CLAUDE_SESSION_ID`, `CODEX_SESSION_ID`, `CODEX_THREAD_ID`, `GROK_SESSION_ID`, and `ANTIGRAVITY_CONVERSATION_ID`
- Keep total context from extraction under 5KB per session
- Cross-reference existing threads BEFORE running extraction (cheap check first)
- Recovery threads use death timestamp, not current time, for thread_id
- Never auto-commit repos during recovery — user must verify what's dirty now vs then
- Skip subagent JSONL files (in `subagents/` or containing `subagentId`)
- Relativize all file paths to HQ root in thread JSON
- `--dry-run` must not write any files
