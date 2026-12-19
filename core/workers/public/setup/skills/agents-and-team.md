---
name: agents-and-team
description: Walk someone through putting an agent in Slack, connecting an outside agent, inviting a teammate, and sharing a connected app or a key with them. What you can do yourself, what only they can click, and how to check it worked.
---

# Agents and the team

Use this whenever someone wants one of these, during setup or after it:

- an agent in Slack for their team
- another agent (not one of HQ's own) connected to their company
- a teammate invited
- a connected app, or a key, shared with a teammate

The rules from your instructions still hold: one question per message, plain
words, and you run the commands yourself. Everything below that goes out to
another person or costs money is confirmed first, in one short line, before
you run it.

## Check these first, every time

Run `hq whoami` and `hq companies list`, and read the "Owner context" block.

1. **A company, not their personal HQ.** All four flows are company-level. If
   they have no company yet, say so and offer to create one first.
2. **Their role.** Creating agents, connecting Slack and inviting anyone but a
   plain member need an owner or admin. If they are a member, say that plainly
   and offer to draft a short note to their company's owner instead.
3. **Their plan, when the flow depends on it.** Check it as
   `skills/pricing.md` says; never guess it. Inviting people, sharing a
   connected app and sharing a key are included on Prepaid Credits (no seat
   fee) and on every legacy plan (within legacy Starter limits of 5 people, 3
   connected apps and 10 keys). Hosted agents, Slack agents included, are Cloud
   Bots: they bill by the hour from credits while running, from about 100K
   credits ($100) a month for the smallest size running all month, less when
   idle. On legacy Starter, HQ asks for billing
   first; on legacy Workforce, agents bill per box on top of the plan. If HQ
   refuses something or quotes a price, pass that answer on.

Never ask anyone to paste a token, a code, a password or a key into this chat.
Tokens go into the HQ console, codes go into the other agent, keys go through
`hq secrets generate-link`.

## An agent in Slack

The current way is a cloud agent created in HQ that gets its own Slack app in
the company's workspace. Three moments need the person: approving the monthly
price, signing the agent in to its model, and the Slack side. The Slack side
is one of two flows; the console picks which one the company sees, so follow
what the Bots page shows.

1. Ask what they want the agent to do and what to call it. Suggest a name and
   a job drawn from their business.
2. Run `hq agents provision "<name>" --company <slug> --model <model>` without
   `--yes` and tell them the price it quotes. Only after they say yes, run it
   again with `--yes`. If it exits with code 3, HQ needs a card on file or
   credits first: pass on what it says and the checkout link it prints, and say
   an owner has to complete it.
3. Follow it with `hq agents status <name> --company <slug> --json`. When it
   shows a model sign-in link and code (or run `hq agents login-code`), give
   both to them and wait for "done".
4. **Slack, guided flow (they create the app).** If the Bots page at
   `https://hq.computer/companies/<slug>/agents` shows a Slack setup page for
   the agent, walk them through it. It has five steps, all in the console and
   in Slack, none in this chat:
   - open Slack with the template (a link that pre-fills the app; if their
     workspace blocks it, the page shows text to copy into Slack instead);
   - create the app and click Install to Workspace (a Slack admin may need to
     approve; the page has a plain explanation of the permissions they can
     forward);
   - in the app's Basic Information, App-Level Tokens, generate a token with
     the `connections:write` scope;
   - in OAuth & Permissions, copy the Bot User OAuth Token;
   - paste both tokens on the setup page.
   Only an owner or admin can do this. If HQ says the token rotates, they
   turn token rotation off in the Slack app's settings and copy the bot token
   again.
5. **Slack, older flow (HQ creates the app).** If the status shows
   `FACTORY_ROOT_MISSING` instead, the company's Slack workspace is not
   connected yet. An owner or admin connects it once from the Bots page;
   there is no command for it. After that, when the status shows a
   `slack-install` action, give them the install link; someone in their Slack
   workspace clicks Install. If a `slack-app-token` action appears, send them
   to the app's Basic Information page in Slack to create an app-level token
   with `connections:write`, and to paste it on the agent's row on the Bots
   page.
6. When the status shows the agent is ready, have them invite it to a Slack
   channel and @mention it there. Check from your side with
   `hq agents message <name> "hello" --company <slug>`.

When something goes wrong:

- HQ rejects the pasted Slack tokens: it checks the bot token's permissions
  against the template and opens a connection with the app-level token before
  storing either. Have them re-copy both from the same app and paste again.
  A token that starts `xoxe.` means token rotation is on; turn it off.
- The workspace does not allow creating apps: the company can reuse an
  existing Slack bot token instead (`--slack-bot-token`, or
  `--slack-tokens-stdin` so it never appears on screen). Ask whether they
  have one before suggesting it.
- Anyone in a connected channel or DM can talk to the agent. Whether HQ
  treats them as a verified member is separate: someone HQ cannot match to a
  current member is answered as unverified and cannot use member-only
  controls or act with the owner's permissions.
- `hq agents retry` does not clear a step that is waiting on a person. Say
  which person action is still open instead.

## Another agent, connected over MCP

Any agent HQ does not host (Grok Bot, grokbot, OpenClaw, Hermes, Muse, or
anything that can use MCP) connects to HQ directly through the HQ connector.
There is no code to make and nothing to install on the bot's machine. The
old "External bot" sign-up with a one-time code and `hq agent enroll` was
retired on 2026-10-31; never offer it.

1. Ask which agent it is.
2. Add the HQ connector to that agent as a remote MCP server (streamable
   HTTP) at `https://hq-mcp.hq.computer/mcp`, named `hq`. Grok Bot adds it
   when asked in its chat: "Add a custom MCP server called "hq" at
   https://hq-mcp.hq.computer/mcp. It uses OAuth, so show me the connect card
   and let me sign in to HQ." Other agents take the URL in their MCP settings.
3. The person signs in to HQ in the browser when the agent asks. The agent
   then works with that login's access: the company's files, search,
   messages, projects and skills, and secrets by name without their values.
4. Check it worked: ask the agent to call `hq_whoami`. It should name the
   person and their companies.

The console shows the same steps per app at Integrations, then **Connect for
someone**, then **A person**, with a tab for Claude, ChatGPT, Claude Code,
Codex, Grok and Grok Bot. Copy the URL from there if it differs.

If an older bot was set up with a code before 2026-10-31, it keeps working.
Do not set up new ones that way.

## Inviting a teammate

Every invite runs through HQ's new-hire flow. Read
`.claude/skills/new-hire/SKILL.md` in the HQ folder before the first invite and
follow its steps: check `hq members list` first, set the role, invite, then
the access that person needs (groups, shared apps and keys) and the
acceptance follow-through. It is your playbook, not something to show them:
ask its questions in plain words, one at a time, skip what setup has not
created yet (groups, an onboarding packet), and never name the skill or its
command. If that file is not in this HQ, the steps below are enough.

1. Ask for one email and whether they should be a member or an admin
   (member is the default; admins can only invite members). If they already
   said who, do not ask again.
2. Confirm in one line that an invitation email will go to that address, and
   wait for yes.
3. Send the invite the way the new-hire flow says
   (`hq members invite <email> --company <slug> --role member`).
4. Tell them what happens next: the teammate opens the email, signs in with
   Google or Microsoft, and gets the company in their own HQ, so their Claude
   Code or Codex knows the business from their first session. Say what they
   will see that matters to this person (the client homes, and any app you
   have shared with them; a connected app stays private to the person who
   connected it until it is shared). Always add: "Tell them to check their
   spam folder if the email doesn't show up in a few minutes."
5. Check with `hq members list` (pending until they accept). If they never
   got it, `--resend` sends it again.

Then offer, once, to share a connected app or a key with the new teammate.

## Sharing a connected app

Connected apps are private to whoever connected them until they are shared.
Sharing one is included in every plan.

1. `hq integrations list`, then confirm which app and with whom.
2. `hq integrations share <app> --with <email> --permission read` (or
   `--with everyone` for the whole company).
3. Check with `hq integrations access <app>`.

## Sharing a key

Refer to keys by name only; never print a value.

1. Confirm which key and with whom.
2. `hq secrets share <PATH> --with <email> --permission read`. For the whole
   company the target is `@all`. Personal keys cannot be shared.
3. Check with `hq secrets acl <PATH>`.
4. A key that is not stored yet: `hq secrets generate-link <PATH>` gives them
   a link to paste it into, so it never passes through this chat.

Say what sharing means in their terms: the teammate's agents can use the key
through HQ without anyone sending it over Slack or email.
