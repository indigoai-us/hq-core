---
type: chore
---
- Convert `core/scripts/hq-agent-session.sh` (1,080 lines) to a 5-line compat forwarder to `hq core agent-session` (`hq-cli >=5.345.338`) and retire 13 dead `core/scripts/lib/` session/provider-adapter libraries plus 23 legacy `hq-agent-session*.test.sh` shell tests.
