---
type: fix
---
- Route `core/scripts/codex-preflight.sh` `bash` and `edit` preflight checks through native `hq-hook run --host codex PreToolUse` and fail closed (exit 2) if `hq-hook` is missing or errors, fixing the P1 fail-open after retiring `.claude/hooks/detect-secrets.sh`, `block-on-active-run.sh`, and `block-inline-story-impl.sh` (DEV-9945).
