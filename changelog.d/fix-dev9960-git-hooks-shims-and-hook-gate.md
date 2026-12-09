---
type: fix
---
- Restore thin compat forwarders for `core/scripts/lib/git-hooks-dispatcher.sh`, `core/scripts/commit-secret-scan.sh`, `core/scripts/push-guard.sh`, and `core/scripts/hq-fingerprint-hooks.sh` (delegating to `hq core` with PATH augmentation) so global `~/.hq/git-hooks/*` stubs and `hq-cli 5.345.338` callers work without breaking `git commit`, and restore `.claude/hooks/hook-gate.sh` while `hq-hook 5.345.338` still reads its profile lists on `UserPromptSubmit` (DEV-9960).
