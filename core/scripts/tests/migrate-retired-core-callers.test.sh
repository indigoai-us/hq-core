#!/usr/bin/env bash
# Regression coverage for core/scripts/migrate-retired-core-callers.mjs (US-044).
# Verifies:
#   - Safe rewrites in shell files (.sh, .bash, extensionless with sh/bash shebang)
#   - Non-shell files (.js/.mjs/.ts, .md, docs, knowledge, threads, history, extensionless non-shell) untouched
#   - Non-UTF-8 shell files skipped untouched (no byte corruption)
#   - Unrewritable forms (quoted paths, bash -x / flags, absolute & $HOME paths,
#     ${HQ_ROOT:-...}, source/., compound/negated existence checks) reported as
#     "needs manual change" with file:line and NOT rewritten (--check never reports "0 calls")
#   - Backups written before modifying files and printed by --apply
#   - Comments, CRLF, file mode, non-retired scripts, .bak suffixes, and symlink escapes preserved
#   - Idempotency after --apply
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
MIGRATOR="$ROOT/core/scripts/migrate-retired-core-callers.mjs"
SKILL_MD="$ROOT/.claude/skills/update-hq/SKILL.md"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "  ok: $*"; }

# --- Group 1: Safe rewrites (.sh, .bash, extensionless shebang), CRLF, mode, backups ---
HQ="$TMP/hq"
OUTSIDE="$TMP/outside"
BACKUP="$TMP/backups/run1"
mkdir -p \
  "$HQ/personal/scripts" \
  "$HQ/personal/bin" \
  "$HQ/personal/skills/custom" \
  "$HQ/personal/knowledge" \
  "$HQ/personal/threads" \
  "$HQ/companies/acme/scripts" \
  "$HQ/companies/acme/docs" \
  "$HQ/companies/acme/knowledge" \
  "$OUTSIDE"

cat > "$HQ/personal/scripts/handoff-post.sh" <<'SH'
#!/usr/bin/env bash
# comment mentioning bash core/scripts/archive-old-threads.sh must stay untouched
if bash core/scripts/archive-old-threads.sh --gated >>"$LOG_MAIN" 2>&1; then
  echo ok # inline comment core/scripts/hq-pin.sh untouched
fi
if bash core/scripts/rebuild-threads-index.sh --both >>"$LOG_MAIN" 2>&1; then
  echo ok
fi
if bash core/scripts/rebuild-orchestrator-index.sh >>"$LOG_MAIN" 2>&1; then
  echo ok
fi
# Non-retired script and .bak filename must stay untouched
bash core/scripts/ontology-source-worklist.sh --company acme
bash core/scripts/hq-pin.sh.bak
SH
chmod 755 "$HQ/personal/scripts/handoff-post.sh"

cat > "$HQ/personal/scripts/handoff-finalize.bash" <<'SH'
#!/usr/bin/env bash
if [[ -f core/scripts/hq-status-summary.sh ]]; then
  STATUS_SUMMARY_JSON=$(bash core/scripts/hq-status-summary.sh --json 2>/dev/null || echo '{}')
fi
bash core/scripts/rebuild-threads-index.sh --both >/dev/null 2>&1 || true
bash "$HQ_ROOT/core/scripts/rebuild-company-knowledge-index.sh" >/dev/null 2>&1 || true
SH

# Extensionless file with bash shebang -> must be rewritten
cat > "$HQ/personal/bin/run-audit" <<'SH'
#!/usr/bin/env bash
exec "${HQ_ROOT}/core/scripts/audit-log.sh" append --event done
SH
chmod 755 "$HQ/personal/bin/run-audit"

# Extensionless file with node shebang -> must NOT be touched
cat > "$HQ/personal/bin/node-helper" <<'JS'
#!/usr/bin/env node
const cmd = `bash ${hqRoot}/core/scripts/rebuild-threads-index.sh --both`;
JS

# Company .sh with CRLF endings -> rewritten with CRLF preserved
printf '#!/usr/bin/env bash\r\nbash "$HQ_ROOT/core/scripts/audit-log.sh" append --event done\r\n' > "$HQ/companies/acme/scripts/audit.sh"

# Non-shell files that MUST stay completely untouched (M-H1, M-M4)
cat > "$HQ/personal/scripts/helper.mjs" <<'JS'
import { execSync } from "node:child_process";
export function run(hqRoot) {
  execSync(`bash ${hqRoot}/core/scripts/rebuild-threads-index.sh --both`);
  execSync("bash core/scripts/hq-pin.sh status");
}
JS

cat > "$HQ/personal/scripts/helper.js" <<'JS'
const cmd = `bash ${hqRoot}/core/scripts/audit-log.sh append`;
JS

cat > "$HQ/personal/scripts/helper.ts" <<'TS'
export const cmd = `bash ${hqRoot}/core/scripts/hq-pin.sh`;
TS

cat > "$HQ/personal/skills/custom/SKILL.md" <<'MD'
---
name: custom
allowed-tools: Bash(core/scripts/scan-packages.sh:*)
---
Run `bash core/scripts/scan-packages.sh` to refresh packs.
MD

cat > "$HQ/personal/knowledge/incident.md" <<'MD'
On 2026-10-01 we ran `bash core/scripts/hq-job-run.sh` and it failed.
MD

cat > "$HQ/personal/threads/T-20261001.md" <<'MD'
Historical thread note: bash core/scripts/archive-old-threads.sh
MD

cat > "$HQ/companies/acme/docs/runbook.md" <<'MD'
Legacy command: `bash core/scripts/hq-status-summary.sh`
MD

cat > "$HQ/companies/acme/knowledge/legacy.sh" <<'SH'
#!/usr/bin/env bash
bash core/scripts/hq-pin.sh
SH

# Non-UTF-8 Latin-1 .sh file (M-M1): contains 0xE9 ('é') + retired call -> must stay byte-identical
node -e '
const fs = require("node:fs");
const buf = Buffer.concat([
  Buffer.from("#!/usr/bin/env bash\n# caf"),
  Buffer.from([0xe9]),
  Buffer.from("\nbash core/scripts/hq-pin.sh\n"),
]);
fs.writeFileSync(process.argv[1], buf);
' "$HQ/personal/scripts/latin1.sh"
latin1_before="$(node -e 'console.log(require("node:fs").readFileSync(process.argv[1]).toString("hex"))' "$HQ/personal/scripts/latin1.sh")"

# Symlink pointing outside HQ root must never be modified
cat > "$OUTSIDE/secret-override.sh" <<'SH'
#!/usr/bin/env bash
bash core/scripts/archive-old-threads.sh --gated
SH
ln -s "$OUTSIDE/secret-override.sh" "$HQ/personal/scripts/linked.sh"

# --check must exit 1 and report safe rewrites without mutating
rc=0
check_out="$(node "$MIGRATOR" --check --root "$HQ" 2>&1)" || rc=$?
[ "$rc" -eq 1 ] || fail "--check should exit 1 when callers exist (got $rc): $check_out"
grep -Fq 'would rewrite personal/scripts/handoff-post.sh:3:' <<<"$check_out" || fail "--check missing handoff-post.sh"
grep -Fq 'would rewrite personal/scripts/handoff-finalize.bash:2:' <<<"$check_out" || fail "--check missing handoff-finalize.bash"
grep -Fq 'would rewrite personal/bin/run-audit:2:' <<<"$check_out" || fail "--check missing extensionless shebang script"
grep -Fq 'would rewrite companies/acme/scripts/audit.sh:2:' <<<"$check_out" || fail "--check missing companies/acme/scripts/audit.sh"
! grep -Fq 'helper.mjs' <<<"$check_out" || fail "--check touched .mjs file"
! grep -Fq 'helper.js' <<<"$check_out" || fail "--check touched .js file"
! grep -Fq 'helper.ts' <<<"$check_out" || fail "--check touched .ts file"
! grep -Fq 'SKILL.md' <<<"$check_out" || fail "--check touched markdown skill"
! grep -Fq 'incident.md' <<<"$check_out" || fail "--check touched knowledge note"
! grep -Fq 'T-20261001.md' <<<"$check_out" || fail "--check touched thread history"
! grep -Fq 'runbook.md' <<<"$check_out" || fail "--check touched docs"
! grep -Fq 'knowledge/legacy.sh' <<<"$check_out" || fail "--check touched knowledge/ dir"
! grep -Fq 'latin1.sh' <<<"$check_out" || fail "--check touched non-UTF-8 file"
! grep -Fq 'node-helper' <<<"$check_out" || fail "--check touched extensionless node script"
grep -Fq 'bash core/scripts/archive-old-threads.sh' "$HQ/personal/scripts/handoff-post.sh" || fail "--check mutated file"
pass "--check detects only valid UTF-8 shell files and does not mutate"

# --apply must write backups and rewrite safely
apply_out="$(node "$MIGRATOR" --apply --root "$HQ" --backup-dir "$BACKUP" 2>&1)"
grep -Fq 'updated 4 file(s)' <<<"$apply_out" || fail "--apply summary unexpected: $apply_out"
grep -Fq "backup: $BACKUP" <<<"$apply_out" || fail "--apply did not print backup dir: $apply_out"

# Verify backups hold exact original contents
grep -Fq 'bash core/scripts/archive-old-threads.sh --gated' "$BACKUP/personal/scripts/handoff-post.sh" \
  || fail "backup missing original handoff-post.sh"
grep -Fq 'bash "$HQ_ROOT/core/scripts/audit-log.sh"' "$BACKUP/companies/acme/scripts/audit.sh" \
  || fail "backup missing original audit.sh"
[ ! -e "$BACKUP/personal/scripts/helper.mjs" ] || fail "backup created for untouched .mjs file"
pass "--apply writes byte-exact backups and prints backup path"

# Verify rewrites, comments, inline comments, mode, CRLF, non-retired, .bak
grep -Fq '# comment mentioning bash core/scripts/archive-old-threads.sh must stay untouched' "$HQ/personal/scripts/handoff-post.sh" \
  || fail "comment line was modified"
grep -Fq 'echo ok # inline comment core/scripts/hq-pin.sh untouched' "$HQ/personal/scripts/handoff-post.sh" \
  || fail "inline comment was modified"
grep -Fq 'if hq core archive-old-threads --gated >>"$LOG_MAIN" 2>&1; then' "$HQ/personal/scripts/handoff-post.sh" \
  || fail "archive-old-threads.sh not rewritten"
grep -Fq 'bash core/scripts/ontology-source-worklist.sh --company acme' "$HQ/personal/scripts/handoff-post.sh" \
  || fail "non-retired script was modified"
grep -Fq 'bash core/scripts/hq-pin.sh.bak' "$HQ/personal/scripts/handoff-post.sh" \
  || fail ".bak filename was modified"
[ -x "$HQ/personal/scripts/handoff-post.sh" ] || fail "executable bit lost on handoff-post.sh"
grep -Fq 'if command -v hq >/dev/null 2>&1; then' "$HQ/personal/scripts/handoff-finalize.bash" \
  || fail ".bash guard not rewritten"
grep -Fq 'exec hq core --hq-root "$HQ_ROOT" audit-log append --event done' "$HQ/personal/bin/run-audit" \
  || fail "extensionless bash shebang script not rewritten"
[ -x "$HQ/personal/bin/run-audit" ] || fail "executable bit lost on run-audit"
node -e '
const fs = require("node:fs");
const s = fs.readFileSync(process.argv[1], "utf8");
if (!s.includes("hq core --hq-root \"$HQ_ROOT\" audit-log append --event done\r\n")) {
  console.error("CRLF not preserved:", JSON.stringify(s));
  process.exit(1);
}
' "$HQ/companies/acme/scripts/audit.sh"
pass "safe shell rewrites (.sh, .bash, extensionless shebang), comments, CRLF, and permissions preserved"

# Verify non-shell files, non-UTF-8 file, and symlink target stayed completely untouched
grep -Fq 'execSync(`bash ${hqRoot}/core/scripts/rebuild-threads-index.sh --both`);' "$HQ/personal/scripts/helper.mjs" \
  || fail "JS template literal \${hqRoot} in .mjs was modified"
grep -Fq 'bash ${hqRoot}/core/scripts/audit-log.sh' "$HQ/personal/scripts/helper.js" \
  || fail ".js file was modified"
grep -Fq 'bash ${hqRoot}/core/scripts/hq-pin.sh' "$HQ/personal/scripts/helper.ts" \
  || fail ".ts file was modified"
grep -Fq 'Bash(core/scripts/scan-packages.sh:*)' "$HQ/personal/skills/custom/SKILL.md" \
  || fail "markdown skill was modified"
grep -Fq 'bash core/scripts/hq-job-run.sh' "$HQ/personal/knowledge/incident.md" \
  || fail "knowledge note was modified"
grep -Fq 'bash core/scripts/archive-old-threads.sh' "$HQ/personal/threads/T-20261001.md" \
  || fail "thread history was modified"
grep -Fq 'bash core/scripts/hq-status-summary.sh' "$HQ/companies/acme/docs/runbook.md" \
  || fail "docs file was modified"
grep -Fq 'bash core/scripts/hq-pin.sh' "$HQ/companies/acme/knowledge/legacy.sh" \
  || fail "file inside knowledge/ dir was modified"
grep -Fq 'bash ${hqRoot}/core/scripts/rebuild-threads-index.sh' "$HQ/personal/bin/node-helper" \
  || fail "extensionless node script was modified"
latin1_after="$(node -e 'console.log(require("node:fs").readFileSync(process.argv[1]).toString("hex"))' "$HQ/personal/scripts/latin1.sh")"
[ "$latin1_before" = "$latin1_after" ] || fail "non-UTF-8 Latin-1 file was modified or corrupted"
grep -Fq 'bash core/scripts/archive-old-threads.sh --gated' "$OUTSIDE/secret-override.sh" \
  || fail "symlink target outside HQ root was modified"
pass "JS/TS/MD/docs/knowledge/threads, non-UTF-8, non-shell shebang, and symlink escape untouched"

# Re-running --check and --apply must be clean and idempotent (and write no new backup)
node "$MIGRATOR" --check --root "$HQ" >/dev/null || fail "--check failed after clean --apply"
BACKUP2="$TMP/backups/run2"
apply2_out="$(node "$MIGRATOR" --apply --root "$HQ" --backup-dir "$BACKUP2" 2>&1)"
grep -Fq 'updated 0 file(s) (0 call(s))' <<<"$apply2_out" || fail "second --apply not idempotent: $apply2_out"
[ ! -e "$BACKUP2" ] || fail "second --apply created empty backup dir when nothing changed"
pass "idempotent after --apply (no extra backup created)"

# --- Group 2: Unrewritable forms reported as "needs manual change", NEVER rewritten (M-M2, M-M3) ---
HQ_MANUAL="$TMP/hq-manual"
BACKUP_MANUAL="$TMP/backups/manual"
mkdir -p "$HQ_MANUAL/personal/scripts"

cat > "$HQ_MANUAL/personal/scripts/tricky.sh" <<'SH'
#!/usr/bin/env bash
bash "core/scripts/hq-pin.sh" status
bash 'core/scripts/hq-pin.sh' status
bash -x core/scripts/hq-pin.sh status
bash /Users/example/hq/core/scripts/hq-pin.sh status
bash "$HOME/hq/core/scripts/hq-pin.sh" status
bash "$HOME/core/scripts/hq-pin.sh" status
bash "${HQ_ROOT:-$PWD}/core/scripts/hq-pin.sh" status
. core/scripts/audit-log.sh
source "$HQ_ROOT/core/scripts/audit-log.sh"
[[ -f core/scripts/hq-status-summary.sh && -n "$X" ]] && bash core/scripts/hq-status-summary.sh --json
[ -f core/scripts/hq-status-summary.sh -a -n "$X" ] && echo yes
[[ ! -f core/scripts/hq-status-summary.sh ]] && echo missing
SH
tricky_before="$(cat "$HQ_MANUAL/personal/scripts/tricky.sh")"

rc=0
manual_check="$(node "$MIGRATOR" --check --root "$HQ_MANUAL" 2>&1)" || rc=$?
[ "$rc" -eq 1 ] || fail "--check must exit 1 when manual changes exist (got $rc): $manual_check"
! grep -Fq '0 calls need migration' <<<"$manual_check" || fail "--check falsely reported 0 calls when manual forms remain"
for lineno in 2 3 4 5 6 7 8 9 10 11 12 13; do
  grep -Fq "needs manual change personal/scripts/tricky.sh:${lineno}:" <<<"$manual_check" \
    || fail "--check missing manual-change report for tricky.sh:${lineno}: $manual_check"
done
grep -Fq 'quoted path' <<<"$manual_check" || fail "--check missing quoted path reason"
grep -Fq 'runner with flags' <<<"$manual_check" || fail "--check missing runner with flags reason"
grep -Fq 'absolute path' <<<"$manual_check" || fail "--check missing absolute path reason"
grep -Fq '$HOME path' <<<"$manual_check" || fail "--check missing \$HOME path reason"
grep -Fq 'parameter expansion path' <<<"$manual_check" || fail "--check missing parameter expansion reason"
grep -Fq 'sourced script' <<<"$manual_check" || fail "--check missing sourced script reason"
grep -Fq 'existence check combined with other conditions' <<<"$manual_check" || fail "--check missing combined existence check reason"
pass "--check reports all 12 unrewritable forms with file:line and never says 0 calls"

# --apply must leave tricky.sh completely unchanged (no half-rewritten compound condition) and still report manual lines
manual_apply="$(node "$MIGRATOR" --apply --root "$HQ_MANUAL" --backup-dir "$BACKUP_MANUAL" 2>&1)"
tricky_after="$(cat "$HQ_MANUAL/personal/scripts/tricky.sh")"
[ "$tricky_before" = "$tricky_after" ] || fail "--apply modified unrewritable tricky.sh"
[ ! -e "$BACKUP_MANUAL" ] || fail "--apply created backup when no file was rewritten"
grep -Fq 'needs manual change personal/scripts/tricky.sh:11:' <<<"$manual_apply" \
  || fail "--apply did not report remaining manual change for compound condition"
grep -Fq 'updated 0 file(s) (0 call(s))' <<<"$manual_apply" || fail "--apply unexpected summary: $manual_apply"
pass "--apply leaves unrewritable lines untouched (including compound guard + call) and reports them"

# --- Group 3: Mixed file (safe + manual) and default HOME backup path ---
HQ_MIXED="$TMP/hq-mixed"
FAKE_HOME="$TMP/fake-home"
mkdir -p "$HQ_MIXED/personal/scripts" "$FAKE_HOME"

cat > "$HQ_MIXED/personal/scripts/mixed.sh" <<'SH'
#!/usr/bin/env bash
bash core/scripts/hq-pin.sh status
bash "core/scripts/hq-pin.sh" status
SH

mixed_apply="$(HOME="$FAKE_HOME" node "$MIGRATOR" --apply --root "$HQ_MIXED" 2>&1)"
grep -Fq 'rewrote personal/scripts/mixed.sh (1 line(s))' <<<"$mixed_apply" || fail "mixed --apply missing rewrite: $mixed_apply"
grep -Fq 'needs manual change personal/scripts/mixed.sh:3:' <<<"$mixed_apply" || fail "mixed --apply missing manual line: $mixed_apply"
grep -Fq "backup: $FAKE_HOME/.hq/backups/update-hq-retired-core-callers-" <<<"$mixed_apply" || fail "mixed --apply missing default HOME backup dir: $mixed_apply"
backup_path="$(sed -n 's/^backup: //p' <<<"$mixed_apply")"
[ -f "$backup_path/personal/scripts/mixed.sh" ] || fail "default backup file missing at $backup_path"
grep -Fq 'hq core pin status' "$HQ_MIXED/personal/scripts/mixed.sh" || fail "safe line in mixed.sh not rewritten"
grep -Fq 'bash "core/scripts/hq-pin.sh" status' "$HQ_MIXED/personal/scripts/mixed.sh" || fail "manual line in mixed.sh was modified"
rc=0
mixed_recheck="$(node "$MIGRATOR" --check --root "$HQ_MIXED" 2>&1)" || rc=$?
[ "$rc" -eq 1 ] || fail "re-check after partial apply must still exit 1 for remaining manual line (got $rc): $mixed_recheck"
! grep -Fq 'would rewrite' <<<"$mixed_recheck" || fail "re-check still reported already-rewritten line: $mixed_recheck"
grep -Fq 'needs manual change personal/scripts/mixed.sh:3:' <<<"$mixed_recheck" || fail "re-check dropped manual line: $mixed_recheck"
pass "mixed file rewrites only safe line, writes default HOME backup, and keeps manual line reported"

# --- Group 4: /update-hq Phase 4 contract (preview -> AskUserQuestion -> apply + backup) ---
grep -Fq 'migrate-retired-core-callers.mjs --check' "$SKILL_MD" || fail "update-hq SKILL.md missing --check preview"
grep -Fq 'AskUserQuestion' "$SKILL_MD" || fail "update-hq SKILL.md missing AskUserQuestion prompt"
grep -Fq 'update-hq-retired-core-callers-' "$SKILL_MD" || fail "update-hq SKILL.md missing backup path documentation"
pass "/update-hq Phase 4 previews, prompts with AskUserQuestion, and documents backups"

echo "PASS: migrate-retired-core-callers"
