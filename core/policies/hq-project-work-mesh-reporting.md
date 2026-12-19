---
id: hq-project-work-mesh-reporting
title: Report Active Project Work To The HQ Work Mesh
when: project || prd || run-project || execute-task || startwork
on: [UserPromptSubmit, AssistantIntent, PreToolUse]
enforcement: hard
public: true
version: 5
created: 2026-07-05
updated: 2026-12-18
source: work-mesh-live US-010
tags: [projects, collaboration, work-mesh, mqtt, hq-pro]
---

## Rule

Work Mesh presence and per-turn activity are automatic: never call the deleted `core/scripts/work-mesh.sh`, and never invent a company or project.

1. **Automatic, do nothing.** Hooks and `hq daemon` record session and turn start and end, resolve context binding, and own channel cards and presence.
2. **Register an approved project explicitly.** Presence hooks do not create a project or verify its channel. After planning creates the company Board view, follow the authenticated registration in `core/skills/work-mesh/SKILL.md`, keeping the exact canonical project ID and resolved tenant. Report success only with both the returned `threadId` and `channelId` and verified channel access. A failed registration is incomplete even when presence or a Board note succeeded.
3. **Manual signals use the CLI only:**
   ```bash
   hq mesh session task-status --session-id <sid> --enqueue --seq <n> --task-id <id> --status queued|in_progress|review|done
   hq mesh session blocked --session-id <sid> --enqueue --seq <n> --reason "<short reason>"
   hq mesh session note --session-id <sid> --enqueue --seq <n> --summary "<280 chars max>"
   ```
4. **Clarification.** When additionalContext asks for a Work Mesh clarification, ask once with the exact stable options (Claude Code `AskUserQuestion`, Codex `request_user_input`), then run `hq mesh context organize --session <sid> --decision <id> --option <id>`. With more than 4 options, page 3 options plus "More options" and keep the option ids unchanged. Grok and Antigravity get no question by hook: run `hq mesh context organize` yourself, and on Antigravity report state by hand with the commands in 3. For a create option, append `--create-project '<approved title>'` or `--create-task '<approved title>'`.
5. **Never create a project from a hook or a guessed prompt token.** Leave the session `unresolved` rather than invent a tenant or project.

## Reference

The full text behind the Rule section above: procedure, commands, examples and edge cases.

Presence and per-turn activity are **automatic** (US-010 enqueue-only hooks +
`hq daemon`). Agents MUST NOT call the deleted `core/scripts/work-mesh.sh`
helper. Do not invent companies or projects from prompt text.

### Automatic (do nothing)

- Session start / turn start / turn end / session end are written by hooks to
  `~/.hq/work-mesh/spool.jsonl`.
- Context binding is resolved by `hq mesh context reconcile` (spawned once at
  SessionStart) and organized via `hq mesh context organize` when clarification
  is required.
- Channel cards and presence are owned by the daemon + server.

### Register an approved project

Presence hooks do not create project genesis or verify channel creation. After
planning creates the company Board view, follow the explicit authenticated
registration operation in `core/skills/work-mesh/SKILL.md`, preserving the exact
canonical project ID and resolved tenant. Report success only with both returned
`threadId` and `channelId` and verified channel access. A failed registration is
incomplete even when automatic presence or a Board note succeeds.

### Manual activity verbs only

When the agent must record a discrete Board/task signal, use the CLI:

```bash
hq mesh session task-status --session-id <sid> --enqueue --seq <n> --task-id <id> --status queued|in_progress|review|done
hq mesh session blocked --session-id <sid> --enqueue --seq <n> --reason "<short reason>"
hq mesh session note --session-id <sid> --enqueue --seq <n> --summary "<<=280 chars>"
```

(`--story` is accepted as an ingress alias of `--task-id` where the CLI allows it.)

### Clarification

If additionalContext instructs a Work Mesh clarification:

- Claude Code: ask once via `AskUserQuestion` with the **exact stable options**,
  then `hq mesh context organize --session <sid> --decision <id> --option <id>`.
  `AskUserQuestion` takes 2 to 4 options per question. With more than 4, ask in
  pages of 3 options plus a "More options" entry; keep the option ids unchanged.
- Codex: ask once via `request_user_input` with the same options, then organize.
- Grok: run `hq mesh context organize` (no hook can put a question to you).
- Google Antigravity: HQ hooks are not wired yet, so no clarification arrives
  by hook. Report state by hand with `hq mesh session task-status|blocked|note
  --enqueue` and run `hq mesh context organize` when you need to file work.

For create options, append `--create-project '<approved project title>'` or
`--create-task '<approved task title>'` to organize. Reuse an approved title, or
obtain it before submission. Existing project/task selections need neither flag.

Never create a project from a hook or from a guessed prompt token. Prefer
leaving the session `unresolved` over inventing a tenant or project.

`HQ_WORK_MESH_DISABLED=1` or `HQ_DISABLED_HOOKS` containing `work-mesh` /
`work-mesh-live` disables the live hooks.
