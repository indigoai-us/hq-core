---
type: reference
domain: [operations]
status: canonical
tags: [people, registry, dm, directory]
relates_to:
  - core/knowledge/public/hq-core/ontology-local-spec.md
---

# People registry

The people registry is the list of people in one company. Agents use it to see names, nicknames, and handles. They do not use it to guess who receives a message. `hq who` does that.

## Where it lives

`companies/<co>/people/registry.yaml`

The file is generated. Do not hand-edit it.

## How it is built

```bash
hq people sync [--company <slug>] [--dry-run] [--json]
```

`--company` selects the company. Without it, the command uses the active company. `--dry-run` prints what it would write. `--json` prints machine-readable output.

The command builds the file from two sources:

1. Live company membership.
2. The hand-edited record for each person, `companies/<co>/people/<slug>/meta.yaml`.

Humans edit `meta.yaml` only. Fields:

- `name`
- `slug`
- `email` — the account to DM
- `handles.slack`
- `handles.github`
- `handles.linear`
- `handles.hq_person_uid`
- `aliases`
- `other_addresses[]` — each item has `address`, `purpose`, and `hq_account`

A missing `meta.yaml` does not drop the person. The row is still written from membership, with `record: missing`.

Each registry row has:

- `name`
- `slug`
- `kind`
- `role`
- `dm` — `personUid` and `email` (the account to message)
- `emails`
- `aliases`
- `handles`
- `otherAccounts` — accounts that must never be messaged
- `record` — `present` or `missing`

The file also lists `ambiguousFirstNames`. Those first names match more than one person.

## How agents use it

Always resolve a person with `hq who`. `hq who <name>` and `hq dm <name>` use the same matcher. An ambiguous name is refused. The command lists the candidates.

When `hq who` refuses, show those candidates and ask the user. Never pick one.

When the registry file is present, read it for names, nicknames, and handles. Do not send a message to an address you found only in that file. `hq who` is the resolver.

Never DM a uid listed in `otherAccounts`.

The registry stays inside one company. `hq people sync --company <slug>` writes only that company's file. `hq who` matches one company's membership. Do not read another company's registry to fill a gap.

Model-extracted ontology person entities are never a source for this registry. Do not add, match, or correct rows from `companies/<co>/ontology/entities/person/`.

## Resource registry

The company resource registry under `companies/<co>/registry/` is a different index for the same company. Humans keep one YAML record per infrastructure item in `registry/resources/`, and a generated `registry.yaml` is the index they do not edit by hand. The people registry follows that same split: humans edit the per-person `meta.yaml`, and `hq people sync` writes the generated `people/registry.yaml`. One lists repos, apps, and services. The other lists people. Neither one is filled from ontology entities.
