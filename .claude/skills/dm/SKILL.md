---
name: dm
description: Send or read HQ Sync direct messages — inbox, 1:1 threads, channel history; also prompts, details, or scheduled notes to teammates.
allowed-tools: Bash(hq:*), Read, Glob, Grep
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity. Requires hq CLI."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
  hq_requires: "hq-cli"
---

# /dm — Send or read an HQ direct message

Send a person-to-person notification through HQ, **or read** DMs from the CLI.
On send, the recipient gets it as a macOS notification in their HQ Desktop App;
if you attach agent context they get a one-click **Copy prompt** action, and if
you attach details they get an **Open details** window. You can DM yourself
(note-to-self / reminders).

`hq dm` is **send and read**. The HQ Desktop App still surfaces live
notifications; the CLI can also list your inbox, open a 1:1 thread, and show
channel / group history. You can only DM someone you share an active company
with.

## Usage

### Send

```
hq dm <recipient> <message> [options]
```

- `<recipient>` — one of:
  - a teammate's **email** (e.g. `stefan@example.com`),
  - a **personUid** (`prs_…`) or **agentUid** (`agt_…`),
  - a bare **name** or **team alias** (e.g. `stefan`, `Stefan Walsh`, `gtm`) —
    resolved with `hq who` before sending (see step 2 below),
  - a **comma-separated list** of any of the above — this opens a **group DM**
    (every token is resolved independently). Your own email = a note-to-self, or
  - a **named channel** — bare (`vyg-dev`), hash form (`#vyg-dev`), or
    `--channel <name>` (see `hq channels`).
- `<message>` — the notification body (the headline the recipient sees). Required.

Options (1:1 DMs only — not channels/groups):

| Option | Effect |
|---|---|
| `--prompt <text>` / `--prompt-file <path>` | Agent-context prompt the recipient can one-click copy into their own agent session. Only when present does the banner show **Copy prompt**. |
| `--details <text>` / `--details-file <path>` | Longer text shown in the recipient's **Open details** window. |
| `--at <iso>` | Schedule delivery at an ISO8601 time (store-and-forward — arrives even if you're offline at that time). |
| `--in <duration>` | Schedule after a relative delay: `30s`, `10m`, `2h`, `1d`. |

Audience (every send: 1:1, group, channel):

| Option | Effect |
|---|---|
| *(none)* | From a person login: `audience: human` for every recipient. From a bot or agent identity: `human` to a person, `agent` to an agent, group or channel. |
| `--audience human` (alias `--for-human`) | The message is for a person. It shows in their conversation, with a small CLI chip. |
| `--audience agent` or `both` | Bots and agents only. From a person login the CLI refuses it, and the server answers 403 `person_cannot_send_agent_message`. |

People never send agent-tagged messages. A session running under a person's
login sends human messages, including handoffs with `--prompt`. Only a bot or
agent identity tags machine status as `agent`.

### Read

DMs can be **read from the CLI** (hq-cli ≥ 5.70). Prefer these when the user
asks to check messages, open a thread, list unread, or pull channel history —
do **not** tell them DMs are receive-only in the desktop app.

```
hq dm inbox [options]
hq dm thread|read <person> [options]
hq dm channel|history <target> [options]
```

| Command | Effect |
|---|---|
| `hq dm inbox` | List recent **incoming** DMs. |
| `hq dm thread <person>` (alias `read`) | Show the two-way 1:1 conversation with a person (email, `prs_…`, or `agt_…`). Oldest-first; marks their messages read unless `--no-ack`. |
| `hq dm channel <target>` (alias `history`) | Show recent messages in a named channel or group DM — by name, `#name`, or a channel id from `hq channels`. |

Read options:

| Option | Where | Effect |
|---|---|---|
| `--limit <n>` | all | Max messages to fetch (server-capped). |
| `--unread` | `inbox` | Show only unread messages. |
| `--mark-read` | `inbox`, `channel` | Mark fetched inbox messages read / advance the channel read marker. |
| `--no-ack` | `thread` | Do **not** mark incoming messages as read. |
| `--json` | all | Raw JSON instead of the list / transcript. |

Examples:

```bash
# Unread inbox
hq dm inbox --unread

# Mark the page read after listing
hq dm inbox --mark-read

# 1:1 thread (alias: hq dm read …)
hq dm thread stefan@example.com
hq dm read prs_abc123 --no-ack --limit 50

# Channel / group history (alias: hq dm history …)
hq dm channel vyg-dev
hq dm history "#launch" --mark-read
hq dm channel chn_…          # unnamed group DM — id from `hq channels`

# Machine-readable
hq dm inbox --json
hq dm thread stefan@example.com --json
```

For a bare name on `thread`/`read`, resolve it with `hq who <name>` first (same
rules as send). The read path only accepts email / personUid / agentUid.

## Steps (send)

1. **Resolve intent.** From the user's request, pull the recipient(s), the
   message body, and any agent prompt / details / schedule. If the user said
   "send my agent context" or "so their agent can act," put that in `--prompt`.
   If they want a longer writeup, use `--details`. If they want to **read**
   messages instead, skip to the Read commands above.

2. **Resolve recipients with one `hq who` call — never search.** Do not read
   manifests, policies, or qmd to guess an email or a channel slug. One command
   resolves every name and team in the request (hq-cli with `hq who`):

   ```bash
   hq who "Jacob and the GTM team"          # session company
   hq who caitlin marketing --company <slug>
   hq who "Jacob and the GTM team" --json   # machine-readable
   ```

   It matches first names, nicknames, email names and full names against live
   company membership, prefers the account a local people record names when a
   person has two logins, ranks people above bots, and resolves team aliases
   from `companies/<co>/settings/dm-directory.yaml` (for example `gtm`,
   `marketing`, `liveops`, `dev`) to a `#channel` or a group DM list. Answers
   are cached for 10 minutes, so repeat lookups are instant. Read each line:

   - **`Name  ->  <recipient>`** → use that recipient verbatim (an email, a
     `#channel`, or a comma-separated group list).
   - **`ambiguous, pick one`** → STOP. Present the listed candidates as one
     structured-picker question (`AskUserQuestion` / Codex
     `request_user_input`), then use the chosen email.
   - **`no match`** → STOP. Say plainly no one by that name was found in the
     company and ask for the exact email. Do not send a guess.

   An email, `prs_…` or `agt_…` token needs no lookup. `hq dm <first-name>`
   and `hq dm <team-alias>` also resolve through the same matcher and refuse
   with the candidate list when a name is ambiguous; add `--dry-run` to see
   where a message would go without sending it. A team that a session should
   be able to name goes in the company's `dm-directory.yaml`, not in a policy.

   **People registry.** Resolve with `hq who`. When it refuses, show the
   candidates from the `hq who` output and ask the user. Never pick. When
   `companies/<co>/people/registry.yaml` is present, read it for names,
   nicknames, and handles. Do not send to an address you found only in that
   file. Never guess a recipient from ontology person entities. Never DM a uid
   listed in `otherAccounts`. The registry is generated. Do not hand-edit it.
   Spec: `core/knowledge/public/hq-core/people-registry.md`.

   After this step you hold confirmed recipients: one for a 1:1 DM, a group
   list, or a channel.

3. **Humanize, then send.** Before sending, run the channel-aware humanize pass
   on the message body (and any `--prompt` / `--details` text) per
   `core/knowledge/public/hq-core/humanize-before-send.md` — channel `dm`,
   default intensity `light`: strip the obvious AI tells but keep the message
   terse and conversational. Never rewrite recipients, scheduling flags, or
   anything that is not prose. Then run a single `hq dm` invocation with the
   resolved recipient(s). For a group DM, join the resolved tokens back into one
   comma-separated recipient string (a group needs at least 2 other people).
   Examples:

   ```bash
   # Plain DM (email — fast path, unchanged)
   hq dm stefan@example.com "Heads up — prod deploy going out at 3pm"

   # By name or team alias, after `hq who` confirmed it
   hq dm stefan "Heads up — prod deploy going out at 3pm"
   hq dm gtm "Launch copy is ready for review"

   # Group DM — comma-separated recipients (each token resolved independently)
   hq dm "stefan@example.com,corey,prs_abc123" "Sync on the launch at 4?"

   # With agent context (recipient gets a Copy-prompt action)
   hq dm stefan@example.com "Can your agent take this over?" \
     --prompt "You are Stefan's agent. Pick up the acme-web deploy: merge #178, run the deploy script, verify routes."

   # With a details pane
   hq dm stefan@example.com "Review notes attached" --details-file /tmp/notes.md

   # Scheduled
   hq dm me@example.com "Stand-up in 10" --in 10m
   hq dm corey@example.com "EOD wrap-up reminder" --at 2026-05-29T17:00:00Z
   ```

   For multi-line or special-character prompts/details, prefer `--prompt-file` /
   `--details-file` (write the text to a mktemp file first) over inline quoting.

4. **Report.** Print the command's result — `DM sent to <recipient> (eventId …)`
   or `Scheduled DM … for <time>`. When you resolved a name, mention who it
   resolved to (e.g. "sent to Stefan Walsh <stefan@example.com>") so the user can
   confirm it reached the right person. On `Recipient not found or not reachable`,
   tell the user they can only DM someone they share an active company with
   (and to double-check the email / personUid).

## Notes

- Name resolution is **read-only and single-company** — `hq who` matches
  against one company's live membership and its
  `companies/<co>/settings/dm-directory.yaml` (the session company, or
  `--company <slug>` when you belong to more than one), never mutates anything,
  and never looks across companies (tenancy-safe). If no one matches, pass the
  exact email/personUid; the name lookup is a confirm layer over the same
  `hq dm`.
- Requires a signed-in HQ session (`/hq-login`). The CLI resolves the caller
  identity from the Cognito token — a sent DM is always **from** the signed-in
  user; read commands show **your** inbox / threads.
- **Read is first-class in the CLI** (`inbox`, `thread`/`read`,
  `channel`/`history`). The Desktop App still delivers live notifications; use
  the CLI when the agent or user needs to inspect messages without the app UI.
- Scheduled DMs are promoted to live notifications within ~60s of their time
  on the recipient's next inbox poll.
- Never paste secrets into a DM body/prompt/details — DMs are stored server-side.
- From a person login every send is `audience: human`. A bot or agent identity
  defaults to `agent` for agent, group and channel recipients; when a person must
  read its message it passes `--audience human`, or the desktop app hides the
  message in a fold.

## See also

- `/hq-share` — share a vault path in your message
- `/delegate` — a DM alone doesn't transfer work; use this to hand a whole project over (access, branch, secrets, ownership, and the pickup prompt in one flow)
- `/signals` — see action items and commitments
- `hq channels` — list named channels / group DM ids for `hq dm channel`
