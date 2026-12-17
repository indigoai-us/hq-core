#!/usr/bin/env bash
# Fail-open bash wrapper for ClickHouse error telemetry reporting from HQ core scripts.
# Usage: hq_report_error <route_or_cmd> <message> [level] [error_type]

hq_report_error() {
  local route_or_cmd="${1:-core-script}"
  local message="${2:-core script error}"
  local level="${3:-error}"
  local error_type="${4:-ShellScriptError}"

  if [ "${HQ_ERROR_TELEMETRY_DISABLED:-}" = "1" ]; then
    return 0
  fi
  if [ -z "${HQ_ERROR_TELEMETRY_URL:-}" ] && [ -z "${HQ_ERROR_TELEMETRY_ENDPOINT:-}" ]; then
    return 0
  fi
  if [ -z "${HQ_TELEMETRY_SERVICE_TOKEN:-}" ]; then
    return 0
  fi

  local lib_dir
  lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  if command -v node >/dev/null 2>&1 && [ -f "${lib_dir}/error-telemetry.mjs" ]; then
    node "${lib_dir}/error-telemetry.mjs" \
      --route "$route_or_cmd" \
      --level "$level" \
      --type "$error_type" \
      "$message" >/dev/null 2>&1 || true
  fi
  return 0
}
