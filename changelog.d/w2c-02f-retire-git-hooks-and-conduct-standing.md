---
type: chore
---
- Retire the git-hooks shell cluster (`git-hooks-dispatcher.sh`, `hq-fingerprint-hooks.sh`, `commit-secret-scan.sh`, `push-guard.sh`) and `conduct-standing.sh` along with 6 legacy shell tests in favor of their native `hq core` commands (`hq-cli >=5.345.338`).
