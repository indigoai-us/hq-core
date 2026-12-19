---
id: hq-pnpm-min-release-age-supply-chain
title: Use pnpm with minimumReleaseAge=1440 — block raw npm/yarn install of fresh packages
when: install
on: [PreToolUse]
enforcement: hard
public: true
version: 3
created: 2026-05-12
updated: 2026-12-18
source: incident-response
learned_from: npm-supply-chain-leak-2026-05-12
---

## Rule

Install JavaScript packages with `pnpm` and `minimumReleaseAge: 1440`; raw `npm install <pkg>`, `yarn add` and `bun add` are blocked.

1. **Use `pnpm`** for JavaScript dependencies wherever practical. npm and yarn cannot gate on release age.
2. **Set `minimumReleaseAge: 1440`** (minutes, 24 hours) in the repo `.npmrc` (`minimum-release-age=1440`), the root `pnpm-workspace.yaml` (`minimumReleaseAge: 1440`), or per call: `pnpm add <pkg> --config.minimumReleaseAge=1440`. In a repo not managed by pnpm, also pass `--config.node-linker=hoisted`.
3. **Blocked:** `npm install <pkg>`, `npm i <pkg>`, `yarn add <pkg>`, `bun install <pkg>`, `bun add <pkg>`. Switch to `pnpm`. Allowed: `npm install` / `npm ci` with no package argument (lockfile hydration only).
4. **Blocked:** `pnpm install <pkg>` / `pnpm add <pkg>` when no release-age gate is configured in a `.npmrc` walking up from the cwd, the root `pnpm-workspace.yaml`, the env var `npm_config_minimum_release_age`, or the command itself.
5. **CI inherits the gate.** Any CI install step that runs `pnpm install` must commit `.npmrc` with `minimum-release-age=1440` or pass `--config.minimumReleaseAge=1440`.
6. **Emergency bypass:** `HQ_ALLOW_UNSAFE_INSTALL=1` in the environment of the Claude Code process (`env` in `.claude/settings.local.json`, or `export` before launch). An inline prefix on the install command does not reach the hook. It is session-scoped: remove it once the install is done. Each use is audited. Use it only when you have read the release notes, trust the maintainer, and independently verified the version is at least 24 hours old.

Pinned global CLI installs listed in `core/scripts/install-deps.allow` and the trusted first-party scope are handled separately: Reference below.

## Reference

The full text behind the Rule section above: procedure, commands, examples and edge cases.

1. **Use `pnpm` for JavaScript dependency management** wherever practical. npm and yarn do not support release-age gating — they will install a version published five minutes ago, no questions asked.

2. **Configure `minimumReleaseAge: 1440`** (minutes — 24 hours) so newly published package versions cannot be installed until they have aged ≥ 24h. This neutralizes the dominant supply-chain worm pattern (compromised maintainer token → malicious version published → CI/dev machines pull it within minutes).

   Set it in one of:

   - Repo `.npmrc`:
     ```
     minimum-release-age=1440
     ```
   - Workspace root `pnpm-workspace.yaml`:
     ```yaml
     minimumReleaseAge: 1440
     ```
   - Per-invocation: `pnpm add <pkg> --config.minimumReleaseAge=1440` (in a repo not already managed by pnpm, also pass `--config.node-linker=hoisted` so pnpm keeps a flat, npm-compatible `node_modules` instead of restructuring it into pnpm's symlinked store)

3. **HARD: raw `npm install <pkg>` / `npm i <pkg>` / `yarn add <pkg>` / `bun install <pkg>` / `bun add <pkg>` is blocked.** These commands cannot honor pnpm's release-age gate and so cannot meet this policy. Switch to `pnpm`.

   *Exception:* `npm install` / `npm ci` with NO positional package argument (lockfile hydration only) is allowed — it installs exactly what is already pinned in the lockfile, no fresh resolution from the registry.

4. **HARD: `pnpm install <pkg>` / `pnpm add <pkg>` is blocked when no `minimum-release-age` / `minimumReleaseAge` is configured** in a `.npmrc` walking up from CWD, `pnpm-workspace.yaml` at the repo root, the env var `npm_config_minimum_release_age`, or the command itself via `--config.minimumReleaseAge=...`.

5. **CI must inherit the same gate.** Any `.github/workflows/*.yml`, `vercel.json`, or other CI install step that runs `pnpm install` MUST either commit `.npmrc` with `minimum-release-age=1440` or pass `--config.minimumReleaseAge=1440` on the command. CI without this gate is the easiest path for a compromised package to reach production.

6. **Emergency bypass:** set `HQ_ALLOW_UNSAFE_INSTALL=1` in the **environment** of the Claude Code process that runs the hook — **NOT** by prefixing the assignment onto the install command. The PreToolUse hook reads the variable from its own process environment, not from the parsed command string, so an inline prefix sets the var only in the command's own subprocess, never reaches the hook, and the block still fires. Set it by either:
   - adding `"env": { "HQ_ALLOW_UNSAFE_INSTALL": "1" }` to `.claude/settings.local.json`, or
   - running `export HQ_ALLOW_UNSAFE_INSTALL=1` before launching Claude Code.

   It is **session-scoped, not per-invocation** — remove it again once the install is done. Each install while it is set appends an audit row to `workspace/learnings/unsafe-install-bypasses.jsonl`. Use only when (a) you have read the package's release notes, (b) you trust the maintainer, and (c) the package version is ≥ 24h old by independent verification.

## Rationale
npm and yarn do not implement this gate. pnpm does (`minimumReleaseAge` introduced in pnpm 10.x, see pnpm settings reference). Therefore the policy is *both* "use pnpm" *and* "configure the gate" — neither alone is enough.

Hard enforcement because:
- The cost of a false-positive block (developer adds a package and gets told to use `pnpm`) is < 60 seconds.
- The cost of a true-positive miss (a compromised package version reaches a dev machine with shell access to AWS / Cognito / git credentials) is hours-to-days of incident response and credential rotation, plus possible downstream blast radius.

Soft enforcement does not justify those odds.

## Enforcement

- **PreToolUse hook:** `.claude/hooks/block-unsafe-package-install.sh` — exit 2 + stderr explanation. Wired in `.claude/settings.json` hooks → PreToolUse → Bash.
- **Soft advisory companion:** `.claude/hooks/inject-policy-on-trigger.sh` — surfaces this policy slug as a `<policy-reminder>` block on first match per session.
- **Bypass audit:** every `HQ_ALLOW_UNSAFE_INSTALL=1` use appends to `workspace/learnings/unsafe-install-bypasses.jsonl` (timestamp, cwd, command).

## Sanctioned global CLI pins

HQ's own install surface (`core/scripts/setup.sh`, the desktop installer) installs a
small set of global CLIs with npm — qmd, the hq CLI, Claude Code. pnpm +
`minimumReleaseAge` is the wrong fix for a global CLI on a user machine, so these
have a narrow, reviewed carve-out:

- **Allow file:** `core/scripts/install-deps.allow` — one `name@exact-version` or
  `name@*` per line. The pin is reviewed in-repo; bumping it goes through PR review,
  which is the release-age gate for this surface.
- **Rule:** an entry is allowed through the hook ONLY for a GLOBAL install
  (`npm install -g` / `npm i -g` / `pnpm add -g`) where EVERY positional package is
  an explicit pin matching an entry. `name@exact` allows only that version;
  `name@*` allows any explicit pin. Unpinned (`npm i -g @tobilu/qmd`) or dist-tag
  (`@latest`, `@next`) installs are never allowed. Non-global installs are not
  covered. If the allow file is missing, nothing is allow-listed.
- **Correct:** `npm install -g @tobilu/qmd@2.5.3`
- **Blocked:** `npm install -g @tobilu/qmd`, `npm install -g @indigoai-us/hq-cli@latest`,
  `npm install @tobilu/qmd@2.5.3` (not global)

## References
Packages under a trusted first-party npm scope — default **`@indigoai-us/*`** (the HQ CLI and packs) — are exempt from the release-age gate in `block-unsafe-package-install.sh`: HQ publishes these itself, so the 24h quarantine only delays our own releases. A mixed install (trusted + third-party in one command) still blocks. Override the scope list via `HQ_TRUSTED_INSTALL_SCOPES` (space-separated) in the hook environment.
