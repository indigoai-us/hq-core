---
type: reference
domain: [engineering, product]
status: canonical
tags: [hq-desktop, messaging, hq-ui, hq-block, agent-ui, rich-content, dm, fleet-bots]
relates_to:
  - core/knowledge/public/hq-core/desktop-rich-messages.md
---

# Agent UI Blocks in HQ Chat (`hq-ui` / `hq-block`)

HQ agents (local Claude Code / Codex / Grok / Antigravity sessions, `hq dm`, and hosted fleet bots) can embed structured UI blocks in HQ Desktop DMs and channels. The agent emits typed JSON data inside a fenced code block; HQ Desktop renders it with native components. Agents never emit raw HTML, CSS, or script.

The 11 Agent UI Kit blocks (Part A below) require HQ Desktop `v0.12.2+`. The 12 built-in `hq-block` kinds (Part B) work across earlier Desktop versions too.

## When to Use Blocks vs Plain Text

**Use plain text** for normal conversation: 1-line acknowledgments, quick status replies, clarifications that don't need options, or short answers that read cleanly in two sentences.

**Use ```` ```hq-ui ```` blocks** when structure makes the message meaningfully faster to scan or act on:
- Asking a human to **approve/reject** a risky or irreversible action (`approval`) or **pick an option** (`decision`, `comparison`)
- Collecting **structured parameters** instead of multi-turn back-and-forth (`form`)
- Reporting **multi-step plans**, **sub-agent/swarm runs**, or **command traces** (`plan`, `agentTree`, `toolCall`)
- Showing **KPIs, tables, charts, diffs, timelines, artifacts, or cited sources** (`stat`, `table`, `chart`, `diff`, `timeline`, `artifact`, `sources`)

**Hard rules:**
1. **HQ DMs and channels ONLY.** Never emit ```` ```hq-ui ```` or ```` ```hq-block ```` fences to Slack, email, GitHub, or any non-HQ platform.
2. **Always include a short plain-text summary before the fence.** Notifications, mobile previews, CLI `hq dm read`, and older clients display the prose fallback. Never send a fence-only message.
3. **Prefer 1–3 focused blocks per message**, not a wall of cards.

---

## Fence Syntax

Use ```` ```hq-ui ```` (preferred) or ```` ```hq-block ```` (full alias). Three backticks + language on one line, single-line or pretty JSON, closing three backticks, unindented.

**Canonical multi-block envelope** (works in both ```` ```hq-ui ```` and ```` ```hq-block ````):
````markdown
Ready to ship v1.4.0. Confirm to push the release.

```hq-ui
{"v":1,"blocks":[{"kind":"approval","approvalId":"rel-v140","title":"Publish web-app v1.4.0","risk":"medium","summary":"All checks passed and release artifacts are signed.","approveLabel":"Publish","rejectLabel":"Hold"}]}
```
````

**Single-block shorthand** (inside an explicit ```` ```hq-ui ```` fence only — auto-wrapped as `{"v":1,"blocks":[...]}`):
````markdown
Release pipeline status:

```hq-ui
{"kind":"plan","title":"Release v1.4.0","steps":[{"id":"s1","title":"Tests","status":"done"},{"id":"s2","title":"Build bundle","status":"running"}]}
```
````

---

## Complete Catalog (23 Block Kinds)

### Part A — 11 Agent UI Kit Blocks (Desktop `v0.12.2+`, lazy-loaded on demand)

#### 1. `approval` — Human-in-the-loop gate (interactive)
```json
{"kind":"approval","approvalId":"appr_deploy_01","title":"Deploy search v2 to prod","risk":"medium","summary":"Drops GET /v1/search latency from 1.8s to 120ms.","details":[{"key":"Branch","value":"feat/search-v2"},{"key":"Tests","value":"142/142 passing"}],"approveLabel":"Approve & deploy","rejectLabel":"Hold","allowNote":true}
```
- `risk`: `low | medium | high | critical` (closed enum). `details`: up to 12 `{key, value}` rows.

#### 2. `plan` — Multi-step execution checklist
```json
{"kind":"plan","title":"Release v1.4.0","steps":[{"id":"s1","title":"Merge search fix","status":"done","meta":"12s"},{"id":"s2","title":"Build release bundle","status":"running","detail":"Production target"},{"id":"s3","title":"Publish release","status":"pending"}]}
```
- `status`: `pending | running | done | failed | skipped | waiting`. Up to 30 steps.

#### 3. `agentTree` — Sub-agent / swarm hierarchy
```json
{"kind":"agentTree","title":"Release run #12","nodes":[{"id":"a1","name":"builder","role":"App build","status":"done","meta":"42s","children":[{"id":"a1a","name":"verifier","role":"Smoke tests","status":"running"}]}]}
```
- Bounded to depth `<= 4` and `<= 40` total nodes. Same `status` enum as `plan`.

#### 4. `toolCall` — Tool invocation / terminal trace
```json
{"kind":"toolCall","tool":"Bash","title":"npm test -- search.spec.ts","status":"done","exitCode":0,"durationMs":1930,"output":"Tests: 14 passed, 14 total"}
```
- Collapsible monospace output with copy button. Output capped at 200 lines / 12 KB.

#### 5. `diff` — Unified code / config diff
```json
{"kind":"diff","path":"src/router/links.ts","added":1,"removed":1,"hunks":[{"header":"@@ -14,3 +14,3 @@","lines":[{"type":"del","oldLine":16,"text":"const allowed = [\"https:\", \"http:\", \"javascript:\"];"},{"type":"add","newLine":16,"text":"const allowed = [\"https:\", \"http:\"];"}]}]}
```
- Line `type`: `ctx | add | del`. Capped at 200 total lines.

#### 6. `artifact` — Deliverable preview card
```json
{"kind":"artifact","title":"Search Latency Audit","artifactType":"report","summary":"Root cause and Phase 1 fix spec.","meta":[{"key":"Latency","value":"1.8s -> 120ms"}],"url":"https://audit.hq.work"}
```
- `artifactType`: `report | deck | code | sheet | design | doc`. `url` must be credential-free `https://` or allowlisted `hq-desktop://`.

#### 7. `form` — Structured multi-field input (interactive)
```json
{"kind":"form","formId":"form_rollout_01","title":"Rollout settings","submitLabel":"Start rollout","fields":[{"id":"env","label":"Environment","type":"select","options":["staging","production"],"value":"staging"},{"id":"pct","label":"Canary %","type":"number","value":"25"},{"id":"notify","label":"Notify #releases","type":"toggle","value":"true"}]}
```
- Field `type`: `text | textarea | select | toggle | number`. Up to 12 fields.

#### 8. `actions` — Interactive quick-action bar
```json
{"kind":"actions","items":[{"id":"retest","label":"Re-run CI","kind":"reply","tone":"accent"},{"id":"copy-sha","label":"Copy SHA","kind":"copy","value":"a1b2c3d4e5"},{"id":"pr","label":"View PR","kind":"link","url":"https://github.com/acme/web-app/pull/42"}]}
```
- Item `kind`: `reply | copy | link`. Up to 6 items. Links must be credential-free `https://` or `http://`.

#### 9. `comparison` — Option / vendor / architecture matrix (optionally interactive)
```json
{"kind":"comparison","questionId":"cmp_cache_01","title":"Cache strategy","selectable":true,"options":[{"id":"a","label":"SQLite WAL","recommended":true},{"id":"b","label":"JSONL only"}],"criteria":[{"label":"Cold read","values":["8ms","95ms"]},{"label":"Zero deps","values":["No","Yes"]}]}
```
- Up to 6 options x 20 criteria. When `selectable: true`, picking an option sends a correlated decision reply.

#### 10. `timeline` — Chronological audit / incident feed
```json
{"kind":"timeline","title":"Deploy timeline","items":[{"at":"14:02","title":"PR #42 merged","actor":"alice","tone":"success"},{"at":"14:09","title":"Release v1.4.0 published","tone":"info","url":"https://github.com/acme/web-app/releases/tag/v1.4.0"}]}
```
- Up to 30 items. `tone`: `neutral | info | success | warning | danger | accent`.

#### 11. `sources` — Cited evidence / links / workspace refs
```json
{"kind":"sources","title":"Evidence","items":[{"title":"links.ts","path":"src/router/links.ts:14-20","snippet":"allowlist safe navigation schemes"},{"title":"URL Standard","url":"https://url.spec.whatwg.org/"}]}
```
- Up to 20 items. `path` is rendered as inert display text; `url` must be `https://` / `http://`.

---

### Part B — 12 Built-In `hq-block` Kinds

| `kind` | Minimal JSON Example | Notes / Caps |
|---|---|---|
| `stat` | `{"kind":"stat","items":[{"label":"Signups","value":"1,204","delta":"+8%","trend":"up"}]}` | Up to 12 items; `trend`: `up\|down\|flat` |
| `table` | `{"kind":"table","columns":["Repo","Status"],"rows":[["web-app","Pass"]],"align":["left","right"]}` | Up to 12 cols x 100 rows, 500 chars/cell |
| `chart` | `{"kind":"chart","chartType":"bar","categories":["Mon","Tue"],"series":[{"name":"Runs","data":[12,19]}]}` | `line\|bar`, up to 8 series x 200 pts |
| `badge` | `{"kind":"badge","label":"Healthy","tone":"success","icon":"check"}` | `tone`: `neutral\|success\|warning\|danger\|accent` |
| `keyValue` | `{"kind":"keyValue","items":[{"key":"Branch","value":"main","icon":"flag"}]}` | Up to 50 pairs |
| `progress` | `{"kind":"progress","label":"Migration","value":65,"tone":"accent"}` | `value` clamped 0–100 |
| `callout` | `{"kind":"callout","tone":"warning","title":"Heads up","body":"Rate limit at **85%**."}` | `tone`: `info\|success\|warning\|danger`; safe markdown `body` |
| `decision` | `{"kind":"decision","questionId":"q_1","question":"Ship now?","options":[{"id":"y","label":"Ship","recommended":true},{"id":"n","label":"Wait"}],"allowOther":true}` | Up to 10 options; interactive reply |
| `markdown` | `{"kind":"markdown","text":"See [brief](hq-desktop://brief) for full notes."}` | Safe markdown, max 4,000 chars |
| `suggestions` | `{"kind":"suggestions","items":["Ship it","Show diff"]}` | Host-placed chips under newest bot msg (max 4, 80 chars each) |
| `connect` | `{"kind":"connect","items":[{"domain":"linear.app","why":"Read issues"}]}` | Host-drawn integration cards (bot supplies domain/reason only) |
| `made` | `{"kind":"made","icon":"skill","title":"Canvas skill","path":".agents/skills/canvas/SKILL.md","lines":[{"lead":"Scope","text":"Company"}],"done":"Saved"}` | Guided-setup builds only |

*(Setup-bot internal kinds `setupDone`, `continueInTool`, and `connectApp` are reserved for the onboarding assistant and ignored elsewhere. `genui` is reserved and always dropped.)*

---

## How Interactive Replies Return to the Agent

Interactive blocks (`decision`, `approval`, `form`, selectable `comparison`, `actions[kind="reply"]`) do **not** execute code or call custom endpoints. Clicking an action sends a normal standalone reply in the same DM or thread:

- **Visible `body`**: the chosen label (`"Approve & deploy"`), optional approval note, or formatted form summary (`"Environment: staging\nCanary %: 25\nNotify #releases: true"`).
- **Correlation `prompt`**: `"<body>\n(decision:<id>)"` where `<id>` is `questionId` / `approvalId` / `formId` (URL-encoded if it contains whitespace or parens).
  - *Exception:* DM-only `owner-approval:<32-hex>` / `trust-revoke:<32-hex>` bindings use `"<label>\n(<id>)"` and are stripped on shared channels.
- **Persistence:** HQ Desktop derives answered state directly from thread history, collapses the card to `"Chosen by <name> · <time>"`, and hides the redundant plain-text echo.
- **Always supply a unique `questionId` / `approvalId` / `formId`** per interactive card so multiple cards in the same thread correlate cleanly across reloads.

---

## Closed Enums, Caps & Security Invariants

- **Closed `RichIcon` names** (never supply raw SVG or URLs): `user`, `folder`, `file`, `check`, `clock`, `flag`, `link`, `mail`, `alert`, `error`, `info`, `star`, `tag`, `send`, `calendar`, `chart`, `question`.
- **Global caps:** max **20 blocks** per message; labels capped at **200 code points**; C0/C1 control chars and invisible Unicode format/bidi characters are stripped from every string.
- **URLs:** only credential-free `https://`, `http://`, `mailto:`, and the two in-app reply links (`hq-desktop://brief`, `hq-desktop://bot/<agt_uid>/jobs`). All other schemes (`javascript:`, `data:`, `file:`, `ipc:`) are dropped.
- **Fail-closed fallback:** malformed JSON or an unclosed fence never crashes the thread — prose around the fence stays intact and invalid JSON degrades cleanly to a standard code block.
