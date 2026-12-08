---
name: archive-finished
description: "Hand off and archive finished child sessions of this session, logging closures and skipped reasons. Triggers: \"archive finished sessions\", \"close the done children\"."
allowed-tools: Bash(bash .claude/skills/archive-finished/scripts/classify.sh:*), Bash(gh pr view:*), Bash(git -C:*), Bash(mkdir:*), Bash(date:*), Read, Write, Edit, AskUserQuestion, mcp__ccd_session_mgmt__list_sessions, mcp__ccd_session_mgmt__get_session, mcp__ccd_session_mgmt__list_events, mcp__ccd_session_mgmt__send_message, mcp__ccd_session_mgmt__archive_session
argument-hint: "[--dry-run] [--include <id,...>] [--exclude <id,...>] [--archive-unanswered] [--log <path>]"
compatibility: "Requires Claude Desktop (mcp__ccd_session_mgmt) and gh CLI. Cannot run in Codex CLI, Grok Build, or Antigravity."
metadata:
  hq_runtimes: "claude-desktop"
  hq_requires: "mcp__ccd_session_mgmt,gh-cli"
---

# /archive-finished — close the finished child sessions

## Runtime guard (Claude Desktop only)

This skill requires Claude Desktop (`mcp__ccd_session_mgmt` session-management tools) and `gh` CLI to inspect, message, and archive child sessions. It cannot run in Google Antigravity, OpenAI Codex CLI, Grok Build, or headless/terminal Claude Code CLI.

**Stop immediately** if `mcp__ccd_session_mgmt` tools are unavailable in this session (or if running in Antigravity, Codex, Grok, or CLI/headless mode). Tell the user in one sentence that `/archive-finished` requires Claude Desktop and cannot run in this runtime, then exit without executing any steps below.

**Arguments:** `$ARGUMENTS`

- `--dry-run`: run steps 1 to 3 and print what would be closed and skipped.
  Send nothing, archive nothing, write nothing.
- `--include <id,...>` / `--exclude <id,...>`: limit the candidates.
- `--archive-unanswered`: archive a finished child that did not answer the
  handoff message by the end of the wait, and log that no handoff thread was
  written. Without it such a child is reported and left open.
- `--log <path>`: the status log to append closure lines to (step 6).

This skill sends one message per finished child and archives sessions. It
needs no extra confirmation: every session it closes passed all checks in
step 3, and it never closes a session that failed one.

## Requirements

Desktop app runtime with the `ccd_session_mgmt` tools. In the terminal CLI or
headless (`CLAUDE_HEADLESS=1`), STOP and say this skill needs the desktop app.

## Process

### 1. List the children

Call `get_session` with `session_id: "self"` to learn this session's own id.
Call `list_sessions` with `linked: true`, `include_archived: false` and
`limit: 100`. A row is a child only when the session that started it is this
session's own id. Every other linked row (the parent, siblings, sessions
started by a child) still goes to the classifier, with `kind: "not_child"`,
so the report names it. When a row does not say who started it, use
`kind: null`. Apply `--include` and `--exclude`.

### 2. Gather the facts per child

For each child, build one candidate object for the classifier. A fact you
cannot check is `null`; never guess it.

- `kind`: `one_off` for a child started for a bounded task. `standing` when
  the caller's lane list or the child's brief names it a standing or ongoing
  lane. `conductor` when the child runs `/conduct` or `/super-conductor`.
  `owner_opened` when the owner started it. When unsure, use `null`.
- `report_done`: read the child's latest report (`list_events`, last
  assistant message). `true` only when it says the work is done and does not
  end on a question or a pending step.
- `prs`: every PR the child opened, from its report, its `list_sessions` row,
  and its branch. For each, run
  `gh pr view <number> -R <owner>/<repo> --json state -q .state` and record
  the state. A PR whose repo is not known is recorded with an empty `repo`.
  Use `[]` only when the child opened no PR.
- `open_ask`: `true` when the child has an ask waiting on the owner in the
  caller's asks file or decision queue under `workspace/reports/conduct/`, or
  ends its last turn on a picker or question.
- `running`: from the child's `get_session` or `list_sessions` state:
  `true` while it is running or starting a turn, `false` when it is idle or
  done. Use `null` when the state field is absent or unfamiliar.
- `owner_typing`: `true` when the owner sent the child a message or drove one
  of its turns in the last 15 minutes (`list_events`).
- `working_children`: how many sessions the child started are still working.

### 3. Classify

Write the candidate array to a temp file under `workspace/scratch/` and run:

```bash
bash .claude/skills/archive-finished/scripts/classify.sh --input <file>
```

It prints one `{session_id, title, decision, reasons}` object per child.
`close` means every check passed. `skip` carries the reasons. Use its output
as the only list of sessions to close. With `--dry-run`, print the close and
skip tables (step 7) and stop.

### 4. Hand off each finished child

For each `close` child, send `send_message` with this body:

> Your parent session checked that your work is done: your report says done,
> every PR you opened is merged or closed, and nothing is waiting on the owner.
> Run `/handoff-and-archive` now. Before the session archives, end the handoff
> report with two lines: `HQ-RESUME: /resumework <thread-id>`, then
> `HQ-ARCHIVE: <the exact archive-decision line from handoff Step 7>`.

`/handoff-and-archive` archives the child through its own handoff checks.
Record the delivery status per child. Do not retry a failed send.

### 5. Collect and archive

Wait for each child's reply with `list_events`, checking about once a minute
for up to 20 minutes. From the reply, read the thread id from the
`HQ-RESUME:` line. As a fallback, match new `workspace/threads/T-*.json` files
created after the message to the child by their session and title fields.

The child archives itself. This session never calls `archive_session` for a
child that replied.

- `HQ-ARCHIVE: archive: yes` and `get_session` shows the child archived:
  record the thread id.
- `HQ-ARCHIVE: archive: yes` but the child is still open (pinned or in use):
  record the thread id and report that the owner has to archive it from the
  sidebar.
- Any other `HQ-ARCHIVE` line, a missing one, or a reply with no handoff:
  leave the child open and report the reason it gave, or "archive decision
  not reported". Never override it.
- No reply by the end of the wait, without `--archive-unanswered`: leave it
  open and report it.
- No reply by the end of the wait, with `--archive-unanswered`: first gather
  the step 2 facts for that child again and rerun the classifier on them.
  Then check its working folder: when the child has a worktree,
  `git -C <worktree> status --porcelain` must exit 0 and print nothing. Also
  check that no background work is aimed at it (an active lane, agent or
  monitor the caller tracks for that child). Archive it with
  `archive_session` (reason `"Finished; no handoff reply"`) only when the
  classifier says `close` and both checks pass. When you cannot tell whether
  it has a worktree, the git command fails, or the background check cannot
  run, leave it open and report why. Record
  "no handoff thread". If the app keeps it open, report that the owner has to
  archive it from the sidebar. Do not retry in a loop.

### 6. Log

Append one line per closed child to the caller's status log:

```text
- <UTC time> closed <title> (<session id>) · thread <thread id or "no handoff thread"> · shipped: <PRs or result>
```

Log path, first match wins: `--log`; the caller's overnight report
`workspace/reports/conduct/<link>-overnight.md` when it has a conduct link;
otherwise `workspace/reports/archive-finished/<YYYY-MM-DD>.md`.

### 7. Report

One table of closed sessions (title, thread id, what shipped) and one table
of skipped sessions (title, reasons). Name any session left open in step 5
with its reason. Link each session as `[title](#<session id>)`.

## Rules

- Close only sessions the classifier marked `close`. A failed or unknown
  check means skip; re-check on the next run.
- Never close standing lanes, conductor sessions, sessions the owner opened,
  or sessions this session did not start.
- A child that replied is archived only by its own handoff. This session
  archives a child only under `--archive-unanswered`, after the full wait and
  a fresh pass of every check.
- Do not run `/handoff` for this session.
