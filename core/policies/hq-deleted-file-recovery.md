---
id: hq-deleted-file-recovery
title: Recover deleted HQ files with hq-cli
when: undelete || (quarantine && (file || files || scope || scope-quarantine)) || (files && (versions || restore)) || ((recover || recovery || restore || restored || restoring || retrieve) && (deleted || delete || lost || vault || versions)) || (deleted && (bring || undo || gone))
on: [UserPromptSubmit, PreToolUse]
enforcement: hard
tier: 1
version: 5
created: 2026-09-26
updated: 2026-12-22
source: owner-request
public: true
---

## Rule

To recover a specific deleted HQ file, follow this procedure, and confirm its exact path and owner before any vault request.

1. This is for one specific HQ file. Do not use it for ordinary Git operations or unrelated file deletion.
2. Keep user-controlled values out of shell source. Read each exact key into a shell variable without evaluating it and pass it as one quoted argument (`"$key"`). Quote the company slug and HQ root the same way. Never paste a raw vault key into a command, and never use a wildcard.
3. Use only the exact company or personal vault that owns the file. A restore writes data and can replace current content. Before restoring, confirm with the user the target scope, exact key, content version and local destination.
4. List versions with `hq files --company "$company" versions "$key"`, or `hq files versions "$key" --personal`. A delete marker is not a content version.
5. Restore after the user approves the write: `hq files --company "$company" restore "$key" --version-id "$version"`, or `hq files restore "$key" --personal --version-id "$version"`. Omit `--version-id` to undelete the exact key. Do not add `--yes` unless the user approved this exact overwrite.
6. After a company restore, confirm the local destination is correct and can be overwritten, then run `hq files --company "$company" get "$key" --hq-root "$hq_root"`. Verify the file exists and inspect its contents.
7. The released hq-cli cannot restore from the Desktop local git mirror, list or restore scope-quarantined files (`<HQ>/.hq/scope-quarantine/`), or materialize a personal-vault file locally. For any of these, stop and ask the HQ maintainer for an approved procedure. Do not substitute a shell, Git, copy or sync workaround.
8. If the company, key, version or local destination is unclear, stop and ask the owner.
9. With safe deletes on, a file deleted locally is still in the vault. Check with `hq sync off --list` and bring it back with `hq sync on "$path"`. Undo a vault delete made with `hq files delete` from `hq sync activity --batches`, then `hq sync undo`. See "Off this device (safe deletes)" below.

## Reference

The full text behind the Rule section above: procedure, commands, examples and edge cases.

Use this procedure only to recover a specific HQ file. Confirm its exact path and owner before any vault request. Do not use it for ordinary Git operations or unrelated file deletion.

Keep user-controlled values out of shell source. Read each exact key into a shell variable without evaluating it, then pass it as one quoted argument, such as `"$key"`. Quote the company slug and local HQ root the same way. Do not paste a raw vault key into a command.

The hq-cli 5.224.0 help output confirms the `hq files` options and the `hq files versions`, `hq files restore` and `hq files get` forms used below. `hq daemon sync status --local` needs hq-cli 5.345.220 or later.

### Off this device (safe deletes)

Safe deletes is switched on per company. When it is on, deleting a synced file on this machine only takes it off this device. The vault copy stays, teammates keep theirs, and sync does not bring the file back here. This holds for every delete method and every role. The exception is a machine where `hq sync deletes status` shows deletes on, which is the default for hosted agents and Outposts: a local delete there also deletes from the vault.

To see what is not syncing to this machine and why, run:

```sh
hq sync off --list
```

To bring a path back to this machine, run:

```sh
hq sync on "$path"
```

A delete made with `hq files delete` removes the file from the vault for everyone. It is logged as one batch. To undo it, find the batch with `hq sync activity --batches`, then run `hq sync undo "$batch_id" --actor "$uid"`, or `hq sync undo "$event_id" --event` for a single event. Confirm the batch or event with the user before undoing.

### Local mirror history

The released hq-cli has no command to inspect the Desktop local git mirror or restore a deleted local file from its history. Stop and ask the HQ maintainer for an approved recovery procedure. Do not substitute a shell or Git command here.

### Scope quarantine

A scope shrink can leave a file under `<HQ>/.hq/scope-quarantine/<journalSlug>/` while removing it from the sync journal. Run `hq daemon sync status --local --hq-root "$hq_root"` to check the local journal summary. This command does not list quarantined files or restore them. The released hq-cli has no command for either task. Stop and ask the HQ maintainer for an approved recovery procedure.

### Vault version history

Use only the exact company or personal vault that owns the file. A vault restore writes data and can replace current content. Confirm the target scope, exact key, selected content version, and local destination with the user before restoring. Do not use a wildcard.

For a company file, list its history with:

```sh
hq files --company "$company" versions "$key"
```

For a file in your personal vault, use:

```sh
hq files versions "$key" --personal
```

Choose a content version from the output. A delete marker is not a content version. To restore that version, run the matching command after the user approves the write:

```sh
hq files --company "$company" restore "$key" --version-id "$version"
```

```sh
hq files restore "$key" --personal --version-id "$version"
```

To undelete the exact key without selecting a prior version, omit `--version-id` from the matching restore command. The CLI prompts before restoring. Do not add `--yes` unless the user has approved this exact overwrite.

After restoring a company file, materialize the exact key into the local HQ tree with:

```sh
hq files --company "$company" get "$key" --hq-root "$hq_root"
```

Before running `get`, confirm its exact local destination is correct and can be overwritten. It writes the file under `<HQ>/companies/<company>/<path>` and pins it so a scoped sync keeps it. Verify that the restored file exists at that path and inspect its contents.

`hq files get` supports company files only. The released CLI has no corresponding personal-vault materialization command. If a personal-vault restore must also recreate a missing local file, stop and ask the HQ maintainer for an approved procedure. Do not substitute a shell, Git, copy, or sync workaround.

If the company, key, version, or local destination is unclear, stop and ask the owner before continuing.
