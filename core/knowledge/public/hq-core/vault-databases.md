---
type: reference
domain: [operations, engineering]
status: canonical
tags: [hq-cli, vault, databases, sqlite, secrets, prepaid-credits]
relates_to:
  - quick-reference.md
  - native-knowledge-stores.md
---

# Vault databases (`hq db`)

Structured storage as a first-class HQ surface: **local SQLite per company** on every machine, and a **remote** DB (every plan; legacy Starter can be refused while HQ enforces Starter limits) provisioned by the platform — secrets never printed.

Deployed apps get their own database with `database: true` and `@hq/db` ($10 a month per app; legacy Starter can be refused while HQ enforces Starter limits). See `core/knowledge/public/hq-core/app-databases.md`.

Markdown / qmd / ontology remain the primary knowledge store. Vault DB is for **relational agent and app state**, not for replacing company knowledge docs.

## Two tiers

| Tier | When | Path / binding |
|------|------|----------------|
| **Local (C1)** | Always, on every plan | `~/.hq/db/{company}/vault.db` (WAL). Binary files **outside** the vault tree (not hq-sync’d). |
| **Remote (C2)** | Every plan; legacy Starter can be refused while HQ enforces Starter limits | Control-plane provision; connection material only in HQ Secrets / SecretBinding. |

Local and remote share the CLI surface but are **not** auto-replicated in v1.

## Jobs that fit

- Agent skills that need small tables (ledgers, caches, registries, inventories)
- Implementation partners standardizing client installs (same migration layout every company)
- Team multi-machine shared operational data (remote vault DB)
- Deployed apps needing `DATABASE_URL` via **existing SecretBinding** (remote vault DB)

## Jobs that do **not** fit v1

- Primary company knowledge (use markdown / qmd / ontology)
- Multi-master sync of local `.db` via hq-sync
- Amass-scale analytics warehouses as the default product
- Public multi-tenant DBaaS outside HQ
- Day-one forced migration of every existing Neon project

## Commands

| Command | Purpose |
|---------|---------|
| `hq db status --company {co}` | Ensure local SQLite exists; report path + schema version (never prints remote URLs) |
| `hq db sql --company {co} -- 'SELECT …'` | Query **local** DB (read-only default; `--write` for mutations) |
| `hq db migrate --company {co} --hq-root {HQ}` | Apply vault text migrations |
| `hq db provision --company {co}` | Remote binding via hq-pro `POST /v1/db/provision` (legacy Starter can be refused while HQ enforces Starter limits, with `PLAN_REQUIRED`) |
| `hq db usage\|sql\|dump\|destroy --company {co} --app {app}` | App databases: usage and estimated charge, SQL, export, delete now. See `app-databases.md`. |
| `hq db sql --company {co} --remote -- '…'` | **Not working yet.** The flag exists, but the CLI has no remote connection lookup or executor wired, so every run fails with "remote SQL unavailable: no remote binding", even after `hq db provision`. Use local SQL. |

## Paths

| Item | Location |
|------|----------|
| Local DB file | `~/.hq/db/{companySlug}/vault.db` |
| Migrations (vault **text**, reviewable/syncable) | `companies/{companySlug}/db/migrations/*.sql` |
| Platform ledger | `hq_schema_migrations` table inside the local DB |

Never place `*.db` under `companies/` — binary state must not enter vault sync or git.

## Security (category-1)

- **Never print** `postgres://` / connection strings (CLI, API, logs, agent transcripts).
- Company scope from HQ identity + membership + `--company` — not free-text path alone.
- `ATTACH` / path overrides that open another company’s DB are denied.
- Remote provision is available on Prepaid Credits and paid legacy plans. A pre-cutover company still on legacy Starter can be refused while legacy limits apply; relay any message and billing link HQ returns. Local SQLite remains available at `$0`.

## Skill / implementer contract

**Do:**

```bash
hq db status --company {co}
hq db migrate --company {co} --hq-root {HQ_ROOT}
hq db sql --company {co} -- 'SELECT …'
```

**Do not:** hard-code `~/.hq/db/...` or invent ad-hoc SQLite paths in skills; do not assume laptop rows exist on another machine.

## Customer-shaped journeys (summary)

1. **Solo / learn-by-doing** — local only; install HQ, run status/migrate/sql for agent state.
2. **Implementation partner** — same local conventions for every client; enable remote vault DB when multi-machine or deploy injection is needed.
3. **Team admin** — provision remote once; agents use CLI; apps use SecretBinding.

## Related

- App databases (`database: true`, `@hq/db`, migrations, price, consent, retention): `core/knowledge/public/hq-core/app-databases.md`
- Quick reference: `core/knowledge/public/hq-core/quick-reference.md` (CLI: `hq db`)
- Hard policy: never print DB connection strings (core policies)
- CLI package: `@indigoai-us/hq-cli` ≥ 5.62.0
