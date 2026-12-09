---
type: chore
---
- Retire `.claude/hooks/inject-policy-on-trigger.sh` (4,717 lines) and 42 legacy `inject-policy-*` shell tests in favor of native `hq-hook` policy-trigger dispatch and `hq-hook policy-check --emit-tsv` (`hq-cli >=5.345.338`); switched `core/scripts/lib/session-policy-inject.sh` and `core/scripts/codex-preflight.sh` `policies` to `hq-hook`.
