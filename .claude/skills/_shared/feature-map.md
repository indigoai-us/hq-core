---
description: Shared feature map steps for /brainstorm, /prd and /deep-plan (scan before questions, records at PRD creation) and for /land and /hq-ship (record check before a PR merges).
---

# Feature Map: Shared Steps

A feature map is a company's list of what its product does, one record per
feature. Some companies keep one; most do not. These steps run only for a
company that has one.

## When this applies

Run the steps below only when a company is anchored and the folder
`companies/{co}/feature-map/features/` exists. Check once:

```bash
ls companies/{co}/feature-map/features/
```

If the folder is missing or empty, or no company is anchored, skip every step
in this file. Print nothing about the feature map, add no line to the scan
output, and do not add `featureIds` to any story.

Records live at `companies/{co}/feature-map/features/<area>/<id>.md`: YAML
frontmatter, then a short body. The company's own
`companies/{co}/feature-map/FORMAT.md` (and `README.md`, when present) defines
the fields and the editing rules. Read it before writing a record. Where it
differs from this file, the company's file wins.

## Scan (before any question)

Callers: `/brainstorm` Step 2, `/prd` Step 2, `/deep-plan` Step 2.

Search the records for features that already do the job or overlap it. Use 3
to 5 keyword variants of the idea: the noun, the verb, a synonym, the output
it produces.

- If a qmd collection covers the records folder (`qmd collection list` shows
  one whose path and mask include `companies/{co}/feature-map/features`), run
  `qmd query "<description keywords>" -c {collection} --json -n 10`. `qmd
  search` finds nothing for a word with a slash or a dot in it, so write
  paths and ids with spaces.
- Otherwise search the records folder directly, with the path given: Grep
  for each keyword with `path: companies/{co}/feature-map/features`. Never
  search from the HQ root.

For each hit, read the record's frontmatter only and take `id`, `name`,
`status`, and `merged_into` when the status is `retired`. Follow a
`merged_into` pointer to the record it names and list that one too. Drop
keyword-only matches.

List the hits in the caller's scan output, one line each:

```
- Feature map: {N} existing or overlapping
  - {id} | {name} | {status}
  - {id} | {name} | retired, merged into {merged_into}
```

With no hits, print `- Feature map: none matching`.

A hit that already does the job is an existing feature: the plan extends it
and does not create a second record for it. Carry the hit ids forward as
`{feature_map_hits}` for the records step.

## Records (at PRD creation)

Callers: `_shared/prd-finalize.md` Step 5.65, for `/prd`, `/deep-plan` and the
`/brainstorm` plan phase.

Each story that adds or changes a feature carries a `featureIds` list in
prd.json: the ids of the feature records it touches. A story that touches no
feature (test setup, an investigation, internal cleanup) leaves the key out or
sets `[]`.

For every id in a story's `featureIds`:

- **Existing feature** (a record with that id exists, usually from
  `{feature_map_hits}`): add the project id `{name}` to the field the company's
  FORMAT.md documents for linked projects (`projects` where the format has
  no other). Change no
  other field. Do not change the status of a record that is past `in-build`.
- **New feature** (no record has that id): create
  `companies/{co}/feature-map/features/<area>/<id>.md` following the company's
  FORMAT.md. Write the id, the name, the area, a one-line description of what
  the user gets, the project id, and the status: `idea` when no code is
  landing yet, `in-build` when the PRD's stories are about to build it. Pick
  the id by the company's id rule and confirm no record or alias already
  uses it.

Never invent paths or checks. On a new record leave the code paths empty
(`paths: []`) and write the checks field the way the company's FORMAT.md
writes "no checks yet". Do not write an owner, a repo, a surface or a
dependency that the PRD does not state. Do not write `last_check`.

Never write credentials, internal addresses or customer data into a record.

If a retired record covers the idea, do not reopen it. Use the record its
`merged_into` names, or create a new id.

If the company ships a record validator under
`companies/{co}/feature-map/tools/`, run it on the records this step wrote and
fix what it reports. Do not run any other tool there.

Report in the caller's Step 9 summary, one line per record:

```
Feature map:
  {id}: created ({status}) | project added
```

## Merge check (before a PR merges)

Callers: `/land` Step 1.5, `/hq-ship` Step 1.

Edit-time reminders only see files a session edits through its own tools in a
checkout the hook engine can name. They miss edits made through a shell, by a
worker, in a temp folder or on a teammate's machine, and they never see a
deleted file. This check reads the PR itself, so it covers all of those.

Resolve `{co}` from the repo's owning company. Run the check only when the
"When this applies" test passes for `{co}` and the `hq-builder` command is on
PATH. Otherwise skip it and print nothing.

```bash
hq-builder map audit --company {co} --pr {owner}/{repo}#{pr_number} --json
```

Run it from the HQ root. Read three lists from the result:

- `deleted_but_claimed`: files the PR deletes or renames away that a record
  still lists. This blocks the merge. Fix each record first (remove the path,
  or point it at the file's new home, following the company's FORMAT.md), then
  run the check again.
- `touched_features`: records that own files the PR changes. Read each record
  and compare it with the PR. If the PR changed what the record says (code
  paths, how a user reaches the feature, checks, status, the description),
  update the record now. If the record is still correct, leave it.
- `unclaimed_source`: changed source files no record owns. When they belong to
  a feature a touched record describes, add the folder or file to that record's
  paths. When they are a new feature, create a record with status `in-build`
  or `live`. Skip tests, fixtures and generated files the list still shows.

Never invent paths or checks, and never write a check result for a run that
did not happen. After editing records, run the company's record validator and
index build when its README names them.

The check never asks the user a question. A failed or missing audit command is
not a reason to hold a PR: print the one line below and continue.

Report one line per record in the caller's summary:

```
Feature map:
  {id}: record updated | no change needed: {reason} | path removed ({file})
  merge check skipped: {reason}
```
