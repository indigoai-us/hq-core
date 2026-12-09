---
type: chore
---
- Replaced the 4 legacy `/run-project` and `/super-conductor` shell scripts (`.claude/scripts/run-project.sh`, `core/scripts/run-project-state.sh`, `.claude/scripts/monitor-project.sh`, `core/scripts/super-conductor-heartbeat.sh`) with PATH-safe compat forwarders to native `hq core` commands (`hq-cli >=5.345.338`) after side-by-side parity verification (`-5,460` lines / `-227 KB` of shell, zero caller breakage).
