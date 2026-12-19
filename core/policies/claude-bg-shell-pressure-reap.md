---
id: claude-bg-shell-pressure-reap
title: Idle background Bash tasks are reaped by Claude Code's PSI watcher, not by OOM — poll with hq monitor or a detached process
when: run_in_background || ((oom || (low && memory)) && (background || poller || killed || stopped))
on: [PreToolUse, UserPromptSubmit]
enforcement: hard
public: true
version: 4
created: 2026-09-15
updated: 2026-12-18
source: incident-response
learned_from: bg-task-memory-kill-investigation-2026-09-14
---

## Rule

In Claude Code, never idle-wait on external state with a `run_in_background` Bash task, and never re-arm one after a memory-pressure kill.

Scope: Claude Code sessions only. In Codex or Grok, ignore this rule.

1. **Know the killer.** A background Bash task that ends `killed` with "was stopped because the system is running low on memory" was killed by the Claude Code CLI, not the kernel OOM killer. On a memory-pressure signal the CLI kills every running background shell in an interactive session where the user has not interacted for 30 minutes, the main loop is not busy, and no subagent, teammate or workflow task is running. `hq monitor` tasks, print-mode/SDK sessions and truly detached processes are exempt.
2. **Do not diagnose it with `free`.** Read `/proc/pressure/memory`, `/proc/pressure/cpu` and `workingset_refault_file` in `/proc/vmstat`. Confirm with `journalctl -k | grep -i oom` before blaming the kernel.
3. **Wait with something that survives.** Preferred: `hq monitor start --description '<what changed>' --command 'until <check>; do sleep 30; done' --persistent`. Otherwise a bounded detached waiter with a hard deadline, a recorded PID, a stop path, and a status file that a wake path reads. Long builds and test suites that do real work may still run in the background; write their output to a log.
4. **`CLAUDE_CODE_DISABLE_BG_SHELL_PRESSURE_REAP=1` is the operator's decision.** Do not set it silently.
5. **Never promise a result that depends on a reapable background task.** Use a survivable poller, or tell the user plainly that no wake path exists.
6. **Reduce the stall, not the symptom.** Reclaim abandoned long-lived sessions only after confirming with their owner, and stagger heavy jobs. Never pattern-kill processes to free memory.

The detached-waiter recipe and the PSI details: Reference below.

## Reference

The full text behind the Rule section above: procedure, commands, examples and edge cases.

Scope: Claude Code sessions only. The `run_in_background` fact is emitted only for Claude Code's Bash tool; in Codex or Grok, ignore this rule. The PSI mechanism below is the Linux path; on other OSes the same reap listens to the OS memory-pressure signal instead.

1. **Know the killer.** A harness-tracked background Bash task (`run_in_background: true`) that ends as `killed` with the summary *"was stopped because the system is running low on memory"* was killed by the Claude Code CLI itself. The kernel OOM killer, cgroup `memory.max`/`memory.high`, systemd-oomd, and earlyoom are not involved. The CLI's bundled Bun runtime arms a Linux PSI trigger `some 150000 2000000` on `/proc/pressure/memory`: 150 ms of memory stall anywhere on the host within a 2 s window. When it fires, the CLI kills every running background shell in any interactive session where:
   - the user has not interacted for 30 minutes,
   - the main loop is not busy, and
   - no subagent, teammate, or workflow task is running.
   hq monitor tasks, print-mode/SDK sessions, and processes genuinely detached from the harness (forked into a new session, see rule 3) are exempt.

2. **Do not diagnose it with `free`.** Free and available RAM are never compared. A host with 30+ GB "available" still trips the trigger when page-cache refaults or CPU saturation stretch reclaim. Use `/proc/pressure/memory` (avg10/avg60), `/proc/pressure/cpu`, and `workingset_refault_file` in `/proc/vmstat`. Before blaming the kernel, confirm with `journalctl -k | grep -i oom` and the cgroup's `memory.events`.

3. **HARD: do not idle-wait on external state with a harness-tracked background task, and never re-arm one after a memory-pressure kill.** A `sleep`/`until`/`tail` loop waiting on a log, CI run, deploy, or lane is exactly what the reap targets once the session goes idle, and a re-armed loop is reaped again at the next stall burst. Long builds and test suites that do real work may still run as background tasks (see `hq-foreground-timeout-killed-by-harness-deadline`). Write their output to a log so a reaped run can be diagnosed and re-run. For waiting, pick something that survives:
   - **Preferred:** `hq monitor start --description '<what changed>' --command 'until <check>; do sleep 30; done' --persistent` for waits that may pass 30 minutes. Its delivery path is separate from harness-tracked background Bash tasks.
   - A **bounded** detached waiter that writes a status file, plus a wake path that reads it (Monitor, `ScheduleWakeup`, or a cron job). It needs a hard deadline, a recorded PID, and a stop path, so it cannot pile up orphans. On Linux:
     ```bash
     rm -f "$dir/poll.pid"   # a stale PID file would satisfy the wait below
     setsid --fork sh -c 'd=$1; shift; echo $$ >"$d/poll.pid"; exec timeout 2h "$@"' _ "$dir" <command> [args...] >"$dir/poll.log" 2>&1 </dev/null
     for _ in $(seq 50); do [ -s "$dir/poll.pid" ] && break; sleep 0.1; done
     ps -o ppid= -p "$(cat "$dir/poll.pid")"   # must not be this shell ($$); usually 1
     ```
     `setsid --fork` returns before the PID file is written, hence the wait. Stop it with `kill "$(cat "$dir/poll.pid")"`, never with a pattern kill. Do not use `setsid nohup … &`: from the tool shell `setsid` is not a process-group leader, so it calls setsid(2) in place and stays the shell's child (`pgid == sid`, but `ppid` is still the shell). macOS has no setsid(1); use a double fork there.
   - For long unattended polls that must be harness-tracked, set `CLAUDE_CODE_DISABLE_BG_SHELL_PRESSURE_REAP=1` in the user-scope `env` block of `~/.claude/settings.json` or in the session launcher. It applies only to sessions started afterwards. The trade-off: on real exhaustion the kernel OOM killer becomes the backstop. That decision belongs to the operator; do not set it silently.

4. **Never promise a result that depends on a reapable background task.** If the only wake path is a `run_in_background` sleep loop in a session the user will leave idle, the result will not arrive. Use one of the survivable pollers above, or tell the user plainly that no wake path exists.

5. **Reduce the stall, not the symptom.** On a shared host, the durable fix is lowering memory stall. Reclaim abandoned long-lived sessions only after confirming with their owner, and stagger heavy jobs (coverage test runs, embedding, many agent lanes) rather than running them all at once. Never pattern-kill processes to free memory.

## Verification

The constants are compiled into the CLI and can change between releases. Before relying on them, re-check the running binary:

```bash
E=/proc/<claude-pid>/exe   # works even when the install was upgraded and the file deleted
grep -abo 'some 150000 2000000' "$E"
grep -abo 'CLAUDE_CODE_DISABLE_BG_SHELL_PRESSURE_REAP' "$E"
ls -l /proc/<claude-pid>/fd | grep pressure   # armed watcher holds /proc/pressure/memory
```

These were verified in Claude Code 2.1.215, 2.1.263, and 2.1.271: the 30-minute idle constant is `1800000`, and the reason code `memory_pressure` maps to the kill message.
