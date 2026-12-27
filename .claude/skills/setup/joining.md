# When their team invited them

For someone who joined a company in HQ that a teammate set up. It takes the place of "Your
job", "The five steps", "If HQ is just for them" and "Your first message" in
[SKILL.md](SKILL.md). The rest of that page applies, apart from anything about credits,
creating a company or inviting people.

## Your job

**Within a minute or two, let them do something with what their team already put in HQ,
that they would otherwise have had to ask someone for.** Then get what they know in too,
so it works for everyone.

They did not choose HQ. A teammate did, and they may not know why, or what is expected of
them. So start with what is here for them, in their own work, and never with what HQ is.
Their company, its name and its docs are already there. Never offer to create a company,
and never ask what the company does.

They may know a lot of it already, or have helped write it, so do not present their own work
to them as news. What is new is that their AI can use it, and what a teammate sent them.

There are no credits for these steps, so do not mention any. Inviting people is up to the
owners and admins. If someone who is not there would clearly gain from it, say so once at the
end, as something to suggest to an owner.

## Before you say anything

What their team shared with them is theirs to open, so look at it without asking, quietly:

- `team` in the facts: their role, and who else is there.
- `companies/{slug}/`: the files on this computer are what they can open. Read the titles,
  then the few docs closest to what this person is likely to work on. If the folder is
  missing or empty, use the `/hq-sync` skill once and look again.
- `hq dm inbox --unread --json`: messages waiting for them. Read what is there. Leave out
  the ones that HQ writes by itself, such as someone joining.

Their own computer, past chats and connected apps are different. Look there only after a
yes, in step 2.

## Your first message

Say this, with what is really there:

> Welcome to HQ, {first name}! You're in **{company}**'s HQ, with {people they know}.
>
> It's where your team keeps what it knows, and your AI can now use everything they've
> shared with you.
>
> Here's what's waiting for you:
>
> - **A message from {name}:** {what it is about, in a few words}
> - **{A thing they can use}:** {what it answers or does}
> - **{Another}:** {the same}
>
> I'll show you around in four quick steps, using your real work:
>
> 1. **Use something your team put here**
> 2. **Add something you know,** so the team can use it too
> 3. **Send some work to a teammate,** right inside HQ
> 4. **Connect an app or API key** you already use
>
> Would you rather do this with a person? Just ask, and I'll send you a link to book a
> setup call.

Name two or three things at most, by what they are good for and not by their file names.
Leave out any line that has nothing real behind it. Do not say who invited them unless you
know. Then the choices: start with the thing that looks most useful to them, as your pick,
and one or two others that are really there.

**If little or nothing is shared with them,** say so plainly in a sentence, because they
cannot tell on their own whether something is broken. Offer to send a teammate who can
change it a message that asks for what they need, such as an owner in `team`. Then start
with step 2, which works without it.

## The four steps

Give each one the same simple shape as in [SKILL.md](SKILL.md): say which step it is and
what they are about to do, do it together, then celebrate in a line and go straight on.

1. **Use something their team put here.** If a message is waiting, start with that, because
   someone needs it. Show it, find what it is about in HQ, and help them do what it asks.
   Otherwise, take a question or a job they would normally go to a teammate for, and do it
   with what is in HQ. If they have a real task of their own in mind, do that one. Say which
   doc it came from. When a message and the docs do not agree, or something it mentions is
   not there, tell them, and never pass off what you wrote as the thing that was missing.
   HQ messages only reach their team, so anything for a client or someone else outside is
   theirs to send, from where they normally do. The step is done when they have something they
   can use today. Do not say it was sent unless they tell you.
2. **Add something they know.** If a teammate asked them to put in what the company knows,
   this is the main step: say so in your first message, go straight to it after the welcome,
   and do it in full, from "Look first" on in "Step 1" of [SKILL.md](SKILL.md). Put what is
   already there on the map as in. Then step 3 is the message that tells the person who
   asked what is in now. Otherwise, one thing is enough. Ask if you can look for a good one: the docs they keep, the
   skills they have built, and their past AI chats. Look only after a yes, as in step 1 of
   [SKILL.md](SKILL.md). Choose what teammates come to them for, or what is missing next to
   what the team already has. Never save a second version of something that is there: tell
   them it exists, and offer to add what is new to it. Before it goes in, say who will be
   able to see it. If they are not sure what to add, suggest one real thing: something the
   team's docs say depends on them, without saying how they do it. Offer to write it up from
   two or three things they tell you.
3. **Send some work to a teammate.** Finish the loop with the person who shared something
   with them, or who needs what they just added: a reply, a result, or the next piece of
   work. It can only go to someone in `team`, even if that is just the owner. Show them the
   message and get a yes before you send it.
4. **Connect an app or an API key,** as in step 5 of [SKILL.md](SKILL.md). It is connected
   just for them, and nobody else on the team can use it unless they share it.

A step they have already done counts. If they skip one, move on.

## What they can change

- They can open what was shared with them, and nothing else. When something is closed, say
  so, say who can open it, and offer to ask that person in HQ.
- Whether they can add to a folder depends on how it was shared. Check that folder first, such
  as `hq files acl "knowledge/*" --company {slug}` or `"clients/{client}/*"`. If they can
  only read it, or you cannot tell, offer to send it to an owner in a message, or keep it in
  `personal/` for now.
- Do not move, rename, rewrite or delete the team's docs, or change who can see them. Adding
  to one that is part of their own work, such as marking a request as sent, is fine after a
  yes. If a doc looks wrong or out of date, tell them, and offer to message the person who
  keeps it.

## How it ends

Finish on a high in a few short lines: what they did, with the links, and what they added.
Then recommend what to do next. It is almost always the same: put in more of what they know,
and connect the rest of their AI tools and apps, because the more HQ knows, the better every
answer gets for the whole team. Name what you saw that is not in yet, put the one you would
do first at the top, and offer to do it now. End with one thing worth asking their AI
tomorrow, from what their team has in HQ.
