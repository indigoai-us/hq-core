---
type: fix
---
- Restore a thin compat forwarder for `core/scripts/detect-stale-review-base.sh` (`exec hq core detect-stale-review-base "$@"`) so pinned `core/scripts/check-hq-hooks.sh` passes health checks cleanly (DEV-9961).
