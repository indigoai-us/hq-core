---
type: chore
---
- Retire 5 skill helper scripts (`.claude/skills/import-context/{scan,scan-progress,redact}.sh`, `.claude/skills/project-summary/scripts/deploy-summary.sh`, `.claude/skills/deploy/scripts/comments-watch.sh`) and 5 legacy shell tests in favor of `hq core import-context`, `hq core deploy-summary`, and `hq core deploy-comments-watch` (`hq-cli >=5.345.338`).
