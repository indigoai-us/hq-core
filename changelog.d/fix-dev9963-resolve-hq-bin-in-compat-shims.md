---
type: fix
---
- Call `resolve_hq_bin` (not the misspelled `hq_resolve_bin`) directly in the compat forwarders (`git-hooks-dispatcher.sh`, `commit-secret-scan.sh`, `push-guard.sh`, `hq-fingerprint-hooks.sh`, `detect-stale-review-base.sh`) so app-toolchain `hq` and its `PATH` export resolve ahead of stale Homebrew binaries (DEV-9963).
