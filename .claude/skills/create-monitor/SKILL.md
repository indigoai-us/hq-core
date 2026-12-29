---
name: create-monitor
description: Put a live terminal monitor (TUI) in an HQ Desktop side panel, beside Home or a project, on the Mosaic, in a tab, or floating. Reuses a running copy.
allowed-tools: Bash(bash .claude/skills/create-monitor/scripts/place-monitor.sh:*), Bash(bash .claude/skills/create-monitor/scripts/run-titled.sh:*), Bash, Read
compatibility: "Needs HQ Desktop on macOS, the build that shows panes. Elsewhere the script stops with a clear message. Works across Claude Code, Codex CLI, Grok Build, and Antigravity."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
---

# Put a monitor in HQ Desktop

HQ Desktop can show a terminal program in a pane next to a chat or a page. This
skill takes a live monitor and puts it where the owner wants it, with one
script: `scripts/place-monitor.sh`. A monitor here is any full-screen terminal
program that keeps refreshing.

It needs HQ Desktop on macOS, in the build that has panes. On another system
the script stops with exit 6 and changes nothing. When the app is missing or
closed it stops with exit 3; see "When HQ Desktop is not running".

Run the script yourself. Never ask the owner to type a command.

## 1. Pick the monitor

Use the first of these that fits:

1. A launcher or command the owner named. Arguments go after it.
2. A monitor skill the bound company already has. Read that skill for its
   launcher path, and place it from a session bound to that company, since it
   shows that company's data.
3. No monitor yet: build one first with the tui-monitor skill, then come back
   here to place it. That skill says where a new monitor lives.

## 2. Pick the place

When the owner already named the place, skip the question. Otherwise ask once
with the picker (`AskUserQuestion`, `request_user_input` or `ask_question`):

Question: "Where should {monitor} go in HQ Desktop?"

- **Beside this chat (Recommended)**: "Opens to the right of this conversation, so you can watch it while we work."
- **Beside Home or a project**: "Opens to the right of your Home page or a project's page. That page has to be open already."
- **On the Mosaic**: "Adds it to your Mosaic, next to your chats and pages."
- **Its own tab**: "Opens in a tab by itself. Nothing else moves."

Answers typed in their own words map like this: under the chat is `below`,
floating or picture in picture is `float`, a Terminal window is `terminal`.

## 3. Place it

```bash
bash .claude/skills/create-monitor/scripts/place-monitor.sh --where side -- <command>
```

| Place | Options |
|---|---|
| Beside this chat | `--where side` |
| Under this chat | `--where below` |
| Beside Home | `--where side --beside home` |
| Beside a project's page | `--where side --beside project:<project id>` |
| Beside any other open pane | `--where side --beside <pane id or words from its title>` |
| On the Mosaic | `--where mosaic` |
| Its own tab | `--where tab` |
| Floating over this chat | `--where float --corner br` (`tl`, `tr`, `bl` or `br`) |
| A Terminal window, outside the app | `--where terminal` |

- **This chat** is the pane the session runs in. HQ Desktop tells the session
  which one (`TERN_PANE`), so no id is needed. `--list` prints every open pane
  with its id, tab, kind and title when you need another one.
- **`--name <words>`** is the title the pane shows. Without it the launcher's
  file name is used.
- **`--cwd <folder>`** is the folder the monitor starts in, by default the
  folder the script is run from. It has to exist. A relative one is turned
  into a full path first.
- **One copy per monitor.** If a pane already runs the same command, the script
  says where it is and starts nothing, for every place including `terminal`.
  A copy that was set aside (parked) in the app counts too. Add `--move` to
  bring a copy that sits in a tab to the new place.
- **Which monitor is which.** A monitor is known by its command as typed, with
  one adjustment: a word that names an existing file, by full path or in the
  folder the monitor starts in, is read as that file's full path. So `btop`
  is one monitor from any folder, and `python3 mon.py` started in two folders
  that each hold a `mon.py` is two monitors. The script records this identity
  in the pane when it opens it, together with the folder it started in, so
  the monitor is still recognized after its program moves to another folder.
  The same words started again from the same folder are always the same
  monitor, also when a file they name (a log, say) has appeared since.
  - A pane the script did not start carries no record. It is matched from its
    listed command and the folder the app lists for it, on a best-effort
    basis.
  - A word that starts with `-` and a folder's name are never read as files.
  - A program typed as a bare name and the same program typed by its full
    path count as two monitors. Use one form for a monitor.
  - A command that depends on its folder without naming a file there, such as
    `npm run monitor` or `python3 -m mon`, counts as one monitor everywhere:
    the second folder is told "already open". To run one per folder, give
    each folder a small launcher file and place that.
  - A link is read as the file it points at. Re-pointing a launcher link (an
    upgrade that moves `current` to a new version) makes it a new monitor for
    calls from another folder; close the old pane first.
- **Where a launcher is looked for.** A launcher named by a relative path is
  looked for in the folder the script is run from, then in the `--cwd` folder.
  A bare name that is a program on the PATH stays a bare name.
- **The terminal check.** Every monitor starts through a small wrapper. If the
  monitor is a program that ignores per-user terminal settings, as the system
  `top` does, or the pane has no description of its terminal type, the wrapper
  switches the terminal type to `xterm-256color` so the program does not stop
  with "Error opening terminal". A setup that works is left alone. A launcher
  script that starts such a program itself has to set `TERM=xterm-256color`
  for it.
- **What the script cannot see.** A monitor that runs in a Terminal window is
  not in the app's list of panes: have it quit there first, so two copies do
  not do the same work twice.
- **The owner's view stays where it is.** The script never switches tabs.
  Add `--show` only when the owner asked to see the monitor now and it landed
  in another tab.
- **`--dry-run`** prints the exact calls and changes nothing. A refused call
  changes nothing either. A launcher that lost its executable bit gets it back
  only when the monitor is really about to open.
- Never name a pane with the app's `rename` command. It renames the whole tab,
  and next to a chat that is the owner's conversation. The script titles the
  pane itself.

The script ends with `block=<pane id>`. Exit codes: 0 placed or already open,
2 wrong call, 3 HQ Desktop is not installed or not running, 4 the pane or page
was not found or more than one matched, 5 a step failed or the app refused,
6 not a Mac. When `--beside project:<id>` or title words fit more than one
page, the script lists them and stops with 4: give the whole project id, or
`project:<company>/<id>` when two companies have a project of that id, or the
pane id.

## 4. Check it, then say where it is

```bash
bash .claude/skills/create-monitor/scripts/place-monitor.sh --check <pane id>
```

It answers one of three ways:

- `live tab=<n>` and the monitor's first lines, exit 0. The work is done when
  those lines are the monitor's own header.
- `stopped tab=<n>` and what the monitor printed before it ended, exit 5. Read
  those lines, fix the cause, close the pane with `--close`, and place it
  again.
- "No pane has the id", exit 4. The pane is gone.

Then tell the owner in one line where the monitor is and which key quits it.

To take one down, run the script with `--close <pane id>`. It only closes panes
it started; the owner closes any other pane in the app.

## When HQ Desktop is not running

The script stops with exit 3 and changes nothing. Ask with the picker whether
to open the monitor in a Terminal window, and on a yes run the same command
with `--where terminal`.

With the app closed the script has no list of panes to read, so it cannot tell
whether the monitor already runs somewhere. Ask the owner if you are not sure.
With the app open, `--where terminal` reuses a copy that already runs in a
pane, and with `--move` it refuses, because a pane cannot leave the app. If
the app is open but does not answer with its list of panes, the script stops
with exit 5 and opens no Terminal window, so that it cannot start a second
copy. Try again once the app answers.

The Terminal launcher is a small file under `~/.cache/create-monitor/` (or
under `XDG_CACHE_HOME` when that is set), one per monitor name. It starts the
monitor through the same wrapper, so the terminal check runs there too. If it
cannot be written, or something that is not a plain file sits at its path, the
script stops with exit 5 and opens nothing. A ready `.command` launcher with no
arguments is opened as it is, without the wrapper.

## A card, a page or a pin instead

A monitor is a terminal program, so it only runs in a pane or a Terminal
window. The same numbers can also show in a card on Home or a company's
Overview, on a page of their own, or in a rail pin. Use the
`desktop-surfaces` skill for those. A running monitor must not write a card's
`widget.json` on a timer; that skill says why and from which app version it
may.

## Not possible yet

- **Beside a page that is not open.** The script does not open pages, because
  that takes over what the owner is looking at. Ask them to open the page,
  then place the monitor.
- **Windows and Linux.** The script supports macOS only for now.
