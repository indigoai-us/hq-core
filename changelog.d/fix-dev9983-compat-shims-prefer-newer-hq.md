---
type: fix
---
- When the first `hq` on `PATH` is older than `5.345.338` (e.g. stale `~/.hq/bin/hq` or Homebrew binary while the Desktop App toolchain has `>=5.345.338`), the 5 compat shims (`git-hooks-dispatcher.sh`, `commit-secret-scan.sh`, `push-guard.sh`, `hq-fingerprint-hooks.sh`, `detect-stale-review-base.sh`) now fall through to the first safe install directory carrying `hq >=5.345.338` instead of failing `git commit` with `unknown command` (DEV-9983).
