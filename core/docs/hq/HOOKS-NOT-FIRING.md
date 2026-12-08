# HQ hooks not firing in some hosts

HQ safety, voice, and policy hooks live in the project's
`.claude/settings.json`. Claude Code terminal sessions and the desktop app
dispatch those command hooks. Some SDK hosts still silently run none of them,
even when that settings file is present and its shell scripts work when invoked
by hand.

When a host skips command-hook registrations for `SessionStart`,
`UserPromptSubmit`, `PreToolUse`, and `PostToolUse`, policy injection, per-turn
voice injection, secret detection, core-write and cross-company guards,
autocommit, and journal capture stay inactive. HQ cannot make a host dispatch a
hook event that the host does not implement. Do not assume the desktop app is
one of those hosts: it does dispatch PreToolUse and UserPromptSubmit. Verify
the current session instead of treating the warning as a reason not to ship a
guard.

HQ also mitigates a missing-dispatch host with a native import in
`.claude/CLAUDE.md`: `@personal-context.md`. The imported
`.claude/personal-context.md` is preserved by `/update-hq`, imports
`personal/CLAUDE.md`, carries the minimum secret, core-write, and
cross-company guidance, and warns directly in context when an SDK host may not
run hooks. It is not a mechanical security boundary. Use a host that
dispatches hooks, or host-side enforcement, for work that requires a
guaranteed block.

## Diagnose without relying on hooks

From the HQ root, run:

```bash
bash core/scripts/check-hq-hooks.sh --root "$PWD"
```

The checker confirms valid `.claude/settings.json` plus non-empty
`SessionStart` and `PreToolUse` command hooks, that every `$CLAUDE_PROJECT_DIR`
reference in those commands is quoted, and that the script each command actually
runs exists. It applies the same command scan to `.claude/settings.local.json`
when that optional overlay is present, since Claude Code loads its hooks too.
It fails when that overlay shadows the project hook dispatcher (rescue relocated the
shipped dispatcher). It is an ordinary shell command, so it works even when
every lifecycle hook is unavailable.

The scan splits each command the way `/bin/sh` would rather than matching text,
so it reports only the references the shell would really split, and it reads a
path through its closing quote so a directory name containing a space is named
in full. A path the command does not execute — a guarded optional hook, a data
argument, a file the hook writes at runtime — is not required to exist.

## An install path containing a space

Hook commands are executed by `/bin/sh`. An unquoted `$CLAUDE_PROJECT_DIR` is
word-split, so on a root such as `/Users/you/Documents/SENDER HQ` the shell
tries to execute `/Users/you/Documents/SENDER` and every hook fails with
`No such file or directory`. Those failures are non-blocking, so nothing is
surfaced in the session: policy injection, secret detection, the core-write and
cross-company guards, autocommit, and journal capture are all inactive while
the session looks normal.

Both `"$CLAUDE_PROJECT_DIR/..."` and `"${CLAUDE_PROJECT_DIR}/..."` are safe; only
an unquoted reference splits. The released `.claude/settings.json` quotes every
one of them. A settings file can still drift out of that shape through an old
install, a hand edit, a merge, or a hook added to
`.claude/settings.local.json`. The checker reports that condition by name and
says which file it came from. Restore shipped hook wiring first:

```bash
bash core/scripts/restore-hook-settings.sh
```

If `.claude/settings.json` itself is missing, the targeted rescue below restores
the released, quote-safe copy, then run the healer again so rescue cannot leave
empty hook arrays:

```bash
hq rescue -y --paths .claude
bash core/scripts/restore-hook-settings.sh
```

`.claude/settings.local.json` is machine-local: `core/core.yaml` excludes it
from the release payload and preserves it across updates, so a rescue will not
rewrite it. Quote any `$CLAUDE_PROJECT_DIR` reference in that overlay by hand.

After starting an actual Desktop or SDK session, verify that the policy trigger
was observed as well:

```bash
bash core/scripts/check-hq-hooks.sh --root "$PWD" --require-ledger
```

On a brand-new HQ root, run the first command before the ledger check: no
ledger exists until a session has had an opportunity to run. If the second
command prints `HQ runtime enforcement: NOT OBSERVED`, it has made the missing
dispatch loud without relying on a hook to run the diagnostic. On the desktop
app that usually means this session has not written the ledger yet, not that
hooks cannot fire.

An SDK host with the current session ID can make this conclusive for that
runtime rather than accepting a prior CLI session's evidence:

```bash
bash core/scripts/check-hq-hooks.sh --root "$PWD" --session-id "$SESSION_ID"
```

## Restore the released project settings

If the checker fails because hook arrays are empty or `settings.local.json`
carries legacy bash hook entries, restore wiring in place. This does not replace the
`.claude` tree and keeps machine-local permissions and `env` overrides:

```bash
bash core/scripts/restore-hook-settings.sh
bash core/scripts/check-hq-hooks.sh --root "$PWD"
```

If `.claude/settings.json` is missing, restore the release-owned `.claude` tree
and run the healer again (a rescue-only repair can empty the hook arrays):

```bash
hq rescue -y --paths .claude
bash core/scripts/restore-hook-settings.sh
bash core/scripts/check-hq-hooks.sh --root "$PWD"
```

`/update-hq` runs the healer and the postcheck automatically.

## Make Desktop and SDK load the project

In Claude Desktop, open the HQ root folder itself as the project. Do not launch
from a parent directory or an unrelated child directory; start a new session
after selecting the root.

For an SDK runtime, pass both values on every launch to load the native project
context:

```ts
const hqRoot = "/absolute/path/to/HQ";

query({
  prompt: "...",
  options: {
    cwd: hqRoot,
    settingSources: ["project"]
  }
});
```

`cwd: hqRoot` locates the project and `settingSources: ["project"]` permits
the runtime to load native project context such as the durable
`personal-context.md` import. Some SDK hosts still will not dispatch
command-hook events even with those options. Restart the session after changing
either value, then rerun the `--require-ledger` check; a `NOT OBSERVED` result
on an SDK host means use the desktop app, the terminal CLI, or host-side
enforcement for safety-critical work.

## Hooks running through the `hq-hook` native engine

Native registrations call the compiled `hq-hook` engine. The versioned binary
is installed under `~/.hq/bin/hq-hook/<version>/`, with a `stable` link.
Older checkouts may still contain compatibility scripts.

From the affected HQ checkout, run:

```bash
hq --version
hq doctor --only hook-engine
hq doctor
```

Compare the CLI version with the `requiresHqCli` value in `core/core.yaml`.
The focused Doctor check reports the pinned engine and checks the stable link
on native-only checkouts. Full Doctor checks host registrations. Inspect the
installed command for the affected event, then confirm the event through the
actual host. Record the host, operating system, CLI version and observed route.
The retired controls `HQ_HOOK_ENGINE=off`, `~/.hq/hook-engine.off`,
`HQ_CORE_NEXT=off`, and `~/.hq/state/core-next.off` have no effect on
native-only dispatch.

If host configuration files are missing entries, run `hq reindex`. If the
pinned binary itself is damaged, stop running hook processes and run
`hq core hook-engine-path --repair`.

## Windows: core files unreadable (`Permission denied`)

Git Bash `chmod` maps POSIX modes onto NTFS DENY ACEs. A subset of `core/`
files can then fail `bash`/`head`/`cat` with `Permission denied` while
`ls -la` still shows `-rw-r--r--`. `core/scripts/hook-lib.sh` in that state
aborts the hook gate, so every registered hook fails to dispatch.

If `bash core/scripts/check-hq-hooks.sh --help` itself is `Permission denied`,
reset ACLs first (does not source other core files):

```bash
bash core/scripts/repair-windows-core-acls.sh --root "$PWD"
```

Or from Command Prompt as the HQ owner:

```text
icacls core /reset /T /C /Q
icacls core /grant:r "%USERNAME%:(OI)(CI)(RX)" /T
```

Then rerun `bash core/scripts/check-hq-hooks.sh --root "$PWD"`.
