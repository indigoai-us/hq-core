---
type: reference
domain: [engineering, operations]
status: canonical
tags: [sync, size-limit, storage, placeholders, hq-cli, disk-space]
relates_to: [knowledge/public/hq-core/hq-sync-model.md, knowledge/public/hq-core/hq-cli-reference.md, knowledge/public/hq-core/quick-reference.md]
---

# Sync size limits, on-demand folders and placeholders

HQ sync uploads every file up to 5 GB. A size limit decides which files a
computer downloads straight away and which ones it gets as a small
placeholder that it fetches when someone opens it. Lowering the limit is how
you keep big files off a computer and how you cut the downloads a company
makes. This needs a current HQ (sync engine and `hq` CLI).

## The three rule layers

HQ works out the limit for each path. It checks these in order and uses the
first one that applies:

1. **This computer's limit.** Stored in `<hq_root>/.hq/sync-limit.json`. Set it
   with `hq sync limit 5MB` and clear it with `hq sync limit clear`. It only
   affects this computer.
2. **A folder rule.** Set by the company. When several folder rules match a
   path, the longest matching folder wins.
3. **The company limit.** The default the company sets for all its files.

If none of these is set, HQ uses the built-in limit of 50 MB. A limit can be
anywhere from 1 MB to 50 MB.

### On-demand folders

A folder rule with no size limit makes that folder on-demand. Every file in
it stays in the cloud until someone opens it. This computer's limit never
changes an on-demand folder.

### Who sets the rules

Company rules are set by an owner or admin:

| Command | Effect |
|---|---|
| `hq sync rules set-default <size>` | Set the company limit. |
| `hq sync rules mark <folder>` | Make a folder on-demand. |
| `hq sync rules mark <folder> --limit <size>` | Give a folder its own limit. |
| `hq sync rules unmark <folder>` | Remove a folder rule. |
| `hq sync rules reset` | Remove all company rules and go back to the built-in 50 MB. |

Anyone in the company can read the rules with `hq sync rules`. To see why one
path gets the limit it does, run `hq sync why <path>`. It names the layer that
decided. Every command here accepts `--json`.

## Placeholders

When a file is over the limit for its path, or sits in an on-demand folder,
and this computer has never held it, the file arrives as a placeholder named
`<name>.hqcloud`. The placeholder is small. It stands for the real file in
the vault. There is one placeholder per file.

To get the real file:

- run `hq storage fetch <placeholder>`, or
- double-click the placeholder in HQ Desktop.

## What a rule change does to files you already have

A rule change never removes a file that is already on a computer. The person
who uploaded a file keeps the real file. Lowering a limit only changes what
computers download from then on.

To free space on a computer, run `hq storage offload`. It replaces a local
file with its placeholder, and the file stays in the vault. Preview with
`--dry-run` first, then run it for real once you are happy with the list. Use
`hq storage fetch` to bring a file back later.

## Deletes

- Deletes sync at any size up to 5 GB.
- When a teammate deletes a file and your local copy is over 50 MB, HQ keeps
  your local copy.
- Deleting only a placeholder never deletes the file in the vault.

## Files that are never uploaded

New local files in these places are never uploaded, at any size:
`company-brief.md`, `ontology/`, `signals/`, `sources/` and `secrets/`. See [hq-sync-model.md](hq-sync-model.md) for the rest of the
upload rules.

## Saving disk space and cost

- To keep big files off one computer, lower this computer's limit, for
  example `hq sync limit 5MB`. Then run `hq storage offload` to free the space
  big files already take.
- To cut what every computer in a company downloads, lower the company limit
  with `hq sync rules set-default <size>`, or mark folders that hold big files
  as on-demand with `hq sync rules mark <folder>`.

A lower limit means fewer downloads. Files that nobody opens stay in the cloud
and are not downloaded to each computer.

## Related

- [hq-sync-model.md](hq-sync-model.md): vaults, sync modes, ignore rules and
  conflicts.
- [hq-cli-reference.md](hq-cli-reference.md): every `hq` command.
- Policy `hq-storage-for-file-size-limits`: what an agent recommends when work
  hits a size limit.
