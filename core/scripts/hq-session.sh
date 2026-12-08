#!/usr/bin/env bash
# hq-core: public
# Compatibility forwarder. Usage: hq-session.sh [--session-id <id>] <command> [args...]

readonly session_cli_floor=5.345.309

require_session_cli() {
  printf '%s\n' "hq-session: requires hq-cli >= $session_cli_floor with native hq session support. Install or update hq-cli." >&2
  exit 1
}

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)" || require_session_cli
# shellcheck source=core/scripts/lib/hq-cli-floor.sh
. "$script_dir/lib/hq-cli-floor.sh" 2>/dev/null || require_session_cli
HQ_ROOT="${HQ_ROOT:-$(cd -- "$script_dir/../.." 2>/dev/null && pwd)}" || require_session_cli
export HQ_ROOT
export MSYS2_ARG_CONV_EXCL='*'

hq_bin="$(command -v hq 2>/dev/null)" || require_session_cli
[ -f "$hq_bin" ] && [ -x "$hq_bin" ] || require_session_cli
# Resolve the selected install directly. A shared cache entry does not prove
# which package supplies this executable or which commands it supports.
version="$(XDG_CACHE_HOME=/dev/null HQ_NO_UPDATE_CHECK=1 _hq_cli_floor_installed_version 2>/dev/null)" || require_session_cli
hq_cli_version_ge "$version" "$session_cli_floor" || require_session_cli
session_help="$(HQ_NO_UPDATE_CHECK=1 "$hq_bin" session --help 2>/dev/null)" || require_session_cli
case "$session_help" in
  *'hq session current'*'--session-id <id>'*) ;;
  *) require_session_cli ;;
esac
exec "$hq_bin" session "$@"
