---
type: chore
---
- Retire 5 remaining unpinned scripts (`.claude/skills/deploy/scripts/identity-resolve.sh`, `core/scripts/work-mesh-project-registration-offer.sh`, `core/scripts/work-mesh-live-bind-trusted.sh`, `core/scripts/work-mesh-live-rebind.sh`, `core/scripts/build-intent-index.sh`) and 8 legacy shell tests in favor of their native `hq core` commands (`hq-cli >=5.345.338`).
