# HQ pricing and billing

This page explains what HQ costs and how billing works. The numbers come from
`pricing.json` in this folder, which is a copy of the HQ API pricing endpoint
(`GET /v1/pricing` on the HQ API base, default https://hqapi.hq.computer).
When you need a price, read `pricing.json` or the live endpoint. If they
disagree, the live endpoint is right. Policy:
`core/policies/hq-pricing-source-of-truth.md`.

## Prepaid Credits

All new signups and moved workspaces run on **Prepaid Credits** (`.prepaid` in
`pricing.json` and `GET /v1/pricing`):

- **No seat fee and no monthly minimum.** Unlimited people and local bots.
- **10K starter credits ($10), once per new vault.** There is no monthly free
  allowance and no free trial.
- **Credit packs from 25K credits ($25) to 5M credits ($4,000).** 1,000 credits
  is $1.00 at list price: 25K ($25), 100K ($100), 500K ($475, 5% off), 1M
  ($900, 10% off), 2.5M ($2,125, 15% off) and 5M ($4,000, 20% off).
- **Expiry.** Starting December 28, 2026, credits expire 30 days after
  purchase or grant. HQ uses the soonest-expiring credits first.
- **Four usage categories:** Cloud Bots, Workspace & Sync, Meetings and Hosted
  AI. Each has a free local alternative.
- **Always free:** local HQ files, local search (`hq search`), local bots on
  your own machine, sign-in, deploys and DMs.

## Cloud Bots (hosted agents and Outposts)

Cloud Bots are opt-in and billed by the hour while running. A bot that runs
all month costs roughly 100K credits ($100) a month for the smallest size and
up to about 693K credits ($693) for the largest. Stopped or hibernating bots
use no compute credits. Bots on your own computer are free. `hq agents
provision` shows the exact quote before anything is billed.

## Auto-reload, monthly cap and zero balance

- **Auto-reload:** saving a card turns on auto-reload and shows the pack and
  cap first.
- **Monthly cap:** owners and admins pick a monthly cap or no cap.
- **No spike holds:** busy days are charged like any other use, up to your
  cap. You get an alert, and credits used by an HQ bug are refunded.
- **Zero balance:** at zero credits (or at the cap), HQ Cloud services pause.
  Local HQ work, local search, sign-in and DMs keep running. A small amount
  used right at zero comes out of the next reload.

## Services and Enterprise contracts

Services contracts (forward-deployed engineering and similar) are separate
from HQ Cloud credits and keep their own terms. Custom Enterprise agreements
are arranged with the HQ team ("Book a setup call").

## Custom domains and app databases

- **Custom deploy domains:** $20 a month standard (per app) or $500 a month
  premium (company base domain). Domains bought through HQ cost the registrar
  price plus $3 a year.
- **App databases (`database: true` on `/deploy`):** $10 a month per database
  app with 250,000 compute units and 1 GB included (`app-databases.md`).

## Legacy plans (accounts that have not moved yet)

Starter ($0), HQ Workforce ($500 a month flat) and Individual ($50 a month)
are closed to new signups. Existing customers keep their plan until they move
to Prepaid Credits. Never offer a legacy plan to a new account.

- Grandfathered Workforce v1 subscribers keep their 3 included agent boxes
  until they move; existing $80 Outposts keep $80 until they move.
- Canceling a legacy subscription takes effect at the end of the paid period.
  No data is deleted.

## Invoices and receipts

Owners and admins manage cards, credit packs, auto-reload, the monthly cap and
receipts on the Billing page at `https://hq.computer`. `hq billing status` and
`hq billing usage` (`/hq-cost`) show the balance and usage from the CLI.

## Current numbers

<!-- pricing:numbers:start -->
_Generated from pricing.json (statement generated 2026-12-18T21:25:25.027Z). Do not edit by hand; run core/scripts/refresh-pricing.sh._

### Prepaid Credits

- Seat fee: $0 (unlimited people and local bots).
- 1,000 credits = $1.00 at list price.
- Starter credits: 10K ($10), once per new vault. No monthly free allowance.
- Expiry: starting December 28, 2026, credits expire 30 days after purchase or grant. HQ uses the soonest-expiring credits first.
- Zero balance: cloud services pause while local HQ work, local search, sign-in and DMs keep running.

#### Credit packs

| Pack | Credits | Price | Discount |
|---|---:|---:|---:|
| Starter Pack | 25K | $25 | 0% |
| Team Pack | 100K | $100 | 0% |
| Growth Pack | 500K | $475 | 5% |
| Business Pack | 1M | $900 | 10% |
| Scale Pack | 2.5M | $2,125 | 15% |
| Enterprise Pack | 5M | $4,000 | 20% |

#### Usage categories

Cloud Bots, Workspace & Sync, Meetings and Hosted AI. Rough monthly cost of a Cloud Bot that runs all month:

- Personal (2 GB): about 100K credits ($100) a month
- Standard (4 GB): about 200K credits ($200) a month
- Pro (8 GB): about 364K credits ($364) a month
- Power (16 GB): about 693K credits ($693) a month

### Domains

- Custom domains: $20 standard, $500 premium, per month.
- Domain purchase: registrar price plus $3 a year, renewing yearly on the same basis, charged before each renewal.
- Always free: deploys, DMs, background AI, local files, local search, and sign-in.

### Signup

- Sign up free (`free`)
- Book a setup call (`enterprise`)
- Use HQ free, self-hosted or on-prem: https://docs.hq.computer/hq/guide/use-hq-for-free/

### Legacy plans (closed to new signups; existing accounts only, per month, USD)

| Plan | Price | Included agents | Members | Secrets | Deployments | Storage | Integrations | New signups |
|---|---|---|---|---|---|---|---|---|
| Starter | $0 | 0 | 5 | 10 | unlimited | 10 GB | 3 | closed from 2026-10-16 |
| Workforce | $500 | 0 | unlimited | unlimited | unlimited | unlimited | unlimited | closed from 2026-10-16 |
| Enterprise | contract | 0 | unlimited | unlimited | unlimited | unlimited | unlimited | open |
| Individual | $50 | 0 | 1 | 100 | unlimited | 10 GB | unlimited | closed from 2026-10-16 |

### Legacy Outpost disk tiers (existing legacy subscriptions only, per month)

| Disk | Price |
|---|---|
| 50 GB | $15 |
| 100 GB | $30 |
| 200 GB | $60 |
| 500 GB | $150 |

### Legacy add-ons and grandfathered Workforce

- Legacy Outpost base: $100 per month (existing $80 Outposts keep $80 until they move).
- Legacy Workforce meeting hours: $1 per hour, 0 hours included.
- Grandfathered Workforce v1: $500 per month, 3 included agent boxes (legacy subscribers only).
<!-- pricing:numbers:end -->
