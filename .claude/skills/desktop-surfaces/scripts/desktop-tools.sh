#!/usr/bin/env bash
# desktop-tools.sh: find and run the tools HQ Desktop ships for sessions.
#
#   desktop-tools.sh where              guides, templates and tools of the installed app
#   desktop-tools.sh run <tool> [...]   run one tool with the app's own Node
#
# HQ_DESKTOP_RESOURCES names another copy of the app's "hq" folder.
# Exit codes: 0 done, 2 wrong call, 3 HQ Desktop was not found, 4 this version
# does not have that tool. `run` otherwise ends with the tool's own code.
set -u

TOOLS="rail-ctl desktop-home desktop-artifacts mosaic-ctl sync-surfaces"

fail() {
	local code="$1"
	shift
	printf '%s\n' "$*" >&2
	exit "$code"
}

need_app() {
	local c
	# A named copy that is not there is an error, never a silent switch.
	if [ -n "${HQ_DESKTOP_RESOURCES:-}" ]; then
		RES="$HQ_DESKTOP_RESOURCES"
		[ -d "$RES/surfaces" ] && return 0
		fail 3 "HQ_DESKTOP_RESOURCES is set to $RES, and HQ Desktop's files are not there."
	fi
	for c in \
		"/Applications/HQ Desktop.app/Contents/Resources/hq" \
		"${HOME:-}/Applications/HQ Desktop.app/Contents/Resources/hq"; do
		if [ -d "$c/surfaces" ]; then
			RES="$c"
			return 0
		fi
	done
	fail 3 "HQ Desktop with pages and boards was not found on this computer, so there is nowhere to put this."
}

# The app unpacks its own Node here on first start.
find_node() {
	NODE="${HOME:-}/Library/Application Support/Indigo HQ/toolchain/node/bin/node"
	[ -x "$NODE" ] && return 0
	NODE="$(command -v node 2>/dev/null)" && [ -n "$NODE" ]
}

show() {
	if [ -e "$2" ]; then
		printf '%-18s %s\n' "$1" "$2"
	else
		printf '%-18s not in this version\n' "$1"
	fi
}

HQ_FOLDER="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)" || exit 1

case "${1:-}" in
where)
	need_app
	show "page guide" "$RES/surfaces/GUIDE.md"
	show "pin guide" "$RES/surfaces/RAIL.md"
	show "card guide" "$RES/plugins/hq-board/CARDS.md"
	show "page template" "$RES/surfaces/template"
	show "card template" "$RES/surfaces/widget-template"
	for tool in $TOOLS; do
		show "$tool" "$RES/scripts/$tool.mjs"
	done
	;;
run)
	tool="${2:-}"
	case " $TOOLS " in
	*" ${tool:-none} "*) ;;
	*) fail 2 "There is no tool called '$tool'. Use one of: $TOOLS" ;;
	esac
	shift 2
	need_app
	[ -f "$RES/scripts/$tool.mjs" ] || fail 4 "This version of HQ Desktop does not have $tool. It comes with a later update."
	find_node || fail 3 "HQ Desktop's own Node was not found, and there is none on the PATH. Open HQ Desktop once, then try again."
	HQ_ROOT="${HQ_ROOT:-$HQ_FOLDER}" exec "$NODE" "$RES/scripts/$tool.mjs" "$@"
	;;
*)
	fail 2 "Use: desktop-tools.sh where | desktop-tools.sh run <tool> [arguments]"
	;;
esac
