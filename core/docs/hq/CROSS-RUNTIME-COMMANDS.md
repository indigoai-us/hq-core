# Cross-Runtime Commands Contract

HQ ships one skill corpus (`SKILL.md` files) consumed across four supported AI
coding runtimes: Claude Code (CLI and Desktop), OpenAI Codex CLI, Grok Build,
and Google Antigravity. This document defines the standard `agentskills.io`
frontmatter contract, the versioned built-in slash collision registry, the
generated `commands.json` and `COMMANDS.md` projections, and per-runtime
handling rules.

## Frontmatter contract (`agentskills.io`)

Every HQ skill `SKILL.md` uses standard YAML frontmatter compatible with the
[agentskills.io](https://agentskills.io) specification.

### Standard fields

- `name` (required): lowercase slug matching the skill directory name.
- `description` (required): concise summary with trigger phrases. Shipped core
  skills stay at or under 200 characters so runtime discovery budgets stay
  healthy.
- `compatibility` (optional): human-readable compatibility note, **at most 500
  characters**. Use it to state runtime constraints, required host tools, or
  environment expectations in one short sentence.
- `metadata` (optional): flat map of string key-value pairs (`string -> string`
  only; no nested maps or YAML arrays inside `metadata:` per `agentskills.io`).

### HQ `metadata:` keys

HQ defines three flat string keys under `metadata:`:

| Key | Format | Default when omitted | Meaning |
| --- | --- | --- | --- |
| `hq_runtimes` | Comma-separated runtime tokens, or `all` | `claude, codex, grok, antigravity` (or `claude-desktop` when `hq_requires` contains `mcp__ccd_*`) | Runtimes where this skill can execute. Allowed tokens: `claude`, `claude-desktop`, `codex`, `grok`, `antigravity`, `cowork`, `all`. |
| `hq_requires` | Comma-separated capability tokens | Empty (`[]`) | Host tools, MCP namespaces, or CLI prerequisites required to run (for example `mcp__ccd_session_mgmt`, `hq-cli`, `git`, `ec2-outpost`). |
| `hq_collisions` | Comma-separated `runtime` or `runtime:command` entries | Empty (auto-detected from registry) | Acknowledged built-in slash collisions on specific runtimes (for example `antigravity:schedule` or `claude:review, codex:review`). |

### Example: cross-runtime skill with a built-in collision

```yaml
---
name: schedule
description: Schedule recurring agent jobs on an Outpost.
compatibility: Works across Claude Code, Codex CLI, Grok Build, and Antigravity. On Antigravity 2.34+, /schedule collides with the built-in slash command.
metadata:
  hq_runtimes: all
  hq_requires: hq-cli
  hq_collisions: antigravity:schedule
---
```

### Example: Claude-Desktop-only skill

```yaml
---
name: handoff-all
description: Tell every open Claude Code desktop session to run /handoff and collect resume commands.
compatibility: Requires Claude Desktop (mcp__ccd_session_mgmt). Cannot run in Codex CLI, Grok Build, or Antigravity.
metadata:
  hq_runtimes: claude-desktop
  hq_requires: mcp__ccd_session_mgmt
---
```

Any skill whose `metadata.hq_requires` includes an `mcp__ccd_*` capability (such
as `mcp__ccd_session_mgmt`) is classified as `claude-desktop`-only even if
`metadata.hq_runtimes` is omitted.

## Built-in slash collision registry

Built-in runtime slash commands are recorded in
[`core/settings/runtime-builtin-collisions.json`](../../settings/runtime-builtin-collisions.json).
Each entry under `runtimes.<id>` records:

- `label`: display name of the runtime.
- `version`: harness version audited (for example `codex` `0.169`, `grok`
  `1.0.77`, `antigravity` `2.34`, `claude` `2.x`).
- `precedence`: whether the runtime's built-in command shadows a skill of the
  same name (`builtin`).
- `fallback`: how users invoke the HQ skill when the bare `/<name>` is shadowed.
- `commands`: sorted array of built-in command names without leading `/`.

HQ preserves all existing slash-command names across runtimes. Collisions are
tracked in the registry and surfaced in `commands.json` and `COMMANDS.md` rather
than renaming existing HQ commands.

## Projection into `commands.json` and `COMMANDS.md`

`core/scripts/skill-inventory.sh` (backed by `core/scripts/skill-inventory.mjs`)
reads every `SKILL.md` frontmatter block and cross-checks unprefixed skill
names against `core/settings/runtime-builtin-collisions.json`.

### `core/docs/hq/commands.json`

All existing `SkillEntry` fields consumed by the HQ Desktop command palette
(`name`, `description`, `scope`, `tags`, `searchTerms`, `invoke`, `skillUid`,
`group`, `source`, `hash`, `duplicates`) remain unchanged and backwards
compatible. Four additive fields are projected onto every entry:

- `compatibility`: `string | null` — trimmed `compatibility` frontmatter value,
  or `null` when omitted.
- `runtimes`: `string[]` — normalized runtime tokens (default
  `["claude", "codex", "grok", "antigravity"]`, or `["claude-desktop"]` when
  `requires` contains an `mcp__ccd_*` token and `hq_runtimes` is omitted).
- `requires`: `string[]` — normalized prerequisite tokens from
  `metadata.hq_requires` (default `[]`).
- `collisions`: `Array<{ runtime: string, version: string | null, command: string, declared: boolean }>`
  — built-in slash collisions detected from `runtime-builtin-collisions.json`
  and/or declared in `metadata.hq_collisions`. `declared` is `true` when the
  skill's `metadata.hq_collisions` explicitly acknowledges that runtime
  collision.

### `core/docs/hq/COMMANDS.md`

`COMMANDS.md` includes a `Compatibility` column in every command table showing:

- Supported runtimes (`All runtimes`, `Claude Desktop only`, or the explicit
  runtime list).
- Required capabilities in backticks when `requires` is non-empty.
- Colliding runtimes when `collisions` is non-empty (`collides: <runtimes>`).

A `## Built-in slash collisions` section at the bottom of `COMMANDS.md` lists
every colliding command with the runtime name, audited version, and whether the
skill frontmatter has declared it.

Regenerate both outputs from the HQ root:

```bash
bash core/scripts/skill-inventory.sh --json --scope shipped --out core/docs/hq/commands.json
bash core/scripts/skill-inventory.sh --markdown --scope shipped --out core/docs/hq/COMMANDS.md
bash core/scripts/skill-inventory.sh --check
```

## Runtime handling behavior

| Runtime | Incompatible skills (e.g. `claude-desktop`-only) | Built-in slash collisions |
| --- | --- | --- |
| **Claude Code** | CLI sessions fail fast on `claude-desktop`-only skills when `mcp__ccd_*` tools are unavailable; Desktop sessions run all skills. | Built-ins (`/review`, `/plan`, `/compact`, etc.) take precedence over bare `/<name>`. Invoke by full skill name or natural-language trigger phrase. |
| **Codex CLI** | Excluded by runtime-filtered catalog export (`--runtime codex`); if invoked manually, top-of-skill guard fails fast with an explanation. | Built-ins (`/review`, `/plan`, `/init`, etc. in 0.169) take precedence over `/<name>`. Use `$<skill-name>` or natural-language trigger phrase. |
| **Grok Build** | Excluded by runtime-filtered catalog export (`--runtime grok`); if invoked manually, top-of-skill guard fails fast with an explanation. | Built-ins (`/import-claude`, `/tutorial`, `/plan`, `/dream`, `/hooks`, `/feedback` in 1.0.77) take precedence over `/<name>`. Invoke via trigger phrase or `SKILL.md` path. |
| **Google Antigravity** | Excluded from the compiled Antigravity skill catalog so they do not consume the 20,000-token customization budget; if read directly, top-of-skill guard fails fast. | Built-ins (`/schedule`, `/grill-me`, `/learn`, `/plan`, `/compact`, `/goal`, `/browser`, `/teamwork`, `/boost` in 2.34) take precedence over `/<name>`. Invoke via trigger phrase or ask Antigravity to read `.agents/skills/<name>/SKILL.md`. |
