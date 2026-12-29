---
name: new-agent
description: "Provision or repair a hosted HQ agent end to end, from identity to a verified capability probe. Routes local and external bots to their own flows."
allowed-tools: Bash, Read, Write, AskUserQuestion
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity. Requires hq CLI."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
  hq_requires: "hq-cli"
---

# /new-agent — Provision a Fleet Agent

## First: which kind of agent?

Ask where the agent should run before anything paid happens. Reference:
`core/knowledge/public/hq-core/agents-and-bots.md`.

| The user wants | Route |
|---|---|
| A bot on their own computer, using their own Claude/Codex/Grok login | Local bot: `hq bot create <name>` (personal, acts as them) or `hq bot create <name> --kind company --company <slug>`. No hosted box. Stop here; this skill's layers do not apply |
| An agent they already run elsewhere (Grok Bot, grokbot, OpenClaw, Hermes, Muse, any MCP-capable agent) | Connect it over MCP: add the HQ connector `https://hq-mcp.hq.computer/mcp` (name `hq`) to that agent as a remote MCP server and sign in to HQ when it asks; `hq_whoami` from the agent confirms it. No enrollment code, no `hq agent enroll`, nothing installed on its host: code enrollment was retired 2026-10-31. Per-app steps: `core/knowledge/public/hq-core/external-agents-mcp.md`. No per-agent charge. Stop here; this skill's layers do not apply |
| Their own Claude/ChatGPT/Claude Code/Codex/Grok reading HQ | The same HQ connector. Console Integrations → Connect for someone → A person shows the steps per app. Not an agent identity |
| An always-on company agent hosted by HQ | This skill (create mode) |
| An existing agent that is blocked on access | This skill (repair mode) |

Take an agent from "exists somewhere" to "fully capable for a defined job" in
one flow. The failure mode this skill kills: an agent is invited to a company,
everyone assumes it can work, and days later it posts "I'm blocked on access,
not analysis" because nobody mounted its credentials, joined its vault, or
registered its MCPs.

**Provisioning is not done when grants are issued. It is done when the agent
confirms, from its own runtime, that every capability mounts.**

> **Billing gate (paid resource).** A hosted agent is a recurring charge on
> the company's payer. The price depends on the size: on the usage card
> `small` \$100, `medium` \$200, `large` \$400 or `xlarge` \$800 a month, plus
> \$0.05 per agent run; legacy plans use `basic`, `power` and `dev`. See
> `core/knowledge/public/hq-core/plans-and-pricing.md`, but always quote the
> number the CLI prints, not a remembered one. Get the operator's explicit
> approval of that charge and never provision silently. `hq agents provision`
> enforces this: without `--yes` it prints the quote and stops. If the plan
> does not allow another agent, the server answers `AGENT_PLAN_LIMIT` and the
> CLI prints a checkout URL and **exits with status 3** (payment required,
> distinct from an ordinary failure; it never opens a browser under `--json`
> or without a TTY). If billing itself is blocked (402), it prints a payment
> link and exits 1. Hand either link to whoever owns billing, wait until it is
> completed, then re-run. Do not try to work around the gate. This applies
> only to **create mode** — repairing an existing agent's access grants
> nothing paid and needs no approval.

**Usage:**
```
/new-agent                      # interview from scratch
/new-agent {agent-name}         # provision or repair a specific agent
/new-agent {agent-name} {co}    # skip company resolution
```

## Mental Model

An agent needs five layers, granted in order. A miss at any layer makes every
layer above it silently useless:

| Layer | What it is | Granted by | Verified by |
|---|---|---|---|
| 1. Identity | Cognito principal + agent email (`agt-<ulid>@agents.{your-domain}.ai`) | `hq agents provision` (paid — billing-gated) / `hq members invite` | `hq whoami` on the agent runtime |
| 2. Membership | Row in the company's member list | `hq members invite` + `/accept` on the agent runtime | `hq members list --company {co}` |
| 3. Company vault | Company directory synced into the agent's HQ | company is cloud-backed (`/designate-team`); the files then arrive on the agent runtime by themselves | agent sees `companies/{co}/` locally |
| 4. Secrets & files | Read grants on vault secrets + file ACLs | `hq secrets share`, `hq files` | `hq secrets list --company {co}` on the agent runtime |
| 5. Runtime config | MCP servers, Slack tokens, model creds registered in the agent's own `.mcp.json`/settings | paste-ready bootstrap block (this skill generates it) | agent runs its probe checklist |

Layers 1–2 and 4 are grantable from the operator's HQ. Layers 3 and 5 require
action **on the agent's runtime** — this skill cannot do them remotely; it
produces the exact bootstrap block and verifies via probe instead.

## Process

### 1. Resolve agent + company

- If an agent name was given, look it up: `hq members list --company {co}` for
  each candidate company (or the given one). Agent members have `agt_`-prefixed
  ids in the EMAIL column.
- If the agent exists → **repair mode**: diff what it has against what it
  needs, grant only the gaps.
- If not → **create mode**: provision the paid agent box through the billing
  gate — `hq agents provision {name} --company {co} [--model <model>] [--size small|medium|large|xlarge]` (legacy `basic|power|dev` is still accepted).
  Every new managed agent is an agents-v2 box with a Codex or Grok brain
  (pick the model from `hq agents models`, or omit `--model` for the
  default). Claude is not a cloud bot brain: never pick a Claude model, and
  never ask the person to activate, enable, or sign in to Claude for a cloud
  bot. Someone who wants a bot on their own Claude login gets a local bot
  (`hq bot create`) instead. Omit `--provider`: with `--model` the CLI sends
  `agents-v2`, and with neither the server defaults to `agents-v2`. The CLI
  still accepts `--provider codex|grok` for script compatibility, but the
  server rejects them for new agents with `LEGACY_MANAGED_PROVIDER_RETIRED`.
  See §Agents v2 branch for the setup steps and the human gates.
  The command prints the quote and requires `--yes`; approve it with the
  operator first. Exit status 3 means payment is required: pass on the
  checkout URL it printed (see the billing gate above). (If an agent email
  was already issued out-of-band, you can invite it directly with
  `hq members invite` instead.)
- Company must resolve to a slug in `companies/manifest.yaml` **and** be
  cloud-backed (`cloud_uid` present). If it is not cloud-backed, stop and route
  to `/designate-team` first. Without a cloud entity, there is no company vault
  for the agent to sync.

### 2. Interview — define the job before the grants

Ask (batched, one AskUserQuestion call, skip anything already known):

1. **Job**: what must this agent do/report, where (Slack channel, DM, dashboard),
   and on what cadence?
2. **Data sources**: which systems does the job require? (databases, Stripe,
   Shopify, ad platforms, card/expense feeds, internal MCPs…)
3. **Facts the agent cannot derive**: targets, budgets, rate tables, plan
   numbers. These are *briefing content*, not credentials — they go in the
   mission brief (Step 6), never in chat replies the agent may not see.
4. **Runtime**: where does the agent run (HQ cloud fleet, a teammate's machine,
   a server)? Determines who executes the bootstrap block.

### 3. Derive the capability manifest

Map the job to concrete grants. For each data source, prefer what already
exists in the company vault (`hq secrets list --company {co}`) over minting new
credentials. Build a table:

```
| Capability             | Vault key / path                | Status  |
|------------------------|---------------------------------|---------|
| Prod read-only DB      | DATABASE_RO_URL                 | grant   |
| Stripe (read)          | STRIPE_API_KEY (rk_)            | grant   |
| Rate tables            | companies/{co}/knowledge/...    | vault   |
| Monthly revenue target | (mission brief)                 | brief   |
| Accounting system      | (not in vault)                  | blocked |
```

Rules while building the manifest:

- **Read-only by default.** Reporting agents get `--permission read`, never
  write/admin, unless the job explicitly requires mutation.
- **Verify payment-key scope before sharing.** Check a Stripe key's prefix
  without exposing it:
  `hq secrets exec --company {co} --only KEY -- sh -c 'printf %s "$KEY" | cut -c1-3'`
  — `rk_` is restricted, `sk_` is a full secret key. Never hand an `sk_` key to
  a read-only agent without flagging it to the user first.
- **Missing sources are "blocked", not silently dropped.** Anything the job
  needs that the vault lacks goes in the final report with an owner.

### 4. Grant layers 1–2 and 4

**Membership** (if not already a member):
```bash
hq members invite <agent-email> --company {slug} --role member --no-send-email
```
Surface any claim link per `core/policies/hq-secure-link-render-as-markdown.md`
— markdown inline link only, token never in the visible label.

**Secrets** — share each manifest key:
```bash
hq secrets share KEY --company {slug} \
  --with agt-<ulid-lowercase>@agents.{your-domain}.ai --permission read
```

Hard-won syntax rules (each of these failed in the field):
- The principal is the **agent email form** `agt-<ulid-lowercase>@agents.{your-domain}.ai`.
  The raw `agt_<ULID>` shown in `hq members list` is rejected with
  "Invalid principal".
- `--permission` is required (`read` | `write` | `admin`).
- `hq secrets share` needs the FULL key path (`SHOPIFY/CLIENT_ID`, not `SHOPIFY`).
- Idempotent: re-sharing an already-shared key is safe; repair mode just re-runs
  the loop.

**File ACLs** — for knowledge paths the agent needs (rate tables, policies,
benchmarks), grant via `/hq-files` (or `hq files`) rather than pasting content
into chat.

### 5. Generate the runtime bootstrap block

Layers 3 and 5 happen on the agent's runtime. Emit one copy-paste block,
addressed to whoever operates that runtime (often the agent itself via DM):

```bash
# --- HQ agent bootstrap: {agent} @ {co} ---
hq login                      # or hq whoami --json if already authenticated
# /accept <token>             # only if membership is still pending
ls companies/{co}/            # company files arrive by themselves; if missing after a few minutes, run /hq-sync
hq secrets list --company {co}   # must show the granted keys
# Mount secrets per-invocation — never export or paste values:
#   hq secrets exec --company {co} --only KEY1,KEY2 -- <command>
```

If the job needs MCP servers, append a config template that sources
credentials through `hq secrets exec` / `hq run` wrappers. **Never inline a
secret value in an MCP config block.** Respect
`core/policies/hq-shared-user-global-config-safe-write-core.md` when the block
edits shared user-global config files.

### 6. Write the mission brief

Create `companies/{co}/knowledge/agents/{agent-name}-brief.md`. HQ uploads it by
itself. Check that it is in the vault before you tell the agent about it:

```bash
hq files browse companies/{co}/knowledge/agents/ --company {co}
```

If it is not listed after a few minutes, run `/hq-sync` and check once more. Still
not there: tell the operator, and do not point the agent at it yet.

> Path matters: keep the brief under `knowledge/`. A file in a folder HQ does not
> know, like `companies/{co}/agents/`, may never reach the vault.

The brief contains:

- Role, reporting cadence, and destination (channel/DM).
- The facts from Step 2.3 (targets, rate tables, budgets) — or, when a fact is
  genuinely unset, an explicit instruction ("no July target is set; propose one
  from June actuals and get owner approval").
- Data-source rules: link the company's hard policies (e.g. which DB is the
  source of truth, which MCP metrics to distrust, replica batching rules).
- What is intentionally NOT granted and why (e.g. "QuickBooks excluded — live
  QBO stays a human-side monthly reconciliation").

The brief reaches the agent by itself with the company's other files. It is the
durable answer to "what am I supposed to do and with what," beyond chat history.

### 7. Verification probe — the done gate

DM the agent (via `hq dm` or its Slack channel) the bootstrap block plus a
probe checklist:

1. `hq whoami` → correct identity
2. Confirm `companies/{co}/` is present (run `/hq-sync` first if it is not)
3. `hq secrets list --company {co}` → every granted key visible
4. One end-to-end read per data source (e.g. `SELECT 1` through the RO URL, a
   Stripe balance read) via `hq secrets exec`
5. Read back the mission brief

**Do not report the agent as provisioned until it confirms the probe.** Grants
that succeed on the operator side routinely still leave the agent blocked
(vault not joined, runtime not logged in, MCP unregistered). If the probe
fails, the agent's error output tells you which layer to repair — match it to
the table in §Mental Model.

### 8. Report

```
Agent: {name} ({agent-email})
Company: {co}

Granted:   {n} secrets (read), {m} file paths, membership {status}
Briefed:   companies/{co}/agents/{name}/brief.md
Pending:   bootstrap on agent runtime (sent via {channel})
Blocked:   {list, each with an owner — or "none"}

Done when: agent confirms probe checklist in {channel}.
```

## Agents v2 branch (create agent v2)

Every new managed agent runs the pinned **v2 runtime** — a full HQ citizen with
hook enforcement, policy injection, HQ memory, the HQ DM adapter, and Slack. It
is available to every cloud-backed company; there is no allowlist. The brain is
chosen by `--model` (a Codex or Grok model; Claude is not a cloud bot brain).

1. **Provision** (billing-gated, as in §1 create mode):
   ```bash
   hq agents provision {name} --company {co} --model <model> --yes
   ```
   `hq agents provision` has no role flag. For an admin agent, promote it
   afterwards: `hq members promote agt-<ulid-lowercase>@agents.{your-domain}.ai admin --company {co}`.

2. **Watch setup** with `hq agents status {name} --company {co} --json`. The
   plain output is raw JSON on single lines, so read `setupState.steps`. Steps
   run in order: identity → membership → vault → runtime → codex-auth → sync →
   channels → audit → runtime-install. Two of them wait on a human.

   **Every open human gate comes with two links.** `hq agents provision` and
   `hq agents status` (plain: "Finish on the web:" and "Or in the HQ desktop
   app:" lines; `--json`: `pendingActions[].links.console` and
   `.links.desktop`) print them for each gate. Hand the person both, as
   clickable links, and let them pick:
   - the **console page** (`https://hq.computer/resolve/agents/<agt_uid>`,
     `/slack-token` for the Slack app-level token, `/slack` for the install
     approval): a signed-in, single-purpose page where they paste the token,
     then watch setup finish;
   - the **desktop link** (`hq-desktop://bot/<agt_uid>/channels/slack` for
     Slack, `/brain` for model sign-in): opens the HQ desktop app straight on
     that bot's Channels pane (with Connect Slack ready to press) or Brain
     pane, no hunting for the bot. Nothing is created until they press.
   Only a company owner or admin can act on either surface; the CLI says so
   under the links. If the person who asked for the bot is not an owner or
   admin, send the links to one who is. Tokens are entered only on those
   surfaces, never in chat or on a command line. Do not hand-build the links
   from memory; copy them from the command output.

   - **codex-auth — brain sign-in.** The box asks for a device sign-in. Hand
     the person who owns the brain account the sign-in URL and the code from
     the CLI output (the "Open" and "Code:" lines; also `.pairing` and the
     step's `lastError`); nobody else can complete it. During first setup the
     console page may send them to the setup screen rather than show the code,
     so always pass the code itself along with the two links.
   - **channels — Slack.** Give the person the two links from the
     `slack-app-token` or `slack-install` action.
     - *App-level token (`slack-app-token` action):* generate a
       `connections:write` app-level token at the app's Basic Information
       page (the action's "Get token" link), then paste it on the console
       page or in the desktop Connect Slack dialog the desktop link opens. HQ
       verifies the token and resumes setup.
     - *Factory app:* `FACTORY_ROOT_MISSING` means an owner or admin must
       connect the company's Slack workspace once. That step is still
       console-only today: the desktop app's Connect Slack dialog links the
       admin out to the console's Integrations page. Tell the user so, and
       offer to build it in the desktop app. After that,
       `hq agents status` shows a `slack-install` action (someone in the
       workspace clicks Install) and possibly a `slack-app-token` action.
     - *Customer-created app (guided):* Slack's create-app screen with the
       full-scope manifest (Socket Mode on, token rotation off), then both
       the app-level token and the `xoxb-` Bot User OAuth Token. HQ validates
       the scopes and Socket Mode before storing anything; a rotating token
       (`xoxe.xoxb-`) is rejected until rotation is turned off. The guided
       manifest page is still console-only today, and the desktop app links
       out to it. Tell the user so, and offer to build it in the desktop app.
     Never paste a token into chat. To reuse an existing Slack app from the
     CLI, pass `--slack-tokens-stdin` (bot token line, then app token line;
     agents-v2 needs both).

   Surface each gate to the user as soon as it appears. The owner is also
   emailed if a gate is still open 45 minutes after the previous step finished.
   `hq agents retry` does not clear a human gate.

3. **runtime-install is automatic.** The final step delivers and activates the
   v2 runtime over SSM, so `phase: ready` means the box is on v2. It can be
   switched off per stage (`/indigo/hq-pro/{stage}/agents-v2-auto-install` set
   to `off`); then the step waits with "Agents v2 installation is disabled for
   this stage" and the agent stays pending until it is switched back on. If the
   step fails, `hq agents retry {agentUid}` resumes setup from it. The operator
   script `scripts/agents/install-agents-v2-runtime.ts` (hq-pro-agents) is an
   indigo-only manual tool, not part of normal provisioning.

4. **v2 probe checklist** — the done gate for a v2 box, on top of §7. From
   `hq agents status --json`:
   - every setup step `done` and `setupState.phase` `ready`;
   - `runtime.lastHeartbeat.runtimeFacts.runtimeMode` is `agents-v2` and
     `runtimeFacts.agentsV2.unitActive` is `true`;
   - `runtimeFacts.hqFleet.platforms.slack` and `.hqdm` are `connected`.

   Then a **live round-trip**: `hq agents message {name} "<probe question>" --company {co}`
   and confirm it answers with its identity, `companies/{co}/` present, and
   runtime mode `agents-v2`.

   Do not report a v2 agent as provisioned until both the status checks and
   the live round-trip pass.

## Rules

- Least privilege: `--permission read` unless the job requires writes; flag any
  full-scope payment key before sharing it.
- Never paste secret values into chat, briefs, or MCP config blocks — grants
  and `hq secrets exec` wrappers only.
- Facts go in the mission brief file, not in a chat message to the agent.
- Provisioning is complete only after the agent-side probe passes (§7).
- Company not cloud-backed → stop, route to `/designate-team`; do not grant
  into a vault that cannot sync.
- Repair mode is the common case — always diff existing access first and grant
  only gaps.
- Tenant isolation: one company per invocation. Cross-company grants route
  through `hq group-grants` with explicit user sign-off.

## See also

- `/new-hire` — the human-teammate equivalent of this flow
- `/designate-team` — make a company cloud-backed (prerequisite for layer 3)
- `/accept` — how the agent's runtime claims a pending membership
- `/hq-secrets`, `/hq-files` — the underlying grant primitives
- `/delegate` — hand an existing project to a provisioned agent (or person): verified access, branch + secrets handover, ownership transfer, and a self-sufficient pickup DM
- `scripts/agents/install-agents-v2-runtime.ts` (hq-pro-agents) — indigo-only manual tool for the v2 runtime; normal provisioning installs it automatically (§Agents v2 branch)
- `core/knowledge/public/hq-core/agents-and-bots.md` — every agent kind, CLI surface, Slack paths, Open Fleet trust model
- `core/knowledge/public/hq-core/external-agents-mcp.md` — external bots and MCP connectors
- `hq bot create` — local bots (no hosted box)
