#!/usr/bin/env bash
# Check the installed hq-cli against a floor in this bash process.
#
#   bash core/scripts/hq-cli-floor-check.sh <caller> <minimum> [skill|script]
#   bash core/scripts/hq-cli-floor-check.sh --required <hq-root>
#
# Skills run this file instead of sourcing core/scripts/lib/hq-cli-floor.sh
# into the agent's shell. A sourced library is read by the credential guard as
# code in that shell, and the guard refuses its variable file reads.
#
# The first form exits with hq_cli_floor_check's status (0 ok, 127 missing or
# older CLI, 126 unreadable version, 64 bad floor). The second prints the
# requiresHqCli value of <hq-root>/core/core.yaml and exits with
# hq_cli_floor_required's status (1 absent, 2 duplicated).

# Run with bash only. Under zsh or sh the comparisons below would not run as
# written, so refuse rather than pass.
if [ -z "${BASH_VERSION:-}" ]; then
  printf 'hq-cli-floor-check: run with bash: bash core/scripts/hq-cli-floor-check.sh <caller> <minimum>\n' >&2
  return 64 2>/dev/null || exit 64
fi
if [ "${BASH_SOURCE[0]:-}" != "$0" ]; then
  printf 'hq-cli-floor-check: run this file with bash; do not source it\n' >&2
  return 64
fi

usage() {
  printf 'usage: bash core/scripts/hq-cli-floor-check.sh <caller> <minimum> [skill|script]\n' >&2
  printf '       bash core/scripts/hq-cli-floor-check.sh --required <hq-root>\n' >&2
  exit 64
}

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 64
# shellcheck source=core/scripts/lib/hq-cli-floor.sh
. "$script_dir/lib/hq-cli-floor.sh" || exit 64

case "${1:-}" in
  --required)
    [ "$#" -eq 2 ] && [ -n "$2" ] || usage
    hq_cli_floor_required "$2"
    exit $?
    ;;
  ''|-*)
    usage
    ;;
esac
[ "$#" -ge 2 ] && [ "$#" -le 3 ] || usage
hq_cli_floor_check "$@"
exit $?
