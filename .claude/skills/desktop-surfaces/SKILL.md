---
name: desktop-surfaces
description: "Put something in HQ Desktop: a live side panel, a Home or Overview card, a page of its own, or a rail pin. Picks the right one and places it."
allowed-tools: Bash(bash .claude/skills/create-monitor/scripts/place-monitor.sh:*), Bash(bash .claude/skills/desktop-surfaces/scripts/desktop-tools.sh:*), Read, Write, Edit
compatibility: "Needs HQ Desktop on macOS, the build that has pages and boards. Elsewhere the scripts stop with a clear message. Works across Claude Code, Codex CLI, Grok Build, and Antigravity."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
---

# Put something in HQ Desktop

HQ Desktop has four places a session can fill. This skill picks one, makes it
and checks it. Run every command yourself. Never ask the owner to type one.

## 1. Pick the place

| The owner wants | Make | Section |
|---|---|---|
| To watch something live beside a chat or a page | a side panel (a terminal program) | 3 |
| A few numbers, a list or a chart on Home or a company's Overview | a card | 4 |
| Something to open, read and act on | a page | 5 |
| One number, one checklist or one shortcut always in view | a rail pin | 6 |

Take the smallest one that does the job. When the owner named the place, do
not ask. When two fit equally, ask once with the picker (`AskUserQuestion`,
`request_user_input` or `ask_question`), the smaller one first.

One source can feed several places. Do not collect the same numbers twice, and
read section 4 before a side panel writes the data file of a card.

## 2. Find the app's guides and tools

```bash
bash .claude/skills/desktop-surfaces/scripts/desktop-tools.sh where
```

It prints where the installed app keeps its guides, its templates and its
tools, and which tools this version has. Read the guide it prints for the
place you picked before you write a file. The guides belong to the installed
version, so they win over this skill when the two differ.

The guides write commands as `node hq/scripts/<tool>.mjs ...`. Run them as:

```bash
bash .claude/skills/desktop-surfaces/scripts/desktop-tools.sh run <tool> ...
```

`<tool>` is the name without `.mjs`, for example `rail-ctl`. A tool this
version does not have stops with exit 4 and says so.

## 3. A side panel

Use the `create-monitor` skill. It places a terminal program beside this chat,
under it, beside Home or a project, on the Mosaic, in a tab or floating, and
keeps one copy of it. When there is no monitor yet, build one with
`tui-monitor` first.

## 4. A card

**Simple card.** A number, a list, a checklist, a table, a few lines or a
short text needs no files. Offer it with `run rail-ctl offer <kind> --card`,
and the owner accepts it in the app. `RAIL.md` has the kinds.

**Drawn card.** For tabs, charts or a layout of its own:

1. Copy the card template (`where` prints its folder) to
   `personal/surfaces/<id>/` for the owner, or to
   `companies/<company>/surfaces/<id>/` for everyone in the company.
2. Set `id` in `plugin.toml` to the folder's name. Change `card.luau` and
   `card.css`.
3. Keep what changes in `widget.json`. The card picks up a new version by
   itself, and it needs no new approval. For a card in `personal/surfaces/`,
   write that file once per request and never on a timer. In app versions up
   to 0.1.0-beta.10, each write there reloads every page and can move the
   owner to Home. A later version fixes this; until the owner has it, tell
   them that the card shows the numbers of its last update.
4. Put it on a board. First run `run desktop-home list`. When the board you
   want is not in that list, nobody has saved it yet, and adding to it would
   replace its starting cards with yours alone. Then, and when `where` says
   the tool is missing, tell the owner to open that board, choose Add a card,
   then Made by your agents. Never edit `boards.json` by hand. Otherwise run
   `run desktop-home add --source widget --surface <id> --w 2 --h 1` and add:
   - nothing more for a personal card on Home;
   - `--company <company>` for a company's card on Home;
   - `--company <company> --scope <company>` for a company's card on that
     company's Overview.

A personal card shows up by itself. A company card is a program other people
run, so each of them has to choose Review & enable first. Say that when you
make one.

`widget.json` in a company folder is read by everyone in that company.
`personal/surfaces/` is the owner's alone: it syncs to their personal vault
and their other computers. Put customer names and private figures only where
the readers may see them.

## 5. A page

Copy the page template to the same two folders. `GUIDE.md` has the files, the
approval and the check. The page's address is `hq://surface/<id>`. A card or a
pin can link to it.

## 6. A rail pin

`run rail-ctl offer <kind> ...` offers a number, a checklist, a room, a
company, a bot, a page or a web link. The owner decides in the app, and
Pinned holds eight. Keep the id it prints: `update` changes the pin and `end`
finishes it. Offer one at a time, and do not offer again what they refused.

A pin cannot run a command or open a file. To pin something of your own, make
the page first, then offer its `hq://surface/<id>` address.

## 7. Check it, then say where it is

- Side panel: `place-monitor.sh --check <pane id>`.
- Card: `run desktop-home list` shows it on the board. Look at it in light and
  dark, and at its smallest and largest size, when you can see the app.
- Pin: `run rail-ctl list` says whether it is waiting, kept or refused.
- Page: open its address, or ask the owner to, and read what it says.

Show real data only. A number you could not read is left out, never shown as
zero. Say when the data was last read if it can go stale.

Tell the owner in one line what you made and where it is. When you could not
see it on their screen, say that too.
