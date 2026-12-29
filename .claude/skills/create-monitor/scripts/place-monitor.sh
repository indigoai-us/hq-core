#!/usr/bin/env bash
# place-monitor.sh: put a live terminal monitor in HQ Desktop, where the owner chose.
#
#   place-monitor.sh --where side|below|float|tab|mosaic|terminal
#                    [--beside chat|home|project:<id>|<pane id>|<title words>]
#                    [--name NAME] [--corner tl|tr|bl|br] [--cwd DIR]
#                    [--show] [--move] [--dry-run] -- COMMAND...
#   place-monitor.sh --list [--raw]     the open panes: id, tab, kind, title
#   place-monitor.sh --check PANE       is it running, and what it shows
#   place-monitor.sh --close PANE       close a pane this script started
#
# It never changes what the owner is looking at unless --show is given, and
# it changes no file when it refuses a call or runs with --dry-run.
# Exit: 0 placed (or already open), 2 wrong call, 3 HQ Desktop is not
# installed or not running, 4 the pane or page was not found (or more than
# one matched), 5 a step failed or HQ Desktop refused, 6 this computer is not
# a Mac (panes are macOS only for now).
#
# For tests and unusual installs: HQ_DESKTOP_TERN_BIN names the app's `tern`
# program, HQ_DESKTOP_RUNNING=1 or 0 answers "is the app running",
# HQ_DESKTOP_PLATFORM stands in for `uname -s`, and HQ_DESKTOP_WAIT_TRIES is
# how many times the new pane is checked before giving up (default 6).
set -u

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
titled="$here/run-titled.sh"

fail() {
	code="$1"
	shift
	printf '%s\n' "$*" >&2
	exit "$code"
}

usage() {
	sed -n '2,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

# Reads `tern ls --json` on stdin. One small program, so the script needs
# nothing beyond the app's own `tern` and python3.
read -r -d '' PY <<'PYEOF'
import json, os, shlex, sys
from urllib.parse import quote, unquote

MARK = "monitor-id:"
FROM = "monitor-folder:"
TERMINFO = "monitor-terminfo:"
SAFE = "/._-=+:@"

def normalize(words, folder):
    """A monitor's identity: its command as typed, with one adjustment. A word
    that names an existing file, by full path or from the folder the monitor
    starts in, becomes that file's real full path. A bare program name, a
    word that starts with a dash, a folder's name and every other word stay
    as typed, so the same words mean the same monitor from any folder."""
    out = []
    for i, w in enumerate(words):
        named = None
        if os.path.isabs(w):
            named = w
        elif folder and w and not w.startswith("-") and (i > 0 or "/" in w):
            named = os.path.join(folder, w)
        if named and os.path.isfile(named):
            w = os.path.realpath(named)
        out.append(w)
    return out

def encode(identity):
    """One word with no spaces or quotes, so it survives any command line."""
    return MARK + ",".join(quote(w, safe=SAFE) for w in identity)

def decode(word):
    return [unquote(w) for w in word[len(MARK):].split(",")]

def pack(mark, text):
    return mark + quote(text, safe=SAFE)

def load():
    try:
        return json.load(sys.stdin)
    except Exception:
        sys.stderr.write("HQ Desktop did not answer with its list of panes.\n")
        sys.exit(5)

def blocks(data):
    """Every pane the app runs: those in tabs, those set aside (parked) and
    those no tab holds (detached)."""
    out = []
    def add(b, tab, shown, place):
        b = dict(b)
        b["_tab"] = tab
        b["_shown"] = shown
        b["_place"] = place
        out.append(b)
    for s in data.get("sessions") or []:
        for t in s.get("tabs") or []:
            for b in t.get("blocks") or []:
                add(b, t.get("number"), bool(s.get("shown")) and bool(t.get("shown")), "tab")
        for b in s.get("parked") or []:
            add(b, None, False, "parked")
    for b in data.get("detached") or []:
        add(b, None, False, "detached")
    return out

def spot(b):
    return "tab %s" % b["_tab"] if b["_place"] == "tab" else b["_place"]

def kind(b):
    if b.get("workplane"):
        return "mosaic"
    prog = b.get("program") or ""
    cmd = b.get("command") or ""
    if prog.startswith("hq-") and "/" not in prog:
        return "page"
    if "tern acp " in cmd:
        return "chat"
    if not prog and not cmd:
        return "other"
    return "terminal"

def argv(b):
    """The command a terminal pane runs, whether this script started it, and
    what the script recorded for it when it started: its identity and the
    folder it started in (None for each the pane does not carry)."""
    cmd = b.get("command")
    if cmd:
        try:
            words = shlex.split(cmd)
        except ValueError:
            return None, False, None, None
    elif kind(b) == "terminal":
        words = [b.get("program")] + list(b.get("args") or [])
    else:
        return None, False, None, None
    if len(words) >= 4 and words[0] == "/bin/bash" and words[1].endswith("/run-titled.sh"):
        recorded, started, i = None, None, 3
        while i < len(words):
            if words[i].startswith(MARK):
                recorded = decode(words[i])
            elif words[i].startswith(FROM):
                started = unquote(words[i][len(FROM):])
            elif not words[i].startswith(TERMINFO):
                break
            i += 1
        return words[i:], True, recorded, started
    return words, False, None, None

def same_monitor(b, identity, words, folder):
    """Is this pane the monitor that is asked for? Yes when its identity is
    the same. Yes too when the same words were started in the same folder: a
    file they name may have appeared or gone since, which changes how a word
    reads but not which monitor it is.

    A pane the script did not start carries no record. It is read from its
    listed command and its listed folder, which is a best effort: that folder
    is where the program works now, not always where it started."""
    pane_words, _, recorded, started = argv(b)
    if pane_words is None:
        return False
    listed = b.get("cwd") or ""
    if (recorded if recorded is not None else normalize(pane_words, listed)) == identity:
        return True
    origin = started if started is not None else listed
    return bool(origin) and pane_words == words and os.path.realpath(origin) == os.path.realpath(folder)

def alive(b):
    return bool(b.get("live")) and b.get("exited") is None

def find(some_blocks, block_id):
    for b in some_blocks:
        if str(b.get("id")) == str(block_id):
            return b
    return None

def stop(code, words):
    sys.stderr.write(words + "\n")
    sys.exit(code)

def project_id(b):
    args = b.get("args") or []
    return (args[1] if len(args) > 1 else "") or ""

def project_company(b):
    args = b.get("args") or []
    return (args[0] if args else "") or ""

def resolve(all_blocks, spec, me):
    # A monitor goes beside a pane that sits in a tab.
    tabbed = [b for b in all_blocks if b["_place"] == "tab"]
    spec = spec.strip()
    low = spec.lower()
    if low in ("", "chat"):
        if not me:
            stop(4, "This was not started from a chat in HQ Desktop, so there is no chat to put it beside. Name a pane with --beside (see --list).")
        if not find(tabbed, me):
            stop(4, "The chat this was started from (pane %s) is not open in HQ Desktop any more." % me)
        return me
    if spec.isdigit():
        if not find(tabbed, spec):
            stop(4, "No open pane has the id %s (see --list)." % spec)
        return spec
    pages = [b for b in tabbed if kind(b) == "page"]
    if low == "mosaic":
        found = [b for b in tabbed if kind(b) == "mosaic"]
        if not found:
            stop(4, "The Mosaic has not been opened in HQ Desktop yet. Open it once, then try again.")
    elif low == "home":
        found = [b for b in pages if (b.get("program") or "").startswith("hq-board.")
                 and [a for a in (b.get("args") or []) if a][:1] in ([], ["home"])]
        if not found:
            stop(4, "Home is not open in HQ Desktop. Open Home, then try again.")
    elif low.startswith("project:"):
        # project:<id> or project:<company>/<id>.
        company, _, want = low.split(":", 1)[1].strip().strip("/").rpartition("/")
        if not want:
            stop(2, "Give the project's id after project:.")
        projects = [b for b in pages if (b.get("program") or "").startswith("hq-projects.")
                    and (not company or project_company(b).lower() == company)]
        # The whole id wins. Otherwise the start of the id or words from the
        # title will do, as long as they point at one project of one company.
        found = [b for b in projects if project_id(b).lower() == want]
        if not found:
            found = [b for b in projects if project_id(b).lower().startswith(want)
                     or want in (b.get("title") or "").lower()]
        asked = "%s/%s" % (company, want) if company else want
        if not found:
            stop(4, "The page of project %s is not open in HQ Desktop. Open that project, then try again." % asked)
        if len(set((project_company(b), project_id(b)) for b in found)) > 1:
            names = ", ".join("%s %s (%s/%s)" % (b.get("id"), b.get("title") or "", project_company(b), project_id(b)) for b in found[:6])
            stop(4, "More than one open project page matches \"%s\": %s. Give project:<company>/<whole id>, or the pane id." % (asked, names))
    else:
        found = [b for b in tabbed if low in (b.get("title") or "").lower()]
        if not found:
            stop(4, "No open pane has \"%s\" in its title (see --list)." % spec)
        if len(found) > 1:
            names = ", ".join("%s %s" % (b.get("id"), b.get("title")) for b in found[:6])
            stop(4, "More than one pane has \"%s\" in its title: %s. Give the id." % (spec, names))
    shown = [b for b in found if b["_shown"]]
    return str((shown or found)[0].get("id"))

def main():
    mode = sys.argv[1]
    rest = sys.argv[2:]
    for word in rest:
        try:
            word.encode("utf-8")
        except UnicodeEncodeError:
            stop(2, "An argument is not valid UTF-8 text, so the monitor cannot be told apart from others. Nothing was opened.")
    if mode == "identity":
        # identity FOLDER TERMINFO -- WORDS...: the words that record, in the
        # pane's own command, which monitor this is, the folder it starts in
        # and (when there is one) the asking session's terminal description
        # folder. Reads nothing from the app.
        print(encode(normalize(rest[3:], rest[0])))
        print(pack(FROM, rest[0]))
        if rest[1]:
            print(pack(TERMINFO, rest[1]))
        return
    all_blocks = blocks(load())
    if mode == "list":
        raw = "--raw" in rest
        for b in all_blocks:
            if raw:
                keep = ("id", "title", "cwd", "program", "args", "command", "workplane", "pip", "focused", "live", "exited", "keep_open")
                row = {k: b.get(k) for k in keep if b.get(k) not in (None, False, [], "")}
                row["tab"] = b["_tab"]
                row["place"] = b["_place"]
                row["kind"] = kind(b)
                print(json.dumps(row))
            else:
                ours = argv(b)[1]
                note = "  (monitor)" if ours else ""
                seen = "  shown" if b["_shown"] else ""
                print("%s  %s  %-8s  %s%s%s" % (b.get("id"), spot(b), kind(b), b.get("title") or b.get("program") or "", note, seen))
    elif mode == "resolve":
        print(resolve(all_blocks, rest[0], rest[1] if len(rest) > 1 else ""))
    elif mode == "running":
        # running FOLDER -- WORDS...: the pane that already runs this monitor.
        folder, words = rest[0], rest[2:]
        want = normalize(words, folder)
        for b in all_blocks:
            if alive(b) and same_monitor(b, want, words, folder):
                print("%s %s" % (b.get("id"), spot(b)))
                return
    elif mode == "state":
        b = find(all_blocks, rest[0])
        if not b:
            print("missing")
        elif alive(b):
            print("live %s%s" % (spot(b).replace(" ", "="), " floating" if b.get("pip") else ""))
        else:
            print("stopped %s" % spot(b).replace(" ", "="))
    elif mode == "ours":
        b = find(all_blocks, rest[0])
        if not b:
            stop(4, "No pane has the id %s." % rest[0])
        if not argv(b)[1]:
            stop(4, "Pane %s was not started by this script, so it is left alone. Close it in the app." % rest[0])

main()
PYEOF

need_mac() {
	platform="${HQ_DESKTOP_PLATFORM:-$(uname -s 2>/dev/null || echo unknown)}"
	[ "$platform" = Darwin ] || fail 6 "HQ Desktop panes work on macOS only for now, and this computer reports $platform. Nothing was changed."
}

find_python() {
	if [ -x /usr/bin/python3 ]; then
		PYTHON=/usr/bin/python3
	elif command -v python3 >/dev/null 2>&1; then
		PYTHON="$(command -v python3)"
	else
		fail 3 "python3 was not found. It is needed to read HQ Desktop's list of panes."
	fi
}

# The app's `tern` program: the override, then the app this session runs in,
# then the installed app. Nothing else is guessed.
find_tern() {
	TERN=""
	if [ -n "${HQ_DESKTOP_TERN_BIN:-}" ]; then
		[ -x "$HQ_DESKTOP_TERN_BIN" ] || return 1
		TERN="$HQ_DESKTOP_TERN_BIN"
		return 0
	fi
	if [ -n "${TERN_EXE:-}" ] && [ -x "${TERN_EXE:-}" ]; then
		TERN="$TERN_EXE"
		return 0
	fi
	for c in "/Applications/HQ Desktop.app/Contents/MacOS/tern" "$HOME/Applications/HQ Desktop.app/Contents/MacOS/tern"; do
		if [ -x "$c" ]; then
			TERN="$c"
			return 0
		fi
	done
	return 1
}

desktop_running() {
	case "${HQ_DESKTOP_RUNNING:-}" in
		1) return 0 ;;
		0) return 1 ;;
	esac
	pgrep -x "HQ Desktop" >/dev/null 2>&1 || pgrep -x hq-desktop >/dev/null 2>&1
}

need_desktop() {
	need_mac
	find_python
	find_tern || fail 3 "HQ Desktop with panes is not installed here (no tern program in the app). Run again with --where terminal to open the monitor in a Terminal window."
	desktop_running || fail 3 "HQ Desktop is not running, so there is no pane to put the monitor in. Open HQ Desktop, or run again with --where terminal to open it in a Terminal window."
}

query() {
	"$TERN" ls --json 2>/dev/null | "$PYTHON" -I -c "$PY" "$@"
}

# call ARGS...: one `tern` call. Its output (a new pane's id, or why it was
# refused) is left in $LAST. Under --dry-run it prints the call instead.
call() {
	if [ "$dry" = 1 ]; then
		printf 'would run:'
		printf ' %q' "$TERN" "$@"
		printf '\n'
		LAST="NEW-PANE"
		return 0
	fi
	LAST="$("$TERN" "$@" 2>&1)"
}

# Sync can drop a launcher's executable bit. It is set again only when the
# monitor is about to open, never on a refused call or under --dry-run, and
# it is taken back when the opening is then refused.
needs_x=0
made_runnable=0
make_runnable() {
	[ "$needs_x" = 1 ] || return 0
	if [ "$dry" = 1 ]; then
		printf 'would run: chmod u+x %q\n' "${cmd[0]}"
		return 0
	fi
	chmod u+x "${cmd[0]}" 2>/dev/null || fail 5 "The launcher is not executable and could not be made so: ${cmd[0]}. Nothing was opened."
	made_runnable=1
}

undo_runnable() {
	if [ "$made_runnable" = 1 ]; then
		chmod u-x "${cmd[0]}" 2>/dev/null || true
		made_runnable=0
	fi
}

refused() {
	undo_runnable
	fail 5 "HQ Desktop refused: $LAST"
}

# wrapper_name NAME: a file name that only this name maps to. Letters, digits,
# dots and underscores stay; every other byte becomes -XX (its hex value), so
# "Box Mon" and "Box-Mon" get different files.
wrapper_name() {
	out=""
	for hex in $(printf '%s' "$1" | od -An -v -tx1); do
		case "$hex" in
			3[0-9] | 4[1-9a-f] | 5[0-9a] | 6[1-9a-f] | 7[0-9a] | 2e | 5f) out="$out$(printf "\\x$hex")" ;;
			*) out="$out-$hex" ;;
		esac
	done
	printf '%s' "$out"
}

# The Terminal launcher is written in three checked steps. Any failure stops
# the run with exit 5 before anything is opened, so a stale launcher is never
# opened in place of the one asked for.
wrapper_fail() {
	rm -f "$cache/.new.$$" 2>/dev/null
	undo_runnable
	fail 5 "$1 Nothing was opened."
}

check_wrapper_place() {
	[ ! -L "$cache" ] || fail 5 "The folder for Terminal launchers is a link to somewhere else, so it is not used: $cache. Nothing was written or opened."
	if [ -L "$launcher" ] || { [ -e "$launcher" ] && [ ! -f "$launcher" ]; }; then
		fail 5 "The Terminal launcher's path holds something that is not a plain file, so it was not overwritten: $launcher. Nothing was opened."
	fi
}

write_wrapper() {
	mkdir -p "$cache" 2>/dev/null || wrapper_fail "The folder for Terminal launchers could not be made: $cache."
	base_real="$(cd "$base" 2>/dev/null && pwd -P)" || wrapper_fail "The folder for Terminal launchers could not be read: $base."
	cache_real="$(cd "$cache" 2>/dev/null && pwd -P)" || wrapper_fail "The folder for Terminal launchers could not be read: $cache."
	[ "$cache_real" = "$base_real/create-monitor" ] || wrapper_fail "The folder for Terminal launchers points somewhere else ($cache_real), so nothing was written."
	{ printf '%s\n' "$wrapper" >"$cache/.new.$$"; } 2>/dev/null || wrapper_fail "The Terminal launcher could not be written in $cache."
	chmod u+x "$cache/.new.$$" 2>/dev/null || wrapper_fail "The Terminal launcher could not be made executable in $cache."
	mv -f "$cache/.new.$$" "$launcher" 2>/dev/null || wrapper_fail "The Terminal launcher could not be put in place: $launcher."
}

where=""
beside="chat"
name=""
corner="br"
cwd="$PWD"
show=0
move=0
dry=0
mode="place"
target_block=""
raw=0
cmd=()

while [ "$#" -gt 0 ]; do
	case "$1" in
		--where) where="${2:-}"; shift; [ "$#" -gt 0 ] && shift ;;
		--beside) beside="${2:-}"; shift; [ "$#" -gt 0 ] && shift ;;
		--name) name="${2:-}"; shift; [ "$#" -gt 0 ] && shift ;;
		--corner) corner="${2:-}"; shift; [ "$#" -gt 0 ] && shift ;;
		--cwd) cwd="${2:-}"; shift; [ "$#" -gt 0 ] && shift ;;
		--show) show=1; shift ;;
		--move) move=1; shift ;;
		--dry-run) dry=1; shift ;;
		--list) mode="list"; shift ;;
		--raw) raw=1; shift ;;
		--check) mode="check"; target_block="${2:-}"; shift; [ "$#" -gt 0 ] && shift ;;
		--close) mode="close"; target_block="${2:-}"; shift; [ "$#" -gt 0 ] && shift ;;
		-h | --help) usage; exit 0 ;;
		--) shift; cmd=("$@"); break ;;
		*) usage >&2; fail 2 "Unknown option: $1" ;;
	esac
done

case "$mode" in
	list)
		need_desktop
		if [ "$raw" = 1 ]; then
			query list --raw
		else
			query list
		fi
		exit $?
		;;
	check)
		[ -n "$target_block" ] || fail 2 "--check needs a pane id."
		need_desktop
		state="$(query state "$target_block")" || exit $?
		case "$state" in
			missing)
				fail 4 "No pane has the id $target_block (see --list)."
				;;
			live*)
				printf '%s\n' "$state"
				"$TERN" capture "$target_block" 2>/dev/null | head -4
				exit 0
				;;
			*)
				# The monitor ended. What it printed is the reason, so it is shown.
				printf '%s\n' "$state"
				"$TERN" capture "$target_block" 2>/dev/null | head -12
				exit 5
				;;
		esac
		;;
	close)
		[ -n "$target_block" ] || fail 2 "--close needs a pane id."
		need_desktop
		query ours "$target_block" || exit $?
		call close "$target_block" || refused
		[ "$dry" = 1 ] || printf 'closed: pane %s\n' "$target_block"
		exit 0
		;;
esac

case "$where" in
	side | below | float | tab | mosaic | terminal) ;;
	"") usage >&2; fail 2 "Say where it goes with --where." ;;
	*) fail 2 "There is no place \"$where\". Use side, below, float, tab, mosaic or terminal." ;;
esac
case "$corner" in
	tl | tr | bl | br) ;;
	*) fail 2 "--corner is tl, tr, bl or br." ;;
esac
[ "${#cmd[@]}" -gt 0 ] || fail 2 "Give the monitor's command after --."

# The folder the monitor starts in, as a full path. A Terminal window starts
# in the home folder, so a relative one would not be found from there.
[ -n "$cwd" ] || fail 2 "--cwd needs a folder."
resolved="$(cd "$cwd" 2>/dev/null && pwd -P)" || fail 2 "The folder given with --cwd was not found: $cwd"
cwd="$resolved"

# A launcher named by a relative path is looked for in the folder this script
# is run from, then in the folder the monitor starts in. A bare name that is a
# program on the PATH stays a bare name, as it would in a shell, even if a
# file of that name lies in the folder. `type -P` finds programs on the PATH
# only, never a shell builtin or one of this script's own functions.
found_from() {
	if [ -f "$PWD/${cmd[0]}" ]; then
		cmd[0]="$PWD/${cmd[0]}"
	elif [ -f "$cwd/${cmd[0]}" ]; then
		cmd[0]="$cwd/${cmd[0]}"
	fi
}
case "${cmd[0]}" in
	/*) ;;
	*/*) found_from ;;
	*) type -P "${cmd[0]}" >/dev/null 2>&1 || found_from ;;
esac
# Only a launcher that was found as a file can need its executable bit; a
# bare program name is left to the PATH.
case "${cmd[0]}" in
	/*)
		if [ -f "${cmd[0]}" ] && [ ! -x "${cmd[0]}" ]; then
			needs_x=1
		fi
		;;
esac
if [ -z "$name" ]; then
	name="$(basename "${cmd[0]}")"
	name="${name%.command}"
	name="${name%.sh}"
fi

old=""
old_spot=""

if [ "$where" = terminal ]; then
	need_mac
	# With the app open, a copy that already runs in a pane is reused, as for
	# every other place. With the app closed there is no list of panes to read.
	if find_tern && desktop_running; then
		find_python
		existing="$(query running "$cwd" -- "${cmd[@]}")" || exit $?
		if [ -n "$existing" ]; then
			old="${existing%% *}"
			old_spot="${existing#* }"
			[ "$move" != 1 ] || fail 2 "A copy already runs in HQ Desktop (pane $old), and a pane cannot be moved into a Terminal window. Close that pane first with --close, or leave the monitor where it is."
			printf 'already running in HQ Desktop: pane %s, %s. No second copy was started.\n' "$old" "$old_spot"
			if [ "$show" = 1 ] && [ "${old_spot%% *}" = tab ]; then
				call focus "$old" || refused
			fi
			printf 'block=%s\n' "$old"
			exit 0
		fi
	fi
	case "${cmd[0]}" in
		*.command) single=1 ;;
		*) single=0 ;;
	esac
	if [ "${#cmd[@]}" -eq 1 ] && [ "$single" = 1 ] && [ -f "${cmd[0]}" ]; then
		launcher="${cmd[0]}"
		make_runnable
	else
		base="${XDG_CACHE_HOME:-$HOME/.cache}"
		cache="$base/create-monitor"
		launcher="$cache/$(wrapper_name "$name").command"
		# The launcher starts the monitor through the same wrapper a pane
		# uses, so the window gets its title and the terminal check runs.
		wrapper="$(
			printf '#!/bin/bash\ncd %q || exit 1\nexec /bin/bash %q %q' "$cwd" "$titled" "$name"
			printf ' %q' "${cmd[@]}"
		)"
		if [ "$dry" = 1 ]; then
			make_runnable
			printf 'would write %s:\n%s\n' "$launcher" "$wrapper"
		else
			check_wrapper_place
			make_runnable
			write_wrapper
		fi
	fi
	if [ "$dry" = 1 ]; then
		printf 'would run: open %q\n' "$launcher"
	else
		if ! open "$launcher"; then
			undo_runnable
			fail 5 "The Terminal window did not open."
		fi
		printf 'opened: %s in a Terminal window\n' "$name"
	fi
	exit 0
fi

need_desktop

# One copy per monitor: a pane that already runs the monitor with this
# identity is reused.
existing="$(query running "$cwd" -- "${cmd[@]}")" || exit $?
if [ -n "$existing" ]; then
	old="${existing%% *}"
	old_spot="${existing#* }"
	if [ "$move" != 1 ]; then
		case "$old_spot" in
			tab\ *)
				printf 'already open: pane %s in %s. No second copy was started (use --move to bring it here).\n' "$old" "$old_spot"
				if [ "$show" = 1 ]; then
					call focus "$old" || refused
				fi
				;;
			*)
				printf 'already running: pane %s is %s in HQ Desktop. No second copy was started. Bring it back in the app to see it.\n' "$old" "$old_spot"
				;;
		esac
		printf 'block=%s\n' "$old"
		exit 0
	fi
	case "$old_spot" in
		tab\ *) ;;
		*) fail 4 "The running copy (pane $old) is $old_spot in HQ Desktop, so it cannot be moved from here. Bring it back in the app first." ;;
	esac
fi

anchor=""
case "$where" in
	side | below | float)
		anchor="$(query resolve "$beside" "${TERN_PANE:-}")" || exit $?
		;;
	mosaic)
		anchor="$(query resolve mosaic "")" || exit $?
		;;
esac

# What the script records rides in the pane's own command: which monitor this
# is and the folder it starts in, so a later call recognizes it whatever
# folder the program has moved to since, and the terminal description folder
# of this session, for the wrapper's terminal check.
session_terminfo=""
if [ -n "${TERMINFO:-}" ] && [ -d "${TERMINFO:-}" ]; then
	session_terminfo="$TERMINFO"
fi
recorded="$("$PYTHON" -I -c "$PY" identity "$cwd" "$session_terminfo" -- "${cmd[@]}")" || fail 5 "The monitor's identity could not be worked out, so nothing was opened."
marks=()
while IFS= read -r mark; do
	marks+=("$mark")
done <<EOF
$recorded
EOF
launch=(--cwd "$cwd" -- /bin/bash "$titled" "$name" "${marks[@]}" "${cmd[@]}")
new=""

if [ -n "$old" ]; then
	new="$old"
	case "$where" in
		side) call move "$old" right-of "$anchor" || refused ;;
		below) call move "$old" below "$anchor" || refused ;;
		float) call pip "$old" --over "$anchor" --corner "$corner" || refused ;;
		tab) call move "$old" new-tab || refused ;;
		mosaic) call move "$old" right-of "$anchor" || refused ;;
	esac
else
	# Every check has passed and a pane is about to open.
	make_runnable
	case "$where" in
		side)
			call split "$anchor" right "${launch[@]}" || refused
			new="$LAST"
			;;
		below)
			call split "$anchor" down "${launch[@]}" || refused
			new="$LAST"
			;;
		float)
			call split "$anchor" right "${launch[@]}" || refused
			new="$LAST"
			if ! call pip "$new" --over "$anchor" --corner "$corner"; then
				printf 'It opened beside the pane, but would not float: %s\n' "$LAST" >&2
			fi
			;;
		tab)
			call new tab "${launch[@]}" || refused
			new="$LAST"
			;;
		mosaic)
			call new tab "${launch[@]}" || refused
			new="$LAST"
			if ! call move "$new" right-of "$anchor"; then
				printf 'It opened in a tab of its own, but would not go on the Mosaic: %s\n' "$LAST" >&2
			fi
			;;
	esac
fi

# A tab that holds only the monitor takes the monitor's name. A pane beside a
# chat is never renamed this way: that would rename the chat's tab.
if [ "$where" = tab ]; then
	call rename tab "$new" "$name" || true
fi
if [ "$show" = 1 ]; then
	call focus "$new" || true
fi

if [ "$dry" = 1 ]; then
	exit 0
fi

tries="${HQ_DESKTOP_WAIT_TRIES:-6}"
case "$tries" in
	'' | *[!0-9]*) tries=6 ;;
esac
state="missing"
n=0
while :; do
	state="$(query state "$new")"
	case "$state" in
		live*) break ;;
	esac
	n=$((n + 1))
	[ "$n" -lt "$tries" ] || break
	sleep 0.5
done
case "$state" in
	live*)
		printf 'placed: %s, pane %s, %s (%s)\n' "$name" "$new" "${state#live }" "$where"
		printf 'block=%s\n' "$new"
		;;
	*)
		fail 5 "The pane opened (id $new) but the monitor is not running in it: $state. Run --check $new to read what it printed."
		;;
esac
