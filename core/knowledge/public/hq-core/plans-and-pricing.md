---
type: reference
domain: [operations, billing]
status: canonical
tags: [pricing, plans, billing, prepaid-credits, limits, hq-pro, hq-cli]
relates_to:
  - hq-console.md
  - vault-databases.md
  - native-knowledge-stores.md
  - ../../../workers/public/setup/skills/pricing.md
verified_against:
  - hq-pro@origin/main (2026-12-18)
  - hq-cli@origin/main (2026-12-18)
---

# HQ plans and pricing

This page mirrors HQ's live pricing statement. Prices change. The source of
truth is the live API:

```bash
curl -s https://hqapi.hq.computer/v1/pricing | jq .prepaid
```

`GET /v1/pricing` needs no sign-in, is cached for 5 minutes, and returns the
`prepaid` catalog (credit packs, Cloud Bot sizes and usage categories), plus
`signup`, `usage` (custom domains and legacy fields) and the legacy plan tables
for accounts that have not moved yet. A `503 PRICING_UNAVAILABLE` means the
catalog could not be loaded; do not guess. When this page and the live API
disagree, the API is right.

Billing is live through `https://hq.computer` and `hq billing`. See also
https://hqforwork.com/pricing and https://docs.hq.computer/hq/billing-and-usage/.

## Prepaid Credits

All new signups and moved accounts run on **Prepaid Credits**:

- **No seat fee.** Unlimited people and local bots.
- **10K starter credits ($10), once per new vault.** There is no monthly free
  allowance and no free trial.
- **Credit packs from 25K credits ($25) to 5M credits ($4,000).** 1,000 credits
  is $1.00 at list price. Bigger packs cost less per credit (table below).
- **Expiry.** Starting December 28, 2026, credits expire 30 days after
  purchase or grant. HQ uses the soonest-expiring credits first.
- **Auto-reload and monthly cap.** Saving a card turns on auto-reload with the
  pack you pick and either a monthly cap or no cap.
- **At zero credits,** HQ Cloud services pause. Local HQ files, local search
  (`hq search`), sign-in and DMs keep working at no cost. A small amount used
  right at zero comes out of the next reload.

| Pack | Credits | Price | Discount |
|---|---:|---:|---:|
<!-- pricing:packs:start -->
| Starter Pack | 25K | $25 | 0% |
| Team Pack | 100K | $100 | 0% |
| Growth Pack | 500K | $475 | 5% |
| Business Pack | 1M | $900 | 10% |
| Scale Pack | 2.5M | $2,125 | 15% |
| Enterprise Pack | 5M | $4,000 | 20% |
<!-- pricing:packs:end -->

## What uses credits

Usage on your statement falls into four categories. Each has a free local
alternative.

| Category | What it covers | Free local alternative |
|---|---|---|
| Cloud Bots | Hosted agents and Outposts running in HQ Cloud, billed by the hour while running | Run bots on your own computer or server |
| Workspace & Sync | Cloud sync, storage, search, secrets and workspace security for your team | Local files, local search and your own Git |
| Meetings | The optional meeting bot, 1,000 credits ($1) per bot-hour | Upload local audio or paste a transcript |
| Hosted AI | Optional HQ-routed AI models, only when turned on | Your own AI provider keys, at no cost from HQ |

**Cloud Bots, rough monthly cost if a bot runs all month.** Stopped or
hibernating bots use no compute credits, so most bots cost less.

<!-- pricing:cloudbots:start -->
- Personal (2 GB): about 100K credits ($100) a month
- Standard (4 GB): about 200K credits ($200) a month
- Pro (8 GB): about 364K credits ($364) a month
- Power (16 GB): about 693K credits ($693) a month
<!-- pricing:cloudbots:end -->

**Always free:** local HQ files, local search, local bots, sign-in, deploys
and DMs. To run HQ without HQ Cloud, see
https://docs.hq.computer/hq/guide/use-hq-for-free/.

**Custom domains:** $20 a month standard (per app), $500 a month premium
(company base domain). Domains bought through HQ cost the registrar price plus
$3 a year.

**Services contracts** (forward-deployed engineering and similar) are billed
separately from HQ Cloud credits.

## Legacy plans (accounts that have not moved yet)

Starter, HQ Workforce ($500 a month) and Individual ($50 a month) are closed to
new signups. Do not offer them to a new account; describe them only to an
existing customer whose `hq billing status` shows they are still on one.

| Plan id (internal) | Name | Scope | Price | People | Secrets | Integrations | Deploys | Storage | Hosted agents included |
|---|---|---|---|---|---|---|---|---|---|
| `free` | Starter (legacy) | company | $0 | 5 | 10 | 3 | unlimited | 10 GiB | 0 |
| `paid-500` | HQ Workforce (legacy) | company | $500/mo flat | unlimited | unlimited | unlimited | unlimited | unlimited | 0 (v2); 3 (grandfathered v1) |
| `enterprise` | Enterprise | company | per contract | unlimited | unlimited | unlimited | unlimited | unlimited | per contract |
| `personal-50` | Individual (legacy) | person | $50/mo | 1 | 100 | unlimited | unlimited | 10 GiB | 0 |

- Grandfathered Workforce v1 subscribers keep their 3 included hosted agents
  until they move.
- Canceling a legacy subscription takes effect at the end of the paid period.
  No data is deleted.

### App databases and remote vault databases

- **App databases** (`database: true` on a deploy, `@hq/db`): $10 a month per
  database app with 250,000 compute units and 1 GB included (extra compute
  $32 per million, extra storage $1.32 per GB-month, read-only at 4x, up to 20
  apps per company). See `app-databases.md`.
- **Remote vault DB** (`hq db provision`): local SQLite is always free. The
  remote vault DB is available on Prepaid Credits and paid legacy plans; legacy
  Starter can still be refused while its limits apply. See `vault-databases.md`.

## Checking and managing billing

| Task | CLI | Web / Desktop |
|---|---|---|
| Check credit balance, runway and monthly cap | `hq billing status --company <slug>` (`--personal`, `--json`) | `https://hq.computer` -> Billing |
| See usage by category and ways to cut it | `hq billing usage --company <slug>` (`--personal`, `--json`) or `/hq-cost` | `https://hq.computer` -> Billing |
| Add a card (shareable card-capture link) | `hq billing checkout --company <slug>` (`--personal`) | `https://hq.computer` -> Billing |
| Buy credit packs, set auto-reload or the cap | `https://hq.computer` -> Billing | `https://hq.computer` -> Billing |
| Legacy sponsorship (existing Workforce companies) | `hq billing sponsor request\|list\|approve\|decline\|revoke\|withdraw` | Company -> Billing -> Sponsorship |

There is no `hq pricing` command; use `GET /v1/pricing`. Payment is always
completed by the person paying, never by an agent.
