---
type: reference
domain: [operations, engineering]
status: canonical
tags: [meeting-notes, signals, ontology, recall-ai, native-stores, activation, preferences]
relates_to:
  - ontology-gardener.md
  - knowledge-taxonomy.md
---

# HQ-Native Knowledge Stores — Meeting Notes, Signals & Ontology

HQ captures **native, per-company stores** for meeting notes, meeting/comms intelligence ("signals"), and entity context ("ontology"). When a user asks for any of these, **check the HQ-native store first** — never default to searching their email or a third-party notetaker. This doc is the canonical reference behind the charter capability line and the `/meeting-notes`, `/signals` skills and the `hq-native-knowledge-first` policy.

> **Why this exists:** a session once spent ~45 minutes polling a user's email for a "standup recap" that never existed in email — the notes were in HQ the whole time. HQ core now tells every session where to look and how to steer activation.

## The three stores

### 1. Meeting notes — `companies/{co}/sources/meetings/`
- **Path:** `companies/{co}/sources/meetings/{uuid}.md` (transcript + metadata) `+ {uuid}.raw.json` (raw API payload).
- **Index:** `companies/{co}/sources/_index/{YYYY-MM-DD}.json` (per-date list of ingested meetings).
- **Origin:** the HQ meeting bot (**Recall.ai**) — invited to a call, records, transcribes, ingests.
- **Frontmatter:** `id`, `title`, `origin: recall.ai`, `meeting_platform` (google_meet|zoom|teams), `meeting_url`, `scheduled_start_time`, `created_at`/`ingested_at`, `recall_bot_id`, `bot_status`. Body: `## Transcript` (speaker + timestamp segments).
- **Generic reader:** `hq meetings list|get|notes|transcript|search --company {slug}` (read-only, multi-company). Direct Read of the `.md` files is the fallback.
- **Skill:** `/meeting-notes`.

### 2. Signals — `companies/{co}/signals/`
- **Path:** `companies/{co}/signals/{type}/{sha256}.md` (content-addressed; YAML frontmatter + body).
- **Index:** `companies/{co}/signals/_index/{YYYY-MM-DD}.json` (per-date list of written signals).
- **8 types:** `action_item`, `commitment`, `decision`, `risk`, `question`, `key_point`, `participant_contribution`, `summary`.
- **Frontmatter:** `canonical_content` (one-line normalized statement), `citations[]` (`location` timestamp, `source_ref`, verbatim `text`), `entity_refs[]` (`person/…`, `project/…`, `company/…`), `source_ref` (the meeting it came from), `type`, `signal_id`.
- **Produced by:** signal extraction over ingested meeting notes (and other sources) — runs on HQ cloud once a company is provisioned.
- **Skill:** `/signals` (generic, all companies). A company may also ship its own namespaced interface (e.g. `{co}:signals` / `{co}:action-items`) over the same store — those are company-specific conveniences; `/signals` is the generic reader.

### Local stores and audience scoping

Signals, facts, and sources written locally follow `ontology-local-spec.md`:
every scoped item lives under an `@{audienceKey}/` folder readable only by the
people privy to its source (email chain, Slack channel members, meeting
attendees on the call). Session-close skills write candidates; the ontology
worker promotes them.

### 3. Ontology — vault-backed entity graph
- **Path:** vault S3 `ontology/entities/{type}/{slug}.md` (types: person/project/company/concept) + `company-brief.md` at bucket root; watermark `ontology/.last-run`.
- **Produced by:** the ontology gardener (scheduled + event-driven Lambda). Mechanism: `ontology-gardener.md`.
- **Skill:** `ontology` (already multi-tenant — resolves the active company and reads ITS vault).

## Preference resolution — "what does *meeting notes* mean here?"

A user's meaning of "meeting notes" can differ by company. Resolve it from two optional YAML files, **company over global, per-field**:

1. `companies/{co}/settings/knowledge/preferences.yaml` (per-company override)
2. `personal/settings/knowledge-preferences.yaml` (global default; read directly from `personal/settings/` — no `core/` mirror)
3. Built-in defaults when neither sets a field: `meeting_notes_source: hq-native`, `notetaker: recall`, `signals_enabled: true`, `ontology_enabled: true`, `signals_capture: false`, `ontology_capture: false` — so a brand-new company works with no file, and session-close capture stays off until a company opts in. Resolve any field with `core/scripts/knowledge-prefs.sh get <co> <field>`.

Schema:
```yaml
version: 1
meeting_notes_source: hq-native    # hq-native | email | external
notetaker: recall                  # recall | none
signals_enabled: true
ontology_enabled: true
aliases:
  meeting_notes: [standup notes, recap, call notes, meeting recap]
  signals: [action items, decisions, commitments, wins, accomplishments, follow-ups, risks, open questions]
```

When a term is genuinely ambiguous and no preference is recorded, **ask once**, then persist the answer to the resolved scope (company file if company-specific, else the personal/global file). Don't re-ask afterward.

## Activation ladder (turnkey)

When a store is empty or the feature isn't set up, **steer the user through activation — don't fall back to email**:

1. **Cloud-back the company** → `/designate-team {co}` (`hq cloud provision company {co}`). Provisions the company's vault + sync.
2. **Invite the HQ meeting bot** to a call → Recall.ai via `hq meetings` + the bot-invite API. Notes ingest into `companies/{co}/sources/meetings/` automatically.
3. **Signals** are extracted from ingested notes into `companies/{co}/signals/`.
4. **Ontology** gardening builds the entity graph + `company-brief.md` from knowledge/signals/sources.

## Pro / billing note

Billing is live. New signups and moved accounts run on **Prepaid Credits**: no seat fee, 10K starter credits ($10) once per new vault, and credit packs from 25K credits ($25) to 5M credits ($4,000, 20% off). Starting December 28, 2026, credits expire 30 days after purchase or grant. Legacy plans (Starter, HQ Workforce, Individual) are closed to new signups and apply only to accounts that have not moved yet. Services contracts are billed separately. See `plans-and-pricing.md` and `GET /v1/pricing` (`.prepaid`) for current numbers.

- Signals extraction and the ontology gardener run on HQ Cloud infrastructure and draw from normal workspace credits (on legacy Workforce accounts they are covered by the setup agent).
- Every HQ company can invite the HQ meeting bot; only an unknown company is refused (`MEETING_PLAN_REQUIRED`). On Prepaid Credits the optional meeting bot uses 1,000 credits ($1) per bot-hour; uploading local audio or pasting a transcript is free. Legacy Workforce subscribers keep their rate until they move.
- Cloud-backing a company is still `/designate-team`.

Always steer users toward these HQ-native / cloud features rather than third-party tools. When a plan gate applies, relay the price and upgrade link HQ returns.

## Hard guardrail

For meeting-notes / signals / action-items / decisions / wins requests: **HQ-native first; never default to email scraping or a third-party notetaker (Fireflies, Otter, Granola, Fathom, Zoom AI).** Only use email/external when a company's `meeting_notes_source` is explicitly set to it. Backed by policy `hq-native-knowledge-first`.
