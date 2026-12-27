---
id: hq-offer-conductor-room-on-new-project
title: Offer Project Super-Conductor Room On New Project Creation
when: project || prd || deep-plan || new-project
on: [UserPromptSubmit, AssistantIntent]
enforcement: soft
public: true
version: 1
created: 2026-12-21
updated: 2026-12-21
source: core project-creation workflow
tags: [projects, super-conductor, collaboration, prd, rooms]
---

## Rule

Whenever a new project is created under `companies/{co}/projects/{slug}/` for a cloud-backed company — whether through `/prd`, `/deep-plan`, or an ad-hoc request to scaffold a project — ask the user once if they want to turn it into a Project Super-Conductor room.

1. **Skip silently** when no company `{co}` is bound, the company is not cloud-backed (no `companies/{co}/.company-uid` and no `cloud_uid` in `companies/manifest.yaml`), `companies/{co}/projects/{slug}/conductor.yaml` already exists, or the session is running unattended (headless/subagent/cron).
2. **Ask one structured picker** using the host's decision tool (`AskUserQuestion` in Claude Code, `ask_question` in Antigravity, `request_user_input` in Codex, or numbered choices in Grok):
   - `"Turn **{slug}** into a Project Super-Conductor room?"`
   - Options:
     - `Yes — shared room with specific teammates`
     - `Yes — shared room with the whole team`
     - `Yes — private conductor room (just me)`
     - `No — keep as a standard project`
3. **Promote with one command on approval:**
   - Specific teammates: list active members with `hq members --company {co} list` (or use the people the user already named) and run `hq conductor promote --company {co} --project {slug} --title "{title}" --share <target>... --co-pilot --yes --json`.
   - Whole team: run `hq conductor promote --company {co} --project {slug} --title "{title}" --share-team --co-pilot --yes --json`.
   - Private: run `hq conductor promote --company {co} --project {slug} --title "{title}" --yes --json`.
4. **Verify before reporting:** confirm `conductor.yaml` exists, and for shared rooms verify `sharedRoom.channelId` is non-empty and `projectionSynced: true`. Never claim a room is live if promotion failed.

## Reference

`/prd` and `/deep-plan` implement this offer directly in `.claude/skills/_shared/prd-finalize.md` (Step 8.7). This policy ensures ad-hoc project creation outside those skills follows the exact same one-question prompt and `hq conductor promote` path so users do not end up with an unpromoted project folder when they expected a shared Project Super-Conductor room in HQ Desktop Messages.
