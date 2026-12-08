---
name: settings-override
description: Keep a Claude Code setting change across HQ updates by writing it to .claude/settings.local.json. Use when /update-hq reset a setting or a user wants one to stick.
allowed-tools: Read, Edit, Write, Bash, AskUserQuestion
compatibility: "Works across Claude Code, Codex CLI, Grok Build, and Antigravity; Claude Code reads .claude/settings.local.json natively while other harnesses use their own settings files."
metadata:
  hq_runtimes: "claude,codex,grok,antigravity"
---

# Settings override

## Harness routing (detect before editing)

Check which harness the user is running before touching `.claude/settings.local.json`:

- **Claude Code** (`CLAUDE_CODE_SESSION_ID` / `CLAUDE_SESSION_ID`, or user explicitly asks for Claude Code): follow the steps below using `.claude/settings.local.json`.
- **Codex CLI** (`CODEX_SESSION_ID` / `CODEX_THREAD_ID`): Codex ignores `.claude/settings.local.json`. Route persistent user settings to `.codex/config.toml` (workspace-local) or `$CODEX_HOME/config.toml` (user-level, default `~/.codex/config.toml`). Do not write Claude-only JSON keys into `.claude/settings.local.json` expecting Codex to load them.
- **Google Antigravity** (`ANTIGRAVITY_CONVERSATION_ID` / `ANTIGRAVITY_AGENT`): Antigravity ignores `.claude/settings.local.json`. Route workspace customizations to `.agents/` (e.g. `.agents/rules/`, `.agents/hooks.json`) and user-level configuration to `~/.gemini/config/` (or `~/.gemini/antigravity/`).
- **Grok Build** (`GROK_SESSION_ID`): Grok reads `.claude/settings.local.json` **for permissions only** — it honors `permissions.allow` and `permissions.deny` (skipping Claude-only tools such as `Skill` and `EnterWorktree`) and ignores `hooks` (`[compat.claude] hooks = false`). Tell the user this limitation up front; for Grok-native settings, route to `.grok/settings.toml` or `~/.grok/settings.toml`.

## Claude Code `.claude/settings.local.json`

`.claude/settings.json` ships with HQ and `/update-hq` replaces it, so a user's edit there is lost on the next update. `.claude/settings.local.json` is personal: HQ never ships it and `/update-hq` keeps it. Most plain keys in it override the same key in `.claude/settings.json`. `disableArtifact` does not: Claude ignores the local value, so `restore-hook-settings.sh` (run by `/update-hq`) copies a boolean `disableArtifact` from local.json into `.claude/settings.json`. Lists such as `permissions` and `hooks` are added to the shipped ones, not swapped for them, so shipped deny rules and hooks still apply.

## Steps

1. Detect the active harness (see **Harness routing** above). For Codex or Antigravity, edit the harness-native config file instead of `.claude/settings.local.json`. For Grok, only use `.claude/settings.local.json` for `permissions.allow`/`permissions.deny` and note that `hooks` are ignored.
2. Find out which setting the user wants and its value. If they edited `.claude/settings.json` by hand, compare it with the shipped version (`git diff` in the HQ root if it is a git checkout) to find their changes.
3. Tell them in one or two sentences why the override file is used (edits to `.claude/settings.json` are overwritten by HQ updates; the override file is kept). Ask for confirmation (`AskUserQuestion` in Claude Code, `ask_question` in Antigravity, or a plain-text yes/no prompt in Codex/Grok). Do nothing without a yes.
4. On yes, read `.claude/settings.local.json` (create it as `{}` if missing) — or the harness-native config file for Codex/Antigravity/Grok. Add or update only the requested keys. Keep every other key. For objects such as `permissions`, merge entries instead of replacing the object. Validate the JSON/TOML after writing.
5. Do not hand-edit `.claude/settings.json`. If the user had hand-edited it, say the next `/update-hq` will restore it. For `disableArtifact` (Claude Code), run `bash core/scripts/restore-hook-settings.sh` from the HQ root after writing local.json so the healer copies the boolean into `.claude/settings.json` now; `/update-hq` does the same after it replaces the shipped file.
6. Tell them to restart the session so the change takes effect, and name the file and keys you changed.

## Rules

- Never put secrets, tokens or API keys in a settings file. Use `/hq-secrets`.
- Never weaken a deny rule or a hook from the shipped settings without the user naming that exact change.
