---
name: tui-monitor
description: Run or build a live read-only terminal monitor (TUI) for Mac, Windows, Linux, or ssh boxes. Use for Mac/Windows monitor, slow machine, or bottleneck checks. Zero remote install.
allowed-tools: Bash(bash .claude/skills/tui-monitor/scripts/scaffold.sh:*), Bash, Read, Write, Edit
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
---

# Terminal Monitor (TUI) for Mac, Windows, and Linux

This skill sets up and opens a live, read-only terminal monitor: one full-screen
view that refreshes every few seconds and shows CPU, memory, disk, load (or
Windows processor queue), and top programs on this machine and any other Mac,
Linux, or Windows machines you can reach over ssh.

Use it when someone wants a live monitor open on screen ("monitor my Mac",
"Windows monitor", "why is my laptop slow") or wants a quick `--once` snapshot
so a session can answer *"Where are my bottlenecks and what can I do to remove
them?"*. For a one-off chart or web dashboard, use a different tool.

## Quick start (monitor this Mac, Windows PC, or Linux box)

1. Pick a short lower-case name (for example `boxmon`) and a home for it. A
   personal monitor goes in `personal/tools/<name>/`; a shared company monitor
   goes in `companies/{company}/skills/<name>/scripts/` with its own `SKILL.md`.
   Never put a monitor in `core/`.
2. Scaffold from the template:

   ```bash
   bash .claude/skills/tui-monitor/scripts/scaffold.sh personal/tools/boxmon boxmon
   ```

3. Verify it passes:

   ```bash
   python3 personal/tools/boxmon/selftest.py
   ```

4. Open it for the user right away:
   - **macOS:** `chmod +x personal/tools/boxmon/boxmon personal/tools/boxmon/boxmon.command && open personal/tools/boxmon/boxmon.command`
   - **Windows:** run `personal\tools\boxmon\boxmon.cmd` (or `py -3 personal\tools\boxmon\boxmon.py` in Windows Terminal / PowerShell)
   - **Linux:** `chmod +x personal/tools/boxmon/boxmon && personal/tools/boxmon/boxmon`

5. **Diagnose bottlenecks in a session:** run `python3 personal/tools/boxmon/boxmon.py --once` (or `personal/tools/boxmon/boxmon --once`) and feed the snapshot into your bottleneck review (CPU load/queue spikes, runaway build or test processes, disk pressure, idle secondary machines).

## 1. Scaffold layout

`scaffold.sh` copies `template/` and renames `tuimon` to `<name>` everywhere:

| File | What it is |
|------|-----------|
| `<name>.py` | The renderer: threads, history, verdicts, layout, keys (macOS, Linux, and Windows). |
| `collector.py` | Runs on macOS and Linux (local or over ssh) and prints one JSON line per interval. |
| `collector-windows.ps1` | Read-only PowerShell collector for Windows (local or over ssh via `-EncodedCommand`). |
| `<name>` | POSIX launcher. Resolves its own folder, so it runs from anywhere. |
| `<name>.command` | macOS double-click launcher that sizes its own Terminal window. |
| `<name>.cmd` | Windows launcher for Windows Terminal, PowerShell, or Command Prompt. |
| `hosts.example` | Example for `~/.config/<name>/hosts` (including display aliases and `windows:` targets). |
| `selftest.py` | The checks in section 10. |

Run `python3 <dest>/selftest.py` straight away. It must pass before you change
anything, so later failures are yours.

## 2. Collector and renderer are separate programs

The collector measures; the renderer draws. Keep them apart:

- Each collector is one self-contained script with no third-party dependencies.
  It prints one JSON object per line, flushes, sleeps, repeats. It holds no
  state the renderer needs except what is in the line.
- The renderer starts one collector per machine as a child process (one thread
  each), reads lines, keeps the last sample and a short history per series
  (`collections.deque(maxlen=...)`), and redraws from that state on its own
  clock. A slow or dead machine never blocks the frame.
- Rates (bytes per second, CPU percent from tick counters) are computed in the
  collector from two of its own readings, so the renderer never needs two
  samples to show a number.
- The collector exits by itself when the reader goes away: a failed write
  (`BrokenPipeError`) or `os.getppid() == 1`.

For sources that are not machines (an HTTP endpoint, a database replica, a
cloud API), use the same split with tiers: one thread per source, each with its
own refresh interval, keeping the last good data and the last error. Slow or
costly tiers cache their last result on disk (for example
`~/.cache/<name>/<tier>.json`, written to a temp file then renamed) so a
restart shows data at once and marks it "(cached)". Show each tier's age in a
footer line. `r` wakes every tier now.

## 3. Standard library only, no sudo

- Python 3.9 or newer, standard library only, because that is what stock macOS
  (`/usr/bin/python3`), Linux, and standard Windows Python ship with. No
  `pip install`, no curses (the template draws with plain ANSI escapes, and
  enables Virtual Terminal processing on Windows automatically).
- No sudo or admin elevation, ever. If a reading needs elevated privileges,
  use a standard-user source (`sysctl`, `vm_stat`, the Linux proc filesystem, `ps`, `Get-Counter`,
  `DriveInfo`, `Get-Process`) or display `n/a` with a plain note.
- Shell out with a list argv and a timeout (`subprocess.run([...], timeout=5)`),
  never `shell=True`.
- A monitor that needs a third-party package (a database driver, for example)
  gets it from its launcher with an isolated runner such as
  `uv run --with '<pkg>' python -I <name>.py`, never from a global install.

## 4. Remote machines over ssh, nothing installed

### macOS and Linux remotes

The Python collector is streamed to the remote machine on stdin:

```bash
ssh -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=5 -o ServerAliveCountMax=2 \
    -- user@host "TUIMON_INTERVAL=2 python3 -u -" < collector.py
```

### Windows remotes (`windows:user@host`)

Prefix a Windows ssh target with `windows:` in the CLI args or hosts file
(`windows:user@host  Build PC`). The renderer encodes `collector-windows.ps1`
as UTF-16LE base64 and sends it over ssh via
`powershell -NoProfile -NonInteractive -EncodedCommand ...`:

- Nothing is copied to or written on the Windows machine, and it avoids
  WMI/CIM (`Get-CimInstance` fails with "Access denied" for standard users over
  ssh).
- Works on Windows PowerShell 5.1 and PowerShell 7+.
- One-time setup on the Windows machine: OpenSSH Server running, the caller's
  public key in `authorized_keys` (or `C:\ProgramData\ssh\administrators_authorized_keys`
  for admin accounts), and the ssh user in the **Performance Monitor Users**
  local group for CPU, processor queue, and uptime counters. Without that group,
  memory, disk, and process counts still display and CPU shows `n/a` with a
  plain note.

### Common ssh safety rules

- `BatchMode=yes` so ssh fails instead of asking for a password inside the TUI.
  The person sets up key login once (`ssh user@host true` must work).
- `ServerAlive*` options so a machine that drops off the network turns offline
  within seconds.
- `--` before the target, and the renderer rejects targets that start with
  `-`, so a hosts-file line cannot become an ssh option.
- When the renderer quits it kills each child process (process group on POSIX,
  `terminate()` on Windows); the remote collector exits on its next write.
- If a machine goes away, mark it offline, keep its last sample greyed out,
  and reconnect every 5 seconds.

## 5. Hosts come from a config file

Never hardcode hostnames, usernames or IP addresses in the scripts. The
renderer reads targets in this order:

1. targets on the command line (`<name> user@host windows:user@winbox ...`);
2. the `<NAME>_HOSTS` environment variable (space separated);
3. `~/.config/<name>/hosts`, one ssh target per line, optionally followed by a
   display name (`user@studio-box  Mac Studio`), `#` starts a comment.

With none of them it shows this machine only. When someone asks to add a
machine, ask for its ssh target and add the line to their hosts file for them.
Friendly names belong in that person's config too, never in the script.

## 6. Verdicts and status

Every machine (or source) gets one word and one colour, computed in one
function from the latest sample:

| Verdict | Colour | Meaning |
|---------|--------|---------|
| connecting | grey | no sample yet |
| healthy | green | nothing crossed a threshold |
| busy | yellow | at least one soft threshold crossed |
| strained | red | at least one hard threshold crossed |
| offline | red | the collector exited, or no sample for 4 intervals |

- Put the thresholds in named constants at the top of the renderer and quote
  them in the README, so a reader can check why a machine is yellow. The
  template's: load (or Windows processor queue) per core over 1.5 busy, over 3
  strained; Windows CPU at or above 90% busy, 98% strained; memory over 85%
  busy, over 95% strained; disk under 10% free busy, under 5% strained.
- Return the reasons with the verdict ("load 36 on 18 cores", "queue 24 on 8
  cores", "disk 4% free") and print them next to it. A colour without a reason
  is not useful.
- The header carries one coloured dot per machine, so the whole fleet's state
  reads in one line. A summary verdict for several sources is the worst of
  them.
- Keep verdict text plain: "memory tight", not a raw kernel level number.

## 7. Layout and width

- Group by category, one row per machine: MACHINES, CPU, MEMORY, DISK, then
  a TOP PROGRAMS block with one column per machine. Comparing machines is
  then a vertical read.
- Every line is built to exactly the terminal width with a `clip(s, w)` helper
  that counts visible characters and skips ANSI codes, then pads. Nothing
  wraps.
- Fixed-width parts first (name column, bar, percent, figures), then give the
  remaining width to sparklines, capped so they do not stretch absurdly.
- Columns side by side when they fit (the template allows about 44 columns
  each), stacked when they do not. Below the minimum width (60), render at the
  minimum and let the terminal cut it.
- A short terminal drops the blank spacer rows first, then shortens the
  longest list, then cuts at the bottom.
- History as sparklines (`▁▂▃▄▅▆▇█`) and current values as bars (`█` filled,
  `░` empty), coloured green to yellow to red by level. Respect `NO_COLOR`.
  Use 24-bit colour when `COLORTERM` says so, else the 256-colour cube.
- Times relative and short ("3m ago"); sizes in K, M, G, T with one decimal
  under 100.

## 8. Flags, keys and launchers

Flags every monitor supports:

| Flag | Does |
|------|------|
| `--once` | Wait until each machine has a sample or is offline, print one frame to stdout and exit. Width from `COLUMNS`. Used by tests and by agents that want a snapshot. |
| `--local` | This machine only; ignore the hosts file. |
| `--interval=N` | Seconds between samples (minimum 1). |
| `-h`, `--help` | Print the module docstring. |

Keys in the live view: `q`, Esc or Ctrl-C quits; `r` reconnects offline
machines (or refreshes every tier) now. Add page keys (`s` for a second page,
`m` back, tab to switch) when the monitor grows a second page.

Launchers resolve their own folder and call the renderer by that path, so they
work from any directory and contain no absolute paths:
- macOS `.command` sizes the Terminal window (`printf '\033[8;<rows>;<cols>t'`)
  and sets the title before handing over. Sync tools do not always preserve the
  executable bit, so run `chmod +x <name> <name>.command && open <name>.command`
  the first time.
- Windows `.cmd` sets the window title and launches via `py -3` or `python`.
- A launcher that needs secrets injects them with `hq secrets exec --only
  <NAMES> -- ...` and never prints them.

## 9. Read-only and private

- The monitor and its collectors only read. They never kill, restart, clean
  up or change anything on a watched machine, even when a verdict is red. A fix
  is a separate, explicit action the person asks for.
- Network sources use GET or read-only database roles with a statement
  timeout. Cloud reads use read-only credentials.
- Only what the panel shows leaves the collector. Process names leave, their
  arguments do not (arguments can hold tokens and file paths). Never put
  secrets, hostnames or personal paths in a sample's text.
- Files the monitor reads from HQ are found relative to the script or through
  an environment variable, never through an absolute home path.

## 10. Test before you hand it over

`selftest.py` runs these checks; run it after every change and give the
result when you report:

1. Windows collector static safety checks (no write or WMI/CIM cmdlets,
   `-EncodedCommand` length under `cmd.exe`'s 8,191-char limit), host-spec
   parsing, and Windows frame rendering at 60, 100 and 180 columns.
2. `--once` at 60, 100 and 180 columns exits 0, every line fits the width, and
   each section heading is present.
3. On macOS/Linux, a full-screen run in a pseudo-terminal draws a frame, quits
   on `q` with exit code 0, and restores the terminal (leaves the alternate
   screen, shows the cursor).
4. Afterwards no collector is running on this machine, and with
   `selftest.py user@host` none is left on the remote either.

Also look at one `--once` frame yourself at a narrow and a wide width with the
colour codes stripped (`sed 's/\x1b\[[0-9;]*m//g'`): columns should line up and
no reading should say something misleading. Then point an unreachable host at
it (`<name> --once nobody@invalid.invalid`) and confirm it shows offline with
the ssh error rather than hanging.

When it passes, open it for the person with the `.command` launcher (macOS),
`.cmd` launcher (Windows), or plain launcher (Linux) rather than asking them
to type the command.
