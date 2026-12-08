#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
python3 - "$ROOT" <<'PY'
import json, pathlib, sys
root=pathlib.Path(sys.argv[1])
registry=json.loads((root/'.claude/hooks/hook-registry.json').read_text())
# Regression: policies that arrive by sync, CLI update or hand edit must still
# get their triggers backfilled, so a SessionStart path must run the migration.
ss=[h for g in registry['hooks']['SessionStart'] for h in g.get('hooks', [])]
mig=[h for h in ss if h.get('script') == '.claude/hooks/migrate-policy-triggers-if-changed.sh']
assert len(mig) == 1, 'SessionStart must register migrate-policy-triggers-if-changed.sh'
assert mig[0].get('id') == 'migrate-policy-triggers'
skill=(root/'.claude/skills/update-hq/SKILL.md').read_text()
# US-043: the skill runs the hq core twin with the selected root.
mig_cmd = 'HQ_ROOT={hq-root} hq core migrate-policy-triggers\n'
assert skill.index('hq rescue -y {mapped-flags}') < skill.index(mig_cmd) < skill.index('bash core/scripts/check-hq-hooks.sh --root')
assert '\nbash core/scripts/migrate-policy-triggers.sh' not in skill, 'the migration must target the selected --hq-root'
assert '\nhq core migrate-policy-triggers' not in skill, 'the migration must target the selected --hq-root'
assert 'Bash(HQ_ROOT={hq-root} hq core migrate-policy-triggers:*)' in skill
master=(root/'core/scripts/tests/fixtures/us027-retired/.claude/hooks/master-hook.sh').read_text()
assert 'master_machine_check_owned_by_daemon "$EVENT" "$rscript"' in master
assert 'master_machine_check_owned_by_daemon "$EVENT" "${hook#"$REPO_ROOT/"}"' in master
PY
# Q47: core.yaml advertises the collect-only contract that hq-cli's daemon
# batch keys on, and every machine-check script with a show-once record reads
# the marker. Removing either silently turns hq-cli back to stamping batches.
grep -Eq '^machineCheckCollectOnly: 1$' "$ROOT/core/core.yaml" \
  || { echo 'FAIL: core/core.yaml does not advertise machineCheckCollectOnly: 1' >&2; exit 1; }
for script in core/hooks/SessionStart/20-setup-completeness-nag.sh .claude/hooks/welcome-brief-ready.sh \
    .claude/hooks/check-client-health.sh core/hooks/UserPromptSubmit/31-ensure-hq-desktop.sh; do
  grep -Fq 'HQ_MACHINE_CHECK_COLLECT_ONLY:-}" = "1"' "$ROOT/$script" \
    || { echo "FAIL: $script does not honour HQ_MACHINE_CHECK_COLLECT_ONLY" >&2; exit 1; }
done
printf '%s\n' 'PASS: SessionStart backfill, update ordering and machine-check collect-only contracts'
