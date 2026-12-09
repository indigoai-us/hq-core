#!/usr/bin/env bash
# Regression test for DEV-9945: codex-preflight.sh bash/edit must route through
# native hq-hook PreToolUse and fail closed (exit 2) when hq-hook is missing or
# errors — never silently skip deleted .claude/hooks/*.sh scripts.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
PREFLIGHT="${ROOT}/core/scripts/codex-preflight.sh"

PASS=0
FAIL=0
ok()   { PASS=$((PASS + 1)); printf 'ok   [%s]\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL [%s]: %s\n' "$1" "${2:-}"; }

TMPDIR_TEST="$(mktemp -d)"
trap 'rm -rf "${TMPDIR_TEST}"' EXIT

# Create a mock hq-hook that records args + stdin and returns configurable exit codes
MOCK_HOOK="${TMPDIR_TEST}/mock-hq-hook"
LOG_FILE="${TMPDIR_TEST}/mock-hook.log"
cat > "${MOCK_HOOK}" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
payload="$(cat)"
printf 'ARGS=%s\nPAYLOAD=%s\n' "$*" "${payload}" > "${MOCK_LOG_FILE}"
exit "${MOCK_EXIT_CODE:-0}"
MOCK
chmod +x "${MOCK_HOOK}"

echo "== 1. bash preflight routes through hq-hook run --host codex PreToolUse =="
rc=0
out="$(MOCK_LOG_FILE="${LOG_FILE}" MOCK_EXIT_CODE=0 HQ_HOOK_BIN="${MOCK_HOOK}" bash "${PREFLIGHT}" bash --command "echo hello" 2>&1)" || rc=$?
if [[ "${rc}" -eq 0 && "${out}" == *"ok: bash preflight passed"* ]]; then
  ok "clean bash preflight passes"
else
  fail "clean bash preflight passes" "rc=${rc} out=${out}"
fi
if grep -q -- "ARGS=run --host codex PreToolUse --hq-root ${ROOT}" "${LOG_FILE}"    && grep -Eq -- '"tool_name"[[:space:]]*:[[:space:]]*"Bash"' "${LOG_FILE}"; then
  ok "bash preflight passes --host codex PreToolUse --hq-root and Bash payload"
else
  fail "bash preflight payload/args" "$(cat "${LOG_FILE}")"
fi

echo "== 2. bash preflight propagates exit 2 block from hq-hook =="
rc=0
out="$(MOCK_LOG_FILE="${LOG_FILE}" MOCK_EXIT_CODE=2 HQ_HOOK_BIN="${MOCK_HOOK}" bash "${PREFLIGHT}" bash --command "echo secret" 2>&1)" || rc=$?
if [[ "${rc}" -eq 2 && "${out}" != *"ok: bash preflight passed"* ]]; then
  ok "bash preflight blocks with exit 2"
else
  fail "bash preflight blocks with exit 2" "rc=${rc} out=${out}"
fi

echo "== 3. bash preflight fails closed (exit 2) when hq-hook crashes (exit 1) =="
rc=0
out="$(MOCK_LOG_FILE="${LOG_FILE}" MOCK_EXIT_CODE=1 HQ_HOOK_BIN="${MOCK_HOOK}" bash "${PREFLIGHT}" bash --command "echo test" 2>&1)" || rc=$?
if [[ "${rc}" -eq 2 && "${out}" == *"fail-closed"* && "${out}" != *"ok: bash preflight passed"* ]]; then
  ok "bash preflight fails closed on hq-hook error"
else
  fail "bash preflight fails closed on hq-hook error" "rc=${rc} out=${out}"
fi

echo "== 4. edit preflight routes through hq-hook and propagates exit 2 =="
rc=0
out="$(MOCK_LOG_FILE="${LOG_FILE}" MOCK_EXIT_CODE=2 HQ_HOOK_BIN="${MOCK_HOOK}" bash "${PREFLIGHT}" edit --file "${ROOT}/README.md" 2>&1)" || rc=$?
if [[ "${rc}" -eq 2 && "${out}" != *"ok: edit preflight passed"* ]]    && grep -Eq -- '"tool_name"[[:space:]]*:[[:space:]]*"Edit"' "${LOG_FILE}"; then
  ok "edit preflight routes through hq-hook and blocks with exit 2"
else
  fail "edit preflight blocks with exit 2" "rc=${rc} out=${out} log=$(cat "${LOG_FILE}")"
fi

echo "== 5. missing hq-hook fails closed (exit 2) for both bash and edit =="
EMPTY_HOME="${TMPDIR_TEST}/empty-home"
mkdir -p "${EMPTY_HOME}"
SAFE_PATH="$(dirname "$(command -v jq)"):$(dirname "$(command -v bash)"):/usr/bin:/bin"

rc=0
out="$(env HOME="${EMPTY_HOME}" HQ_HOOK_BIN="" PATH="${SAFE_PATH}" bash "${PREFLIGHT}" bash --command "echo hello" 2>&1)" || rc=$?
if [[ "${rc}" -eq 2 && "${out}" == *"hq-hook not found"* && "${out}" != *"ok: bash preflight passed"* ]]; then
  ok "missing hq-hook fails closed on bash preflight"
else
  fail "missing hq-hook fails closed on bash preflight" "rc=${rc} out=${out}"
fi

rc=0
out="$(env HOME="${EMPTY_HOME}" HQ_HOOK_BIN="" PATH="${SAFE_PATH}" bash "${PREFLIGHT}" edit --file "${ROOT}/README.md" 2>&1)" || rc=$?
if [[ "${rc}" -eq 2 && "${out}" == *"hq-hook not found"* && "${out}" != *"ok: edit preflight passed"* ]]; then
  ok "missing hq-hook fails closed on edit preflight"
else
  fail "missing hq-hook fails closed on edit preflight" "rc=${rc} out=${out}"
fi

echo "== 6. live hq-hook smoke (when installed on host) =="
REAL_HOOK=""
for c in   "${HOME}/.hq/bin/hq-hook/stable/hq-hook.app/Contents/MacOS/hq-hook"   "${HOME}/.hq/bin/hq-hook/stable/hq-hook"   "${HOME}/.hq/bin/hq-hook/stable/hq-hook.exe"; do
  if [[ -x "${c}" ]]; then REAL_HOOK="${c}"; break; fi
done
if [[ -n "${REAL_HOOK}" ]]; then
  FAKE_KEY="AKIA""IOSFODNN7EXAMPLE"
  rc=0
  out="$(bash "${PREFLIGHT}" bash --command "echo ${FAKE_KEY}" 2>&1)" || rc=$?
  if [[ "${rc}" -eq 2 && "${out}" != *"ok: bash preflight passed"* ]]; then
    ok "live hq-hook blocks fake AWS key via codex-preflight bash"
  else
    fail "live hq-hook blocks fake AWS key" "rc=${rc} out=${out}"
  fi
  rc=0
  out="$(bash "${PREFLIGHT}" bash --command "echo hello" 2>&1)" || rc=$?
  if [[ "${rc}" -eq 0 && "${out}" == *"ok: bash preflight passed"* ]]; then
    ok "live hq-hook allows clean bash via codex-preflight bash"
  else
    fail "live hq-hook allows clean bash" "rc=${rc} out=${out}"
  fi
else
  ok "live hq-hook not installed on runner — skipped live smoke"
fi

printf '\n==== codex-preflight-pretool: %d passed, %d failed ====\n' "${PASS}" "${FAIL}"
[[ "${FAIL}" -eq 0 ]]
