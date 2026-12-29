#!/usr/bin/env bash
# run-titled.sh NAME [monitor-id:...] [monitor-folder:...] [monitor-terminfo:FOLDER] COMMAND...
# Gives the pane a short title, makes sure the monitor can find a description
# of the terminal it runs in, then becomes the monitor. place-monitor.sh
# starts every monitor through this file, which is also how it recognizes a
# pane it started.
#
# The monitor-* words are notes for place-monitor.sh, read from the pane's
# command line: which monitor this is, and the folder it started in. They are
# dropped here. monitor-terminfo names the terminal description folder of the
# session that asked for the monitor.
#
# The terminal check. A program built on curses stops at once with "Error
# opening terminal" when it cannot find a description of the terminal type in
# TERM. Two cases need help:
#   - A program that runs with another user's or group's rights (the system
#     `top` does) ignores the per-user description folders, TERMINFO among
#     them, and reads only the system's own. HQ Desktop's terminal type lives
#     in a per-user folder, so such a program cannot find it.
#   - The pane has no description folder that holds its terminal type.
# In both, the terminal type is set to xterm-256color, which every Mac
# describes, unless the asking session's folder holds the description (second
# case only). A setup that already works is left as it is.
# HQ_MONITOR_TERMINFO_LOOKUP names the lookup program (default: infocmp).
name="$1"
shift

session_terminfo=""
while :; do
	case "${1:-}" in
		monitor-id:* | monitor-folder:*) shift ;;
		monitor-terminfo:*)
			packed="${1#monitor-terminfo:}"
			session_terminfo="$(printf '%b' "${packed//%/\\x}")"
			shift
			;;
		*) break ;;
	esac
done

# found TYPE: does the lookup program find a description of this terminal type?
found() {
	"$lookup" "$1" >/dev/null 2>&1
}

terminal_check() {
	[ -n "${TERM:-}" ] || return 0
	if [ -n "${HQ_MONITOR_TERMINFO_LOOKUP+set}" ]; then
		lookup="$HQ_MONITOR_TERMINFO_LOOKUP"
	elif [ -x /usr/bin/infocmp ]; then
		lookup=/usr/bin/infocmp
	else
		lookup="$(type -P infocmp 2>/dev/null)"
	fi
	# With no way to ask, nothing is changed.
	[ -n "$lookup" ] && [ -x "$lookup" ] || return 0

	program="${1:-}"
	case "$program" in
		*/*) ;;
		*) program="$(type -P "$program" 2>/dev/null)" ;;
	esac
	if [ -n "$program" ] && { [ -u "$program" ] || [ -g "$program" ]; }; then
		# Only the system's own descriptions count for this program.
		if ! env -u TERMINFO -u TERMINFO_DIRS HOME=/nonexistent "$lookup" "$TERM" >/dev/null 2>&1; then
			TERM=xterm-256color
			export TERM
		fi
		return 0
	fi

	found "$TERM" && return 0
	if [ -n "$session_terminfo" ] && TERMINFO="$session_terminfo" "$lookup" "$TERM" >/dev/null 2>&1; then
		TERMINFO="$session_terminfo"
		export TERMINFO
		return 0
	fi
	TERM=xterm-256color
	export TERM
}

terminal_check "$@"
printf '\033]2;%s\033\\' "$name"
exec "$@"
