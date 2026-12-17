---
name: ontology
description: Read a company ontology brief, entity graph, and freshness signals for context.
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
---

# Ontology (HQ-shared)

Read the active company's ontology from the local tree and the HQ CLI. Do not run AWS commands from this skill. Never `aws s3`. Never `lambda invoke`.

The cloud gardener's mechanism, for a company that has it turned on, is described in `core/knowledge/public/hq-core/ontology-gardener.md`. Read that once if you need the mechanism. Do not operate the gardener from this skill.

Storage rules: `core/knowledge/public/hq-core/ontology-local-spec.md`.

## When to use

Use this skill when an agent needs:

- A situational snapshot of a company
- Entity context for a person, project, company, or concept
- Which entities are hot recently (`signal_count` on entity files)
- What the member is allowed to see about an entity (facts are audience-scoped)
- A local refresh of the graph (`hq ontology update` or `hq ontology rebuild`)

Do not use this skill for:

- Action items, commitments, or signal triage. Use `/signals`.
- Reading raw `knowledge/`, `sources/`, or `signals/` files one by one. Read the brief.
- Deciding who to message. Ontology person entities are not a people directory. Use `/dm` and `hq who`.

## Read order

Resolve the company, then follow these four steps in order. Stop early only when the earlier step already answered the question.

```bash
bash core/scripts/hq-session.sh get company_slug
```

Work on that company only. Do not read another company's graph or vault.

### 1. Local brief

```bash
node core/scripts/ontology-brief.mjs --company {co}
```

This is the first read. It uses `ontology/entities/`, every `ontology/facts/@*/`, and every signal folder present locally. Sync only delivers folders the member may read, so the brief shows the facts and signals they were privy to. Each line is tagged `company` or `scoped`.

It writes nothing. Never save a rendered brief into the company tree. Another reader may not be entitled to its scoped lines.

If it prints "no local ontology yet", say so in one line and continue to step 2. Do not look in S3.

### 2. Local graph: `hq ontology`

`hq ontology` reads the filesystem graph at `companies/{co}/.hq/ontology-graph/`. It reads only the audience folders the member holds.

Use it for entities and facts:

```bash
hq ontology brief
hq ontology lookup <entity>
hq ontology search <query>
```

Other subcommands, when the question needs them:

| Command | Use |
|---|---|
| `hq ontology status` | Whether the local graph is present and how fresh it is |
| `hq ontology neighbors <entity>` | Entities linked to one entity |
| `hq ontology traverse <entity>` | Walk out from an entity |
| `hq ontology lint` | Check the local graph |
| `hq ontology update` | Refresh the local graph |
| `hq ontology rebuild` | Rebuild the local graph |
| `hq ontology org-chart draft` | Draft an org chart from the graph |
| `hq ontology org-chart confirm` | Confirm a drafted org chart |
| `hq ontology org-chart show` | Show the org chart |

`update` and `rebuild` write the local graph. Run them when the user asks for a refresh, not on every read. They do not call AWS.

### 3. Claims ledger: `hq graph`, only when a ledger file exists

`hq graph` reads the company claims ledger. It is permission-native.

Today it runs in developer mode against a local ledger file. A hosted version through the HQ MCP connector is planned and is not live. Do not call a hosted graph. `hq graph mcp-stdio` is a local developer-mode entry and still needs a ledger file.

Use `hq graph` only when a ledger file exists. If none exists, skip this step.

Every call in this mode passes the ledger and the member:

```bash
hq graph brief --ledger <file> --member-uid <prs_…>
hq graph lookup <entity> --ledger <file> --member-uid <prs_…>
hq graph search <query> --ledger <file> --member-uid <prs_…>
```

The same two flags apply to the other subcommands: `current-policy`, `neighbors`, `timeline`, `read-source`, `ledger-lint`. `<prs_…>` is the member whose permissions the read uses. Do not invent a member uid.

### 4. Synced vault files

When there is no ledger file, read the synced vault files under `companies/{co}/ontology/` the same way as before.

- Identity: `ontology/entities/{type}/{slug}.md` (`person`, `project`, `company`, `concept`)
- Facts the member can see: `ontology/facts/@*/{type}/{slug}.md`

Frontmatter carries `signal_count`, `last_updated`, and `first_seen`. The body carries the description and the Relationships section. Do not synthesize `signal_count`. Read it.

Do not write these files from this skill.

## Rules

- Read the local brief first. Do not walk entity files until the ranked summary is not enough.
- Never `aws s3`. Never `lambda invoke`. Never CloudWatch.
- One company per read. Never open another company's graph, ledger, or vault.
- Audience limits are real. `hq ontology` and the local brief only show folders the member holds. A missing fact is not a license to fetch it from somewhere else.
- Do not treat an ontology `person` entity as someone you can message. The people registry is a different file. See `core/knowledge/public/hq-core/people-registry.md`.
