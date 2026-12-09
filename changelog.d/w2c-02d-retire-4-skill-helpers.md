---
type: chore
---
- Retire 4 skill helper scripts (`.claude/skills/hq-checkup/hq-checkup.sh`, `.claude/skills/hq-heal/hq-heal.sh`, `.claude/skills/storyboard/scripts/surface-config.sh`, `.claude/skills/grilling/frontier.sh`) and 5 legacy shell tests in favor of `hq core checkup`, `hq core hq-heal`, `hq core storyboard-surface-config`, and `hq core grilling-frontier` (`hq-cli >=5.345.338`).
