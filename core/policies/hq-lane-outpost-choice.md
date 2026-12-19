---
id: hq-lane-outpost-choice
title: Ask the user which personal Outpost runs a lane, with Auto and This machine as choices; never offer a company Outpost for a lane or session
when: outpost || outposts || placement || ((lane || lanes || runner || runners) && (remote || cloud || machine))
on: [UserPromptSubmit, AssistantIntent, PreToolUse]
enforcement: hard
tier: 2
version: 3
created: 2026-11-23
updated: 2026-12-18
public: true
---

## Rule

Before the first lane or session that could run on an Outpost, ask where it runs: a personal Outpost, Auto or This machine. Never offer a company Outpost.

Applies on every engine to any lane, session, build, PRD run or Remote Control work run remotely.

1. "The Outpost" means the user's personal Outpost (`hq outposts list --json`).
2. **Ask one structured question** when the work must outlive the session, the user mentioned an Outpost or remote work, or the user has a personal Outpost. Offer the personal Outposts by id, each labelled "personal", plus "Auto (use whatever has room)" and "This machine". Never list a company Outpost or call `hq outposts list --company <company>` to fill it. If the list fails or is empty, say so and offer This machine and Auto. `--loop` and `--remote-control` lanes run only on this machine: do not ask.
3. **A placement the user already named is used without asking.** If they said "the Outpost" and have more than one, ask which.
4. **A company Outpost runs a lane only when the user names it.** Warn in one line that it is built for scheduled jobs and may refuse lanes, then use `--company <company> --outpost <id>` if they confirm.
5. **Flags:** personal Outpost `--outpost <id>` (the id, not the name), Auto `--placement auto`, This machine `--placement local`.
6. **Remember the answer:** `bash core/scripts/hq-session.sh set lane_placement <value>` (`outpost:<id>`, `auto` or `local`). Ask again only when the user changes it or the saved Outpost refuses the lane.
7. **Never pick an Outpost silently.**
8. **If `--placement auto` is refused,** say so in one line and ask again with personal Outposts and This machine. If an Auto lane lands on a company Outpost, tell the user in one line.
9. **Unattended runs do not ask** and never pick a company Outpost. A lane started by another lane leaves the placement flag off. Overnight runs: see Reference.
10. A company Outpost is a job runner for scheduled company jobs. Offer or name one only for such a job or when the user names it.

## Reference

The full text behind the Rule section above: procedure, commands, examples and edge cases.

This is the one place that says how an agent chooses where a lane or session
runs. Skills and docs that start lanes link here instead of repeating it. It
applies to every engine, to every runner lane (`hq runners`, alias `hq lanes`),
and to any session, build, PRD run or Remote Control work the user wants to run
remotely.

There are two kinds of Outpost, and they do different jobs:

- A **personal Outpost** is a remote machine a person signs in to and runs
  sessions, lanes and projects on. List them with `hq outposts list --json`.
- A **company Outpost** is a job runner for a company's scheduled jobs
  (`hq outposts jobs`, `/schedule`). It is not a place to run sessions or
  lanes.

1. **"The Outpost" means the user's personal Outpost.** When the user says "the
   Outpost", "my Outpost", or asks whether work can run on the Outpost, answer
   with personal Outposts only.
2. **Ask before the first lane that could run on an Outpost.** When the work
   could run on an Outpost (it must outlive the session, the user mentioned an
   Outpost or remote work, or the user has a personal Outpost), ask one
   structured question (AskUserQuestion or the engine's equivalent) before
   starting the lane. Offer:
   - the user's personal Outposts from `hq outposts list --json`, by id, each
     labelled "personal". Do not label a personal Outpost with a company name;
   - "Auto (use whatever has room)";
   - "This machine".

   Never list a company Outpost in this question, and never call
   `hq outposts list --company <company>` to fill it. Auto is the one
   exception: hq-cli can still route an Auto lane to a company Outpost (see
   rule 8). When there are more
   choices than the question allows, offer Auto, This machine, and as many
   personal Outposts as fit, and let the user type another one.

   If `hq outposts list --json` fails or returns no rows, say so in one line
   and offer "This machine" (and Auto). Do not fall back to the company list.

   Do not ask for `--loop` or `--remote-control` lanes: hq-cli runs those only
   on this machine.
3. **If the user already named a placement in the request, use it without
   asking.** "On my Outpost", "on the Outpost", a personal Outpost id, "auto",
   or "locally" all count. "The Outpost" resolves to the user's personal
   Outpost; when the user has more than one, ask which.
4. **A company Outpost runs a lane only when the user names it.** If the user
   names a specific company Outpost for a lane, tell them in one line that
   company Outposts are built for scheduled jobs and may refuse lanes, then use
   it with `--company <company> --outpost <id>` if they confirm. Never offer
   one, suggest one, or pick one yourself.
5. **Create the lane with the matching flag:**

   | Choice | Flag |
   |---|---|
   | A personal Outpost | `--outpost <id>` |
   | Auto | `--placement auto` |
   | This machine | `--placement local` |

   Pass `--placement local` for This machine so the choice is explicit.
   `--outpost` takes the Outpost id from `hq outposts list --json`, not its
   name.
6. **Remember the answer for this session.** Store it with
   `bash core/scripts/hq-session.sh set lane_placement <value>`, where the
   value is `outpost:<id>`, `auto`, or `local`, and use it for later lanes in
   the same session without asking again. Turn `outpost:<id>` back into
   `--outpost <id>` (not `--placement outpost:<id>`). Ask again only when the
   user changes it or the saved Outpost refuses the lane.
7. **Never pick an Outpost silently.** Do not choose an Outpost unless the user
   chose it, named it, or chose Auto.
8. **When Auto is unavailable, say so.** `--placement auto` (like every
   `--placement` value other than `local`, and `--default-placement`) is behind
   a feature gate and can be refused. If `--placement auto` is refused, tell
   the user in one line and ask again with the personal Outposts and "This
   machine" as the options.

   Known gap: hq-cli's `--placement auto` can still place a lane on a company
   Outpost that the server marks ready for lanes. Until an hq-cli fix limits
   Auto to personal Outposts and this machine, offering Auto is a stopgap and
   the one way a lane can reach a company Outpost without the user naming it.
   If an Auto lane reports a company Outpost as its host, tell the user in
   one line.
9. **Unattended runs do not ask.** Overnight runs and lanes started by another
   lane have no person to ask. A lane started by another lane leaves the
   placement flag off, so it takes the parent's `--default-placement` (or runs
   on the parent's host when there is none). A conductor may pass the user's
   choice as `--default-placement` on lead lanes so their lanes follow it.
   Overnight runs use the placement written into the run definition, or the
   `lane_placement` session value when the run continues the same session, and
   otherwise run on the machine that starts them. None of them pick a company
   Outpost, except through Auto as rule 8 describes.
10. **Company Outposts are for scheduled company jobs.** Offer or name a
    company Outpost only when the work is a scheduled company job
    (`hq outposts jobs register`, `/schedule` with a company scope), or when
    the user names one. See `core/knowledge/public/hq-core/company-outposts.md`.

## Rationale

A personal Outpost is the machine a person remotes into to run sessions. A
company Outpost is a shared job runner. Version 1 of this rule listed both
kinds in the lane picker, and sessions answered "can we run this on the
Outpost" with company Outposts only. Outposts cost money, so the user still
decides where lanes run.
