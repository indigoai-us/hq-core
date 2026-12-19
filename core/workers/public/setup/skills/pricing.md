---
name: pricing
description: How HQ is priced on Prepaid Credits, what is always free, how Cloud Bots are billed, and how to check which billing mode a company is actually on. Never guess a plan.
---

# How HQ is priced

Use this whenever pricing, credits, limits, or Cloud Bots come up. Three rules first:

1. **Never guess a company's plan.** Check it (below) before you say anything
   that depends on it. If you cannot check it, explain Prepaid Credits and say
   you could not read their account status. Do not assume "free" or "legacy"
   without checking.
2. **When HQ answers, pass its answer on.** If a command quotes a price,
   refuses something, or returns a checkout link, tell the person exactly that,
   in plain words, with the link. HQ's answer wins over anything written here.
3. **Say the billing state once, give the one action, never act on it.**
   When HQ reports a billing state (low credits, a paused cloud state, a
   missing card, or a declined reload), say it once in plain words and give the
   one action: the Billing page at `https://hq.computer`, or `hq billing
   checkout`. Then continue with what the person asked. Never add a card, buy a
   pack, or change a monthly cap yourself.

## Finding out which billing mode a company is on

Run `hq billing status --company <slug> --json` (or `--personal` for personal HQ).

- `billingMode: "credits"`: the account is on **Prepaid Credits** (below).
  Check `balance.availableCredits`, `cloudState`, `autoReload`, and `todayStatement`.
- If the command falls back to legacy monthly status:
  - `subscriptionStatus` of `active` or `trialing`: legacy HQ Workforce subscription
    (closed to new signups; existing customer only).
  - `subscriptionStatus` of `null` with `billingConfigured: false`: legacy Starter or
    an Enterprise workspace set up by the HQ team. Do not guess which; say you see no
    active subscription.
- A refusal because they are not authorized: say only an owner or admin can inspect
  full company billing, and offer `hq billing status --personal` for their personal HQ.

`hq whoami --company <slug> --json` also has a `planLimits` field, which can be empty
and does not tell you the prepaid balance or billing mode.

## Prepaid Credits (all new signups and moved accounts)

New signups choose **Sign up free** or **Book a setup call** (for custom Enterprise or
setup help). Sign up free puts the workspace on **Prepaid Credits**:

- **No seat fee.** Unlimited people and local bots.
- **10K starter credits ($10), once per new vault.** There is no monthly free
  allowance and no free trial.
- **Credit packs from 25K credits ($25) to 5M credits ($4,000).** 1,000 credits is
  $1.00 at list price. Bigger packs cost less per credit:

<!-- pricing:packs:start -->
- Starter Pack: 25K credits for $25
- Team Pack: 100K credits for $100
- Growth Pack: 500K credits for $475 (5% off)
- Business Pack: 1M credits for $900 (10% off)
- Scale Pack: 2.5M credits for $2,125 (15% off)
- Enterprise Pack: 5M credits for $4,000 (20% off)
<!-- pricing:packs:end -->

- **Expiry.** Starting December 28, 2026, credits expire 30 days after purchase or
  grant. HQ uses the soonest-expiring credits first.
- **Auto-reload and monthly cap.** Saving a card turns on auto-reload with a chosen
  pack and either a monthly cap or no cap. At zero credits, HQ Cloud services pause
  while local HQ files, local search, sign-in, and DMs keep working.
- **Four usage categories,** each with a free local alternative: Cloud Bots,
  Workspace & Sync, Meetings (the optional meeting bot, 1,000 credits or $1 per
  bot-hour), and Hosted AI (optional; free when they use their own AI keys).
- **Cloud Bots bill by the hour while running.** Rough monthly cost if a bot runs
  all month (stopped or hibernating bots cost less):

<!-- pricing:cloudbots:start -->
- Personal (2 GB): about 100K credits ($100) a month
- Standard (4 GB): about 200K credits ($200) a month
- Pro (8 GB): about 364K credits ($364) a month
- Power (16 GB): about 693K credits ($693) a month
<!-- pricing:cloudbots:end -->

- **Do not quote per-unit rates** for storage, sync, databases, secrets or other
  workspace services. Describe them as Workspace & Sync usage and point to
  `hq billing usage` or `/hq-cost` for the account's real numbers.
- **Always free:** local HQ files, local search (`hq search`), local bots on their
  own machine, sign-in, deploys, and DMs.
- **Self-hosted or on-prem:** anyone can run HQ free without HQ Cloud:
  https://docs.hq.computer/hq/guide/use-hq-for-free/
- **Services contracts** are separate from HQ Cloud credits. Never suggest a
  services contract is ending or replaced by credits.

## Legacy plans (accounts that have not moved yet)

Starter, HQ Workforce ($500/mo), and Individual ($50/mo) are closed to new signups.
Never offer these to a new account; describe them only to an existing account that
`hq billing status` confirms is still on one.

- **Legacy Starter (free):** up to 5 people, 3 connected apps, 10 secrets, 10 GB files,
  no hosted agents. Inviting people, sharing a connected app with a teammate and
  sharing a key are all included within those caps.
- **Legacy HQ Workforce ($500/mo flat):** unlimited people, apps, secrets, files, and
  deploys; hosted agents billed per box on top.
- **Legacy Individual ($50/mo):** personal HQ flat tier.

## Agents and bots

- **Local bots on their own computer** (like you, the setup assistant) are free on
  every account.
- **Cloud agents** (including agents in Slack) are Cloud Bots: they run in HQ Cloud
  and bill by the hour from the workspace's credits while running, from about 100K
  credits ($100) a month for the smallest size running all month.
  `hq agents provision` shows the live quote before anything is billed; show it and
  wait for a yes.
- **Outside agents connected over MCP** (Grok Bot, OpenClaw, any MCP agent) have no
  per-agent charge. They sign in through the HQ connector with a person's HQ login.

## Where the numbers come from

HQ publishes its live pricing catalog at `GET /v1/pricing` (`.prepaid` catalog, no
sign-in needed), at https://hqforwork.com/pricing, and in
`core/knowledge/public/hq-core/plans-and-pricing.md`. If the live API and this file
disagree, the API is right.

## How to talk about it

Say prices plainly and once, only when they matter to what the person is doing. Do not
open with pricing, do not upsell, and do not mention a cap they are nowhere near. When
something they want uses HQ Cloud (for example a Slack bot), give the rough Cloud Bot
cost and how credits work in one or two sentences and let them decide.
