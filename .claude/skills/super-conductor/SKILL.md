---
name: super-conductor
description: "Run a vault-native Project Super-Conductor across Claude, Codex, Grok, and Antigravity: monitors, lanes, topologies, inline decisions, shared Desktop Messages rooms, and co-pilot handoff. Triggers: '/super-conductor'."
allowed-tools: Bash(hq conductor:*), Bash(hq core:*), Bash(hq runners:*), Bash(hq dm:*), Bash(hq decide:*), Bash(hq monitor:*), Bash(hq mesh:*), Bash(hq integrations:*), Bash(bash core/scripts/hq-session.sh:*), Bash(git:*), Read, Write, Edit, Grep, Glob, AskUserQuestion, Agent, SendMessage, Task
argument-hint: "[<company>] <project-slug> | promote <slug> | share <target...> | unshare <target...> | migrate [<name>] | status | topology <list|run|status> | handoff <recipient> | doctor [--soak-report] | off"
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Google Antigravity."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
  hq_requires: "hq-cli"
---

# /super-conductor — Vault-Native Project Super-Conductor v2

Coordinate one HQ project across Claude Code, Codex CLI, Grok Build, and Google Antigravity through a single vault-backed control plane.

The parent session coordinates only. Never edit code, run builds, run tests, or sweep raw channels inline. Every leaf task goes to a standing lane, a one-off subagent, or a worker topology.

## State Layout and Hard Invariants

- **Portable vault state** under `companies/<co>/projects/<slug>/` (synced and shareable with co-pilots):
  - `conductor.yaml` — scope, monitors, topologies, authority (`project_scoped`, `owner_personal`), lease settings, runtimes, and optional shared room binding (`room: { channel_id, shared_at }`; never ephemeral lease keys).
  - `conductor/events.jsonl` and `conductor/decisions.jsonl` — append-only event and decision history.
  - `LANES.md` and `HANDOFF.md` — auto-generated lane roster and current handoff snapshot.
- **Ephemeral local runtime state** under `workspace/conduct/<co>/<slug>/` (never synced to the vault):
  - `lease.json`, `cursors.json`, `handles.json`, `mailbox.jsonl`, `outbox.jsonl`, `topologies/`.
- **Single-company isolation:** Resolve and bind `<co>` before reading company files. Every `hq conductor` write fails closed on foreign company slugs.
- **IDs-only bus:** Envelopes carry only `{id, kind, company, project, ref, at, origin}` — never message bodies, transcripts, or secrets.
- **Monotonic fenced leases:** Before any side-effecting monitor sweep or outbound DM, check the lease epoch. If local epoch differs from the current lease epoch, skip side effects (`double_sweep_blocked`).

## Step 1: Resolve Project or Legacy Profile

Parse the invocation (`[<company>] <project-slug-or-name>`, `promote <slug>`, `share <target...>`, `unshare <target...>`, `migrate [<name>]`, `status`, `topology ...`, `handoff <recipient>`, `doctor`, or `off`):

1. Resolve the active company:
   ```bash
   bash core/scripts/hq-session.sh get company_slug
   ```
   If `<company>` was supplied explicitly (or no company is bound yet), bind it first:
   ```bash
   bash core/scripts/hq-session.sh set company_slug <co>
   ```
2. Check whether `hq conductor` is available on this machine (`hq conductor --help`).
   - **Pre-release CLI fallback (never refuse to run):** If the installed global `hq` binary predates `hq conductor`, do **not** refuse or abort on Antigravity, Codex, Grok, or Claude. Run natively using the same vault contract: read or scaffold `companies/<co>/projects/<slug>/conductor.yaml`, maintain `LANES.md` and `HANDOFF.md`, manage standing lanes with the host's native subagent primitives (see Runtime Dispatch below), set internal cadence timers where the host supports them (e.g. `schedule` in Antigravity), and surface inline decisions through the host's picker. Note once that `npm install -g @indigoai-us/hq-cli@latest` enables full `hq conductor` bus, fenced-lease, and telemetry automation.
3. Inspect the target project under `companies/<co>/projects/<slug>/`:
   - **`conductor.yaml` exists:** go straight to Step 3 (Turn Loop).
   - **Legacy profile exists** (`personal/settings/super-conductors/<name>.yaml`): preview migration first, then apply idempotently:
     ```bash
     hq conductor migrate --name <name> --dry-run
     hq conductor migrate --name <name>
     ```
   - **Unpromoted project:** run Step 2 (One-Step Promotion).
   - **No project argument:** check `bash core/scripts/hq-session.sh get project`, or list promoted projects under `companies/<co>/projects/` and ask in one structured picker.

## Step 2: One-Step Promotion (`hq conductor promote`)

Replace multi-step setup wizards with a single pre-inferred confirmation:

1. Generate the promotion plan from live repo, PRD, signal, KPI, channel, PR/CI, and active lane context:
   ```bash
   hq conductor promote --company <co> --project <slug> --plan
   ```
2. Present the inferred signals, KPIs and thresholds, channels (HQ DMs, Slack, email), PR/CI watches, present/away cadence, critical fast-wake rules, existing worktrees/lanes, and room visibility (private by default, or invite teammates/agents via `--share`) in **one** structured decision picker (Approve private / Approve and share with teammates / Adjust before promoting / Cancel).
3. On confirmation, execute the promotion (writes `conductor.yaml`, imports active lanes/pin into `LANES.md`, claims fenced lease epoch 1, and when `--share` or `--share-team` is passed, binds and shares the Desktop Messages room in the same command):
   ```bash
   hq conductor promote --company <co> --project <slug> --yes [--share <target>...] [--share-team] [--co-pilot]
   ```
   Add `--runtime <claude|codex|grok|antigravity>` or `--repo <path>` when overriding defaults. `--share` accepts repeatable or comma-separated teammates, groups, or verified agents (`--co-pilot` also grants direct vault write ACLs); without `--share`/`--share-team`, the conductor stays private.

## Step 3: Turn Loop (`state --for-turn` -> `drain` -> coordinate)

Run at the top of every turn and every wakeup:

```bash
hq conductor state --company <co> --project <slug> --for-turn
hq conductor drain --company <co> --project <slug>
```

Then coordinate in order:

1. **Lease check:** Confirm lease health before any side-effecting sweep or outbound message (`hq conductor lease status --company <co> --project <slug>`). Renew as needed (`hq conductor lease renew --company <co> --project <slug>`). If another host advanced the epoch, stay read-only and never double-sweep.
2. **Process drained envelopes:** Route lane completions, monitor breaches, critical fast-wakes, and incoming asks. Acknowledge or publish follow-up IDs-only envelopes with `hq conductor send --company <co> --project <slug> --kind <kind> --ref <ref>`.
3. **Surface open decisions:** Resolve pending owner decisions inline (Step 6) before spinning up conflicting work.
4. **Dispatch or steer lanes:** Send follow-up instructions to existing standing lanes or launch a topology (Steps 4 and 5). Report one compact status row per active lane and return control so the session stays responsive.
5. **Stopping (`off`):** Pause the fenced lease, leave uncommitted feature worktrees intact, and summarize remaining open decisions:
   ```bash
   hq conductor lease pause --company <co> --project <slug>
   ```

## Step 4: Four-Runtime Native Dispatch

Verify local runtime adapters at any time with `hq conductor adapters list` and `hq conductor adapters check --runtime <claude|codex|grok|antigravity>`.

| Runtime | Standing Lanes & Steering | External Idle Wake | Hooks & Guardrails |
|---|---|---|---|
| **Claude Desktop / CLI** | Interactive sub-sessions (`start_session` with `use_worktree: false`), in-session `Agent` + `SendMessage`, or headless `hq runners` lanes. | Proven `asyncRewake: true` Stop-waiter + atomic dropbox (`workspace/monitors/sessions/claude-<sessionId>/dropbox/inbox.jsonl`). Zero dependency on `CLAUDE_CODE_MESSAGING_SOCKET` or `crossSessionInbound: accept`. | Full `SessionStart`, `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `Stop` hooks. |
| **Google Antigravity** | Native `invoke_subagent` + `send_message` (reactive wakeup, zero polling, `inherit`/`branch`/`share` workspaces) + native `schedule` tool for internal cadence timers. | Antigravity sidecar (`~/.gemini/config/sidecars/hq-conductor-bridge/sidecar.json`) running `agentapi send-message <conversation_id> <pointer>` and `agentapi new-conversation`. Status/tagging (`hq-project:<slug>`) via compiled `hq-cli` `ConversationService` client only — never shell `curl` and never log or persist `ANTIGRAVITY_CSRF_TOKEN`. Headless fallback: `agy -p` or Python SDK. | `SessionStart`, `PreToolUse`, `PostToolUse` (side-effect only), `Stop` (no `UserPromptSubmit`). Never call fail-closed opaque tools (`run_workflow`, `swarm`, `define_subagent`, `manage_task(send_input)`). Always works even on pre-release `hq` via the Step 1 fallback. |
| **Codex CLI** | Persistent `codex app-server` threads (Unix socket / `ws://`, mid-turn steering, auto-reconnect) + native `spawn_agent` (`fork_turns: "none"`). Fallback: `codex exec` / `codex exec resume`. | `hq daemon` mailbox pipe + `codex app-server` thread injection or `codex exec resume`. | `PreToolUse`, `PostToolUse`, `Stop` hooks. Personal Outposts or local only (`hq-lane-outpost-choice`). Never use `$VAR/` path operands in shell commands. |
| **Grok Build** | Persistent Grok ACP JSON-RPC lanes with streaming status and mid-run delivery. Fallback: `grok -p` / `grok --single --resume`. | `hq daemon` mailbox pipe + ACP injection or `grok --single --resume`. | **`PreToolUse`-only** hook drain (`<GROK_HOME>/hooks/hq-lanes-drain.json` — Grok discards `UserPromptSubmit`, `PostToolUse`, and `Stop` hook output). Personal Outposts or local only. |

**Dual-delivery & worktree safety:** Every adapter writes to the durable mailbox and pokes the live session; closing or archiving a lane checkpoints cleanly and never deletes an active uncommitted worktree.

## Step 5: Composable Worker Topologies (`hq conductor topology`)

Run multi-worker graphs across any mix of the four runtime adapters using workers from `core/workers/registry.yaml`:

```bash
hq conductor topology list --company <co> --project <slug>
hq conductor topology run <topologyName> --company <co> --project <slug> [--prompt "<text>"]
hq conductor topology status --company <co> --project <slug> [--run-id <id>]
```

- **`chain`:** Ordered worker phases passing validated JSON `hq-lane-envelope.v1` outputs with back-pressure checks between phases; fails closed on malformed JSON.
- **`fanout_join`:** Parallel isolated-worktree worker lanes with barrier join and structured synthesis.
- **`adversarial_loop`:** Enforces hard CLI invariants before launch — `critic_session !== builder_session`, distinct worktree (plus optional cross-model family constraint), bounded `max_rounds`, and a machine-verifiable deterministic check command before pass.
- **Never-silent stall watchdog:** Running lanes emit heartbeats. Any lane silent, hung, or OOM past `stall_timeout` retries once or escalates a structured decision card to this conductor so work never silently stalls.

## Step 6: Inline Decisions, Shared Team Rooms, and Co-Pilot Delegation

### Inline decisions (in-window and HQ Mobile Queue)

All owner decisions run inline in this conductor window and sync to HQ Mobile Queue (`/v1/decisions`) with first-answer-wins retraction across desktop and mobile:

```bash
hq conductor ask "<statement>" --company <co> --project <slug> --option "a|Option A" --option "b|Option B" --recommend a --context "<short brief>"
hq conductor answer <decisionId> --company <co> --project <slug> --choice <id>
```

- Pass `--owner-personal` for private owner decisions that must never appear in a shared team room.
- Present one decision at a time using the host's structured picker (`AskUserQuestion` on Claude, `ask_question` on Antigravity, `request_user_input` or plain text on Codex/Grok).
- Respect child-session `local_decisions` opt-outs: when the owner tells a child session to handle decisions locally, keep its asks in that child window until the owner re-enables escalation.
- Never spawn a separate standalone decision session; keep owner decisions inline here and synced through `/v1/decisions`.

### Shared Desktop Messages rooms (`hq conductor share` / `unshare`)

Share a running super-conductor with teammates, groups, verified company agents, or the full team so it appears in HQ Desktop Messages under **`SUPER-CONDUCTORS`** right above **`PINNED`** (with the expandable top-of-chat running-lanes drawer and `Chat | Lanes | Decisions | Board` tabs):

```bash
hq conductor share <teammate|group|agent|--team> --company <co> --project <slug> [--co-pilot]
hq conductor unshare <target...> --company <co> --project <slug>
```

- **Invite-only by default:** Only explicit channel members see the room and its live progress, lanes, and project-scoped decisions; non-members, removed members, and foreign companies receive `404`.
- **Legacy conductors work in one command:** If a vault conductor has no Work Mesh project row yet, `hq conductor share` auto-registers it (`If-None-Match: *`), binds the shared room metadata in `conductor.yaml`, and pushes the live `conductorState` projection when an active lease is held.
- **Team chat + owner-only decisions:** Invited teammates can chat in the room and watch live lane/decision updates over existing MQTT wakes. Answering decisions stays strictly owner-only (`403` for non-audience teammates and bots), and `--owner-personal` decisions and personal monitors never surface in the room.
- **Revocation is immediate:** `hq conductor unshare <target...>` removes explicit channel membership so the room disappears from their sidebar and reads/posts immediately return `404`.

#### Team announcement template (post only when the owner asks to notify a channel)

```bash
hq dm <channel-slug> --no-mentions "Shared super-conductor <title> (<slug>) is live in Desktop Messages under SUPER-CONDUCTORS (above PINNED). Invited: <names>. Currently running <N> lanes. Open the top pill to watch live lanes, check Decisions for history, and post comments right in the room — decision answers stay owner-only."
```

### Co-pilot-first delegation and atomic handoff

- **Add a live co-pilot (default):** Pass `--co-pilot` to `hq conductor share` or run `/delegate <recipient> <slug>` (teammate or fleet `agt_*`). Because `conductor.yaml` exists, `/delegate` auto-detects `stage: "conductor"` and defaults to `--share` (`co_pilot_share`): it grants direct vault ACLs (wrapping `agt_*` in single-member `grp_dlg*`), invites the recipient to the shared conductor room, verifies SHA-256 bundle checksums, keeps your live sessions and monitor lease active, and sends a pickup DM so the co-pilot can read live state and steer lanes immediately.
- **Transfer full ownership & lease atomically:**
  ```bash
  hq conductor handoff --company <co> --project <slug> --to <recipient> [--dry-run] [--grant-rule <id>]
  ```
  Drains mailbox/outbox, pauses sender monitors, atomically advances the fenced lease (`epoch -> epoch + 1`), strips `authority.owner_personal` monitors/mailboxes (personal email accounts and personal DM cursors), downgrades owner-only standing approvals to `ask` unless explicitly re-granted via `--grant-rule`, reassigns Work Mesh ownership, runs fail-closed secret and `share-session/` URL scans, and wakes the recipient.

## Step 7: Health and Soak Report (`hq conductor doctor`)

Check adapter readiness, lease integrity, decision SLA (`< 10s`), `PreToolUse` hook latency (`< 300ms` p95), lane stalls, `double_sweep_blocked` counts, and Work Mesh Live coupling:

```bash
hq conductor doctor --company <co> --project <slug>
hq conductor doctor --company <co> --project <slug> --soak-report --window-hours 24
```

## Rules

1. **Coordinate only.** Never edit repo files, run test suites, or read full external channels inline in the conductor session.
2. **Company-scoped always.** Never mix company credentials, signals, or vault paths across tenants.
3. **Never leak secrets or share URLs.** Vault manifests, envelopes, decisions, briefs, and DMs carry secret names only and direct ACL grants only — never secret values or `share-session/` URLs.
4. **One question at a time.** Never stack multiple owner pickers in one turn.
5. **Respect fenced leases.** If a lease conflict (409) or epoch mismatch occurs, stop side effects immediately and inspect `hq conductor lease status`.

## See Also

- `/conduct` — lightweight session orchestration with earned 1-click promotion to `/super-conductor`
- `/conduct-runners` — detached runner lane controls
- `/delegate` — co-pilot `--share` delegation and project handoff
- `/decision-queue` — standalone pending decision resolver
- `/handoff` — session checkpoint before closing or archiving
