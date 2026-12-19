---
id: hq-pricing-source-of-truth
title: Quote HQ Pricing Only From pricing.json or the Live Endpoint
when: pricing || price || billing || invoice || cost
on: [UserPromptSubmit, AssistantIntent]
enforcement: hard
version: 3
created: 2026-09-26
updated: 2026-12-18
source: prepaid-credits-launch
public: true
---

## Rule

1. Quote HQ prices, credit packs, starter grants, Cloud Bot estimates and
   billing rules only from the `prepaid` catalog in
   `core/knowledge/public/hq-core/pricing.json` or live `GET /v1/pricing`
   (default base https://hqapi.hq.computer). Never quote from company docs,
   old PRDs, drafts or memory. If they disagree, the endpoint wins; say the
   shipped copy is stale and name the field. Name the source when answering.
2. **Prepaid Credits is the pricing model** for new signups and moved accounts:
   - No seat fee. 10K starter credits ($10), once per new vault; never promise
     a monthly free allowance or free trial.
   - Credit packs from 25K credits ($25) to 5M credits ($4,000, 20% off);
     1,000 credits is $1.00 at list price.
   - Starting December 28, 2026, credits expire 30 days after purchase or
     grant, soonest-expiring used first. Never say credits roll over or never
     expire.
   - Usage has four categories: Cloud Bots, Workspace & Sync, Meetings, Hosted
     AI. Cloud Bots get rough monthly estimates only. Never quote per-unit
     rates; point to `hq billing usage` or `/hq-cost`.
   - Never expose cloud provider names or instance types to customers.
3. Services contracts are separate from credits; never imply one ends.
4. Legacy plans (`Starter`, `Workforce`, `Individual`) are closed to new
   signups. Quote them only to an existing legacy account after checking
   `hq billing status --json`.

## Reference

- How billing works: `core/knowledge/public/hq-core/pricing-and-billing.md`
  and `core/knowledge/public/hq-core/plans-and-pricing.md`.
- Per-unit rates not quoted include storage, sync, databases, secrets,
  encryption keys and relay traffic.
- Auto-reload runs on saved cards with a monthly cap or no cap. At zero
  credits, cloud services pause while local HQ work stays free.
- Never offer a legacy plan to a new account, and never quote retired legacy
  cutover dates.
