---
id: hq-multiple-named-super-conductors
title: Run several named super-conductors, each with its own scope
scope: global
when: super-conductor || superconductor || conduct-all || (conductor && (adopt || sweep || heartbeat || scope || route || forward))
on: [UserPromptSubmit, AssistantIntent]
enforcement: hard
public: true
status: active
version: 4
created: 2026-11-19
updated: 2026-12-18
source: owner-directive
---

## Rule

Every `/super-conductor` run is one uniquely named conductor with its own profile, scope and state; conductors never share or touch each other's.

1. The profile is `personal/settings/super-conductors/<name>.yaml`, read and written only through `hq conductor registry`.
2. Startup reuses a saved conductor by name or sets up a new one through the skill's questionnaire, one card or picker per question. Handle decisions inline in the super-conductor window, or locally in a sub-session when configured (`stay_in_window`) or opted out (`local_decisions: true`). Never spawn a separate standalone decision session.
3. Each conductor has its own conduct link, heartbeat (its monitor description names the conductor), save file, decision queue, request ledger, overnight log, message-watch state, rendered prefs file and cursor. Two conductors never share any of them.
4. Two conductors may share a company when their scopes do not overlap.
5. A session is adopted by at most one conductor, recorded with `hq conductor registry claim`. Only the holder messages, sweeps, nudges, archives or reports on it.
6. An inbound item goes to the conductor whose scope matches (`hq conductor registry route --from <name>`). A conductor that sees an item outside its scope forwards it once to the owning conductor's session, starting `FORWARDED from <name>:`, and does not act on it. If the owner is in the asker's `scope.no_forward_to`, leave the item alone.
7. Never stop, re-arm or edit another conductor's heartbeat, link, profile, queue or save file.
8. A preference stated for one conductor goes to that conductor's profile. Only a preference for every conductor goes to `personal/settings/super-conductor.yaml`.
9. Every conductor binds a company project at `companies/<company>/projects/<slug>/` (profile field `project`, default `sc-<name>`). `LANES.md`, `prd.json` and `HANDOFF.md` live there. Heartbeats, cursors, queues and ledgers stay in `workspace/reports/conduct/`.

## Reference

The full text behind the Rule section above: procedure, commands, examples and edge cases.

1. Every `/super-conductor` run is one named conductor with a profile at `personal/settings/super-conductors/<name>.yaml`, read and written only through `hq conductor registry`. Names are unique.
2. Startup reuses a saved conductor by name, or sets up a new one through the skill's questionnaire (scope, when it may start sessions, which running sessions it adopts, cadence, channels and stats, where child sessions ask, areas it must not watch, project binding, then a name). Each question is one card or one picker. Decisions are handled inline in the super-conductor window (never spawn a separate standalone decision session), or locally inside a sub-session when configured (`stay_in_window`) or opted out (`local_decisions: true`).
3. Each conductor has its own conduct link, heartbeat (its monitor description names the conductor), save file, decision queue, request ledger, overnight log, message-watch state and rendered prefs file. Two conductors never share any of them, and never share a cursor.
4. Two conductors may share a company when their scopes do not overlap.
5. A session is adopted by at most one conductor, recorded with `hq conductor registry claim`. Only the holder messages, sweeps, nudges, archives or reports on it.
6. An inbound item goes to the conductor whose scope matches, found with `hq conductor registry route --from <name>`. A conductor that sees an item outside its scope forwards it once to the owning conductor's session, starting `FORWARDED from <name>:`, and does not act on it. When the owner is in the asker's `scope.no_forward_to`, the asker leaves the item alone, because that peer sweeps its own channels.
7. A conductor never stops, re-arms or edits another conductor's heartbeat, link, profile, queue or save file.
8. A preference the owner states for one conductor goes to that conductor's profile; only a preference for every conductor goes to the shared base file `personal/settings/super-conductor.yaml`.
9. Every named super-conductor binds a company-scoped project under `companies/<company>/projects/<slug>/` (recorded in its profile's `project` field, defaulting to `sc-<name>`). Local runtime state (heartbeats, cursors, queues, ledgers) stays in `workspace/reports/conduct/`, while the live lane roster (`LANES.md`), tracked work (`prd.json`), and takeover state (`HANDOFF.md`) live in the bound project so teammates and Outpost agents can inspect or take over the conductor via `/hq-sync` and `/delegate`.

## Rationale

Scoped conductors with one owner per session and per item avoid duplicate watching and hand relays between conductors.
