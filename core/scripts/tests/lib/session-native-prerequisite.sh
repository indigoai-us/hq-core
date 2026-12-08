#!/usr/bin/env bash
# hq-core: public
# Check the installed CLI version independently of the forwarder under test.
session_native_available() {
  local floor_lib="$1"
  local suite="$2"
  local version=""
  if version="$(
    # shellcheck source=../../lib/hq-cli-floor.sh
    . "$floor_lib"
    XDG_CACHE_HOME=/dev/null HQ_NO_UPDATE_CHECK=1 _hq_cli_floor_installed_version
  )" && (
    # shellcheck source=../../lib/hq-cli-floor.sh
    . "$floor_lib"
    hq_cli_version_ge "$version" 5.345.309
  ); then
    return 0
  fi
  if [ "${HQ_REQUIRE_NATIVE_SESSION:-0}" = "1" ] || [ "${CI:-}" = "true" ] || [ "${CI:-}" = "1" ]; then
    printf 'FAIL: %s requires hq-cli >= 5.345.309 when HQ_REQUIRE_NATIVE_SESSION=1 or CI is set (installed: %s)\n' "$suite" "${version:-missing or unreadable}" >&2
    exit 1
  fi
  printf 'SKIP: %s native integration needs hq-cli >= 5.345.309 (installed: %s)\n' "$suite" "${version:-missing or unreadable}" >&2
  return 1
}
