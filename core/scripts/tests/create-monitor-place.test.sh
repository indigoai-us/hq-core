#!/usr/bin/env bash
# hq-core: public
# Runs the create-monitor launcher against a stand-in for HQ Desktop's own
# program. The stand-in records every call and answers the list of panes from
# a file, so nothing here needs a Mac, a running app, the network or the clock.
# Every case runs; the script exits 1 at the end when any check failed.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SRC="$ROOT/.claude/skills/create-monitor/scripts"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
pass=0
failed=0
case_failed=0
fail() {
  failed=$((failed + 1))
  echo "FAIL: $*" >&2
  if [ "$case_failed" = 0 ]; then
    echo "--- output:" >&2
    cat "$TMP/out" >&2 2>/dev/null || true
    echo "--- calls:" >&2
    cat "$CASE/calls" >&2 2>/dev/null || true
  fi
  case_failed=1
}
ok() {
  if [ "$case_failed" = 0 ]; then
    pass=$((pass + 1))
    printf '  ok %s\n' "$1"
  else
    printf '  NOT OK %s\n' "$1" >&2
  fi
  case_failed=0
}

command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 is needed by place-monitor.sh" >&2; exit 1; }

# The scripts run from a copy, so the path of run-titled.sh has no spaces
# whatever the checkout is called.
mkdir -p "$TMP/skill" "$TMP/bin" "$TMP/home" "$TMP/work/tools" "$TMP/work/sub" "$TMP/mon" "$TMP/dir-a" "$TMP/dir-b"
cp "$SRC/place-monitor.sh" "$SRC/run-titled.sh" "$TMP/skill/"
RUN="$TMP/skill/place-monitor.sh"
WRAPPER="$TMP/skill/run-titled.sh"
TITLED="$(cd "$TMP/skill" && pwd -P)/run-titled.sh"
WORK="$(cd "$TMP/work" && pwd -P)"
MON_DIR="$(cd "$TMP/mon" && pwd -P)"
DIR_A="$(cd "$TMP/dir-a" && pwd -P)"
DIR_B="$(cd "$TMP/dir-b" && pwd -P)"
CACHE="$TMP/home/.cache/create-monitor"
CASE="$TMP/none"

# Two folders that each hold a script and a launcher of the same name, a
# folder named like a plain-word argument, and a file named like one.
: > "$TMP/dir-a/mon.py"
: > "$TMP/dir-b/mon.py"
: > "$TMP/dir-a/run.sh"
: > "$TMP/dir-b/run.sh"
mkdir -p "$TMP/dir-b/status"
: > "$TMP/dir-b/report"

# The stand-in for the app's program. One line per call, arguments joined
# with "|". `ls` answers from panes.json, or after.json once a pane was opened.
cat > "$TMP/bin/tern" <<'FAKE'
#!/usr/bin/env bash
line=""
for a in "$@"; do line="$line|$a"; done
printf '%s\n' "${line#|}" >> "$CASE/calls"
case "$1" in
  ls)
    if [ -f "$CASE/placed" ] && [ -f "$CASE/after.json" ]; then
      cat "$CASE/after.json"
    else
      cat "$CASE/panes.json"
    fi
    ;;
  split | new)
    if [ -f "$CASE/refuse" ]; then cat "$CASE/refuse" >&2; exit 1; fi
    : > "$CASE/placed"
    cat "$CASE/new-id"
    ;;
  capture) cat "$CASE/screen" ;;
  *)
    if [ -f "$CASE/refuse-$1" ]; then cat "$CASE/refuse-$1" >&2; exit 1; fi
    ;;
esac
FAKE
cat > "$TMP/bin/open" <<'FAKE'
#!/usr/bin/env bash
printf 'open|%s\n' "$1" >> "$CASE/calls"
FAKE
# A program on the PATH with an invented name, for the bare-name cases.
printf '#!/bin/sh\n' > "$TMP/bin/boxtop"
# The stand-in for the terminal description lookup (infocmp). It finds a type
# when a file of that name lies in $TERMINFO, or in the folder that plays the
# system's own descriptions.
cat > "$TMP/bin/lookup" <<'FAKE'
#!/bin/sh
[ -n "${TERMINFO:-}" ] && [ -f "$TERMINFO/$1" ] && exit 0
[ -n "${STUB_SYSTEM_DB:-}" ] && [ -f "$STUB_SYSTEM_DB/$1" ] && exit 0
exit 1
FAKE
# A monitor that only says which terminal settings it was started with.
cat > "$TMP/bin/probe" <<'FAKE'
#!/bin/sh
printf 'TERM=%s TERMINFO=%s\n' "${TERM-unset}" "${TERMINFO-unset}"
FAKE
cp "$TMP/bin/probe" "$TMP/bin/suprobe"
chmod +x "$TMP/bin/tern" "$TMP/bin/open" "$TMP/bin/boxtop" "$TMP/bin/lookup" "$TMP/bin/probe" "$TMP/bin/suprobe"
# The same probe, marked to run with its owner's rights the way the system
# `top` is. A script ignores the mark when it runs; the wrapper only reads it.
chmod u+s "$TMP/bin/suprobe"
LOOKUP="$TMP/bin/lookup"
mkdir -p "$TMP/pane-ti" "$TMP/session ti" "$TMP/empty-ti" "$TMP/system-db"
: > "$TMP/pane-ti/xterm-kitty"
: > "$TMP/session ti/xterm-kitty"

# Pane lists. Ids are small invented numbers.
# term ID TITLE FOLDER COMMAND [dead]: a pane that runs a command. FOLDER is
# the folder the app lists for it, which is where its program works now.
term() {
  local state='"exited":null,"live":true'
  [ "${5:-live}" = live ] || state='"exited":1,"live":false'
  printf '{"id":%s,"title":"%s","cwd":"%s","program":"/bin/zsh","args":["-c","x"],"command":"%s",%s}' "$1" "$2" "$3" "$4" "$state"
}
# ours NAME IDENTITY FOLDER WORDS: the command line of a pane this script
# started: the wrapper, the name, what the script recorded, the command.
ours() { printf '/bin/bash %s %s monitor-id:%s monitor-folder:%s %s' "$TITLED" "$1" "$2" "$3" "$4"; }
# id_only NAME IDENTITY WORDS: the same from before the start folder was recorded.
id_only() { printf '/bin/bash %s %s monitor-id:%s %s' "$TITLED" "$1" "$2" "$3"; }
# page ID TITLE PROGRAM ARGS-JSON: one of the app's own pages.
page() {
  printf '{"id":%s,"title":"%s","cwd":"/home","program":"%s","args":%s,"command":null,"exited":null,"live":true}' "$1" "$2" "$3" "$4"
}
# tabj NUMBER BLOCKS [shown]
tabj() {
  printf '{"id":%s,"number":%s,"name":null,"shown":%s,"blocks":[%s]}' "$1" "$1" "${3:-false}" "$2"
}
# panes TABS [PARKED-BLOCKS]
panes() {
  printf '{"sessions":[{"id":1,"name":"Default","shown":true,"tabs":[%s],"parked":[%s]}],"detached":[]}\n' "$1" "${2:-}"
}

BOX_ID="/opt/mon/boxmon,--local"
MOSAIC="$(tabj 1 '{"id":404,"title":"","cwd":"/home","program":"","args":[],"command":null,"workplane":true,"exited":null,"live":false}')"
CHAT="$(tabj 2 "$(term 101 "Planning chat" /home "tern acp claude --resume demo")" true)"
HOME_TAB="$(tabj 3 "$(page 202 Home hq-board.board '["home","today",""]')")"
PROJECT="$(tabj 4 "$(page 303 "Alpha launch" hq-projects.board '["northwind","alpha-launch-1a2b",""]')")"
OWNERS="$(tabj 5 "$(term 505 othermon /home /opt/mon/othermon)")"
NOTES="$(tabj 6 "$(term 707 "Notes one" /home "/bin/zsh -l"),$(term 708 "Notes two" /home "/bin/zsh -l")")"
OURS_BLOCK="$(term 606 boxmon /somewhere/else "$(ours boxmon "$BOX_ID" /started/here "/opt/mon/boxmon --local")")"
OURS="$(tabj 7 "$OURS_BLOCK")"
NEW_LIVE="$(tabj 9 "$(term 900 boxmon "$MON_DIR" "$(ours boxmon "$BOX_ID" "$MON_DIR" "/opt/mon/boxmon --local")")")"
NEW_DEAD="$(tabj 9 "$(term 900 boxmon "$MON_DIR" "$(ours boxmon "$BOX_ID" "$MON_DIR" "/opt/mon/boxmon --local")" dead)")"
ALL="$MOSAIC,$CHAT,$HOME_TAB,$PROJECT,$OWNERS,$NOTES"

# new_case NAME [TABS] [PARKED-BLOCKS]: a fresh folder of answers for the stand-in.
new_case() {
  CASE="$TMP/case-$1"
  mkdir -p "$CASE"
  panes "${2:-$ALL}" "${3:-}" > "$CASE/panes.json"
  panes "${2:-$ALL},$NEW_LIVE" "${3:-}" > "$CASE/after.json"
  echo 900 > "$CASE/new-id"
  : > "$CASE/calls"
  rm -rf "$TMP/home/.cache"
  RUNNING=1
  PLATFORM=Darwin
  PANE=101
  TERNBIN="$TMP/bin/tern"
  SESSION_TI=""
}

# place ARGS...: run the script with nothing inherited from this machine.
place() {
  rc=0
  (cd "$TMP/work" && env -i PATH="$TMP/bin:$PATH" HOME="$TMP/home" CASE="$CASE" \
    HQ_DESKTOP_TERN_BIN="$TERNBIN" HQ_DESKTOP_RUNNING="$RUNNING" \
    HQ_DESKTOP_PLATFORM="$PLATFORM" HQ_DESKTOP_WAIT_TRIES=1 TERN_PANE="$PANE" \
    TERMINFO="$SESSION_TI" \
    bash "$RUN" "$@") > "$TMP/out" 2>&1 || rc=$?
}
# wrap SETTING... COMMAND...: run a command (the wrapper) with only the given
# terminal settings and the stand-in lookup.
wrap() {
  rc=0
  env -i PATH="$TMP/bin:$PATH" HQ_MONITOR_TERMINFO_LOOKUP="$LOOKUP" "$@" > "$TMP/out" 2>&1 || rc=$?
}

calls() { grep -v '^ls|' "$CASE/calls" || true; }
called() { calls | grep -qxF -- "$1" || fail "$CASE: expected the call: $1"; }
count() { [ "$(calls | wc -l | tr -d ' ')" = "$1" ] || fail "$CASE: expected $1 call(s) besides ls"; }
untouched() { [ ! -s "$CASE/calls" ] || fail "$CASE: the app's program must not be called at all"; }
has() { grep -qF -- "$1" "$TMP/out" || fail "$CASE: expected output: $1"; }
hasnt() { ! grep -qF -- "$1" "$TMP/out" || fail "$CASE: must not say: $1"; }
code() { [ "$rc" = "$1" ] || fail "$CASE: expected exit $1, got $rc"; }
mode_of() { ls -l "$1" | cut -c1-10; }
# plain_file NAME: a launcher in the work folder that is not executable yet.
plain_file() {
  printf '#!/bin/sh\n' > "$TMP/work/tools/$1"
  chmod 644 "$TMP/work/tools/$1"
  BEFORE="$(mode_of "$TMP/work/tools/$1")"
}
same_mode() { [ "$(mode_of "$TMP/work/tools/$1")" = "$BEFORE" ] || fail "$CASE: the launcher's mode changed from $BEFORE to $(mode_of "$TMP/work/tools/$1")"; }

# started FOLDER NAME IDENTITY WORDS...: what the app is asked to start. The
# wrapper, the pane's name, the two words the script records (which monitor
# this is, the folder it starts in), then the command.
started() {
  local folder="$1" name="$2" id="$3" line word
  shift 3
  line="--cwd|$folder|--|/bin/bash|$TITLED|$name|monitor-id:$id|monitor-folder:$folder"
  for word in "$@"; do line="$line|$word"; done
  printf '%s' "$line"
}
LAUNCH="$(started "$MON_DIR" boxmon "$BOX_ID" /opt/mon/boxmon --local)"
MON=(--cwd "$MON_DIR" -- /opt/mon/boxmon --local)

# ── Each place builds the right call ─────────────────────────────────────
new_case side
place --where side "${MON[@]}"
code 0; called "split|101|right|$LAUNCH"; count 1
has "placed: boxmon, pane 900"; has "block=900"
ok "side opens to the right of the chat the session runs in"

new_case below
place --where below "${MON[@]}"
code 0; called "split|101|down|$LAUNCH"; count 1; has "block=900"
ok "below opens under the chat"

new_case float
place --where float --corner tl "${MON[@]}"
code 0; called "split|101|right|$LAUNCH"; called "pip|900|--over|101|--corner|tl"; count 2
ok "float opens a pane, then floats it over the chat in the asked corner"

new_case float-refused
echo "cannot float this pane" > "$CASE/refuse-pip"
place --where float "${MON[@]}"
code 0; has "would not float: cannot float this pane"; has "block=900"
ok "a pane that will not float stays beside the chat and says so"

new_case tab
place --where tab "${MON[@]}"
code 0; called "new|tab|$LAUNCH"; called "rename|tab|900|boxmon"; count 2
ok "tab opens a tab of its own and names that tab"

new_case mosaic
place --where mosaic "${MON[@]}"
code 0; called "new|tab|$LAUNCH"; called "move|900|right-of|404"; count 2
ok "mosaic opens it, then moves it beside the Mosaic pane"

new_case beside-home
place --where side --beside home "${MON[@]}"
code 0; called "split|202|right|$LAUNCH"; count 1
ok "--beside home finds the open Home page"

new_case beside-project
place --where side --beside project:alpha-launch "${MON[@]}"
code 0; called "split|303|right|$LAUNCH"; count 1
ok "--beside project:<id> finds that project's open page by the start of its id"

new_case beside-id
place --where below --beside 505 "${MON[@]}"
code 0; called "split|505|down|$LAUNCH"; count 1
ok "--beside <pane id> uses that pane"

new_case beside-title
place --where side --beside "planning" "${MON[@]}"
code 0; called "split|101|right|$LAUNCH"; count 1
ok "--beside <title words> finds the one pane with those words"

new_case name
place --where side --name "Box Mon" "${MON[@]}"
code 0; called "split|101|right|$(started "$MON_DIR" "Box Mon" "$BOX_ID" /opt/mon/boxmon --local)"
[ -z "$(calls | grep '^rename' || true)" ] || fail "$CASE: a pane beside a chat must never be renamed"
ok "--name titles the pane through run-titled.sh, never through rename"

new_case relative
plain_file mon.sh
place --where side --cwd "$MON_DIR" -- tools/mon.sh
code 0; called "split|101|right|$(started "$MON_DIR" mon "$WORK/tools/mon.sh" "$WORK/tools/mon.sh")"
[ -x "$TMP/work/tools/mon.sh" ] || fail "$CASE: the launcher should be made executable when the pane opens"
ok "a relative launcher becomes a full path, is made executable, and names the pane"

new_case relative-from-start-folder
place --where side --cwd "$DIR_A" -- ./run.sh
code 0; called "split|101|right|$(started "$DIR_A" run "$DIR_A/run.sh" "$DIR_A/./run.sh")"; count 1
ok "a relative launcher that only lies in the start folder is found there"

new_case relative-calling-folder-first
: > "$TMP/work/run.sh"
place --where side --cwd "$DIR_A" -- ./run.sh
code 0; called "split|101|right|$(started "$DIR_A" run "$WORK/run.sh" "$WORK/./run.sh")"; count 1
rm -f "$TMP/work/run.sh"
ok "a relative launcher that lies in both folders is taken from the folder the script is run from"

new_case local-file-named-like-a-function
: > "$TMP/work/query"
place --where side --cwd "$MON_DIR" -- query
code 0; called "split|101|right|$(started "$MON_DIR" query "$WORK/query" "$WORK/query")"; count 1
rm -f "$TMP/work/query"
ok "a local file is run from here even when a shell function or builtin has its name"

new_case show-new
place --where side --show "${MON[@]}"
code 0; called "split|101|right|$LAUNCH"; called "focus|900"; count 2
ok "--show on a new placement brings the new pane into view"

new_case passes-session-terminfo
SESSION_TI="$TMP/session ti"
place --where side "${MON[@]}"
code 0; called "split|101|right|--cwd|$MON_DIR|--|/bin/bash|$TITLED|boxmon|monitor-id:$BOX_ID|monitor-folder:$MON_DIR|monitor-terminfo:${SESSION_TI// /%20}|/opt/mon/boxmon|--local"; count 1
ok "the asking session's terminal description folder rides along, written without a space"

new_case argument-not-utf8
place --where side --cwd "$MON_DIR" -- /opt/mon/boxmon "$(printf 'bad\377name')"
code 2; count 0; has "not valid UTF-8"; hasnt "Traceback"
ok "an argument that is not valid UTF-8 is refused with one plain line"

# ── The wrapper ──────────────────────────────────────────────────────────
new_case wrapper-drops-notes
wrap TERM=xterm-kitty TERMINFO="$TMP/pane-ti" bash "$WRAPPER" Title monitor-id:whatever monitor-folder:/somewhere "monitor-terminfo:$TMP/pane-ti" /bin/echo ran-it
code 0; has "ran-it"; hasnt "monitor-"
ok "the wrapper drops the words the script recorded and runs the command"

new_case wrapper-terminal-found
wrap TERM=xterm-kitty TERMINFO="$TMP/pane-ti" bash "$WRAPPER" Title "$TMP/bin/probe"
code 0; has "TERM=xterm-kitty TERMINFO=$TMP/pane-ti"
ok "a terminal type the pane can describe is left as it is"

new_case wrapper-terminal-from-session
wrap TERM=xterm-kitty TERMINFO="$TMP/empty-ti" bash "$WRAPPER" Title "monitor-terminfo:$TMP/session%20ti" "$TMP/bin/probe"
code 0; has "TERM=xterm-kitty TERMINFO=$TMP/session ti"
ok "a pane without the description takes the asking session's folder when that holds it"

new_case wrapper-terminal-fallback
wrap TERM=xterm-kitty TERMINFO="$TMP/empty-ti" bash "$WRAPPER" Title "monitor-terminfo:$TMP/empty-ti" "$TMP/bin/probe"
code 0; has "TERM=xterm-256color"
ok "a terminal type nobody can describe falls back to the type every Mac describes"

new_case wrapper-terminal-own-rights-program
[ -u "$TMP/bin/suprobe" ] || fail "$CASE: this machine would not mark the probe to run with its owner's rights, so the case cannot run"
wrap TERM=xterm-kitty TERMINFO="$TMP/pane-ti" bash "$WRAPPER" Title "$TMP/bin/suprobe"
code 0; has "TERM=xterm-256color"
ok "a program that runs with its owner's rights ignores per-user descriptions, so it gets the fallback type"

new_case wrapper-terminal-own-rights-bare-name
wrap TERM=xterm-kitty TERMINFO="$TMP/pane-ti" bash "$WRAPPER" Title suprobe
code 0; has "TERM=xterm-256color"
ok "the same holds when the program is given by bare name and found on the PATH"

new_case wrapper-terminal-own-rights-system-describes
: > "$TMP/system-db/xterm-kitty"
wrap TERM=xterm-kitty TERMINFO="$TMP/pane-ti" STUB_SYSTEM_DB="$TMP/system-db" bash "$WRAPPER" Title "$TMP/bin/suprobe"
code 0; has "TERM=xterm-kitty TERMINFO=$TMP/pane-ti"
rm -f "$TMP/system-db/xterm-kitty"
ok "when the system itself describes the type, such a program keeps it"

new_case wrapper-terminal-no-lookup
LOOKUP="$TMP/bin/absent"
wrap TERM=xterm-kitty TERMINFO="$TMP/empty-ti" bash "$WRAPPER" Title "$TMP/bin/probe"
LOOKUP="$TMP/bin/lookup"
code 0; has "TERM=xterm-kitty TERMINFO=$TMP/empty-ti"
ok "with no lookup program to ask, the wrapper changes nothing"

# ── One copy per monitor ─────────────────────────────────────────────────
new_case reuse "$ALL,$OURS"
place --where side "${MON[@]}"
code 0; count 0; has "already open: pane 606 in tab 7"; has "block=606"
ok "a launcher given by full path is reused whatever folder it started in"

new_case reuse-show "$ALL,$OURS"
place --where side --show "${MON[@]}"
code 0; called "focus|606"; count 1
ok "--show on a running monitor only brings it into view"

new_case reuse-multiword-name "$ALL,$(tabj 7 "$(term 616 "Box Mon" /somewhere/else "$(ours "'Box Mon'" "$BOX_ID" /started/here "/opt/mon/boxmon --local")")")"
place --where side --name "Box Mon" "${MON[@]}"
code 0; count 0; has "already open: pane 616 in tab 7"; has "block=616"
ok "a running monitor with a name of several words is recognized and reused"

new_case reuse-old-wrapper "$ALL,$(tabj 7 "$(term 646 boxmon /somewhere/else "/bin/bash $TITLED boxmon /opt/mon/boxmon --local")")"
place --where side "${MON[@]}"
code 0; count 0; has "already open: pane 646 in tab 7"
ok "a pane from before anything was recorded is still recognized by its command"

new_case reuse-id-only-wrapper "$ALL,$(tabj 7 "$(term 647 boxmon /somewhere/else "$(id_only boxmon "$BOX_ID" "/opt/mon/boxmon --local")")")"
place --where side "${MON[@]}"
code 0; count 0; has "already open: pane 647 in tab 7"
ok "a pane from before the start folder was recorded is still recognized by its identity"

new_case reuse-with-session-terminfo "$ALL,$(tabj 7 "$(term 648 boxmon /somewhere/else "/bin/bash $TITLED boxmon monitor-id:$BOX_ID monitor-folder:/started/here monitor-terminfo:/some/terminfo /opt/mon/boxmon --local")")"
place --where side "${MON[@]}"
code 0; count 0; has "already open: pane 648 in tab 7"
ok "the terminal description word is not taken for part of the command"

new_case other-args "$ALL,$OURS"
place --where side --cwd "$MON_DIR" -- /opt/mon/boxmon
code 0; called "split|101|right|$(started "$MON_DIR" boxmon /opt/mon/boxmon /opt/mon/boxmon)"; count 1
ok "the same program with other arguments is a different monitor"

SPACED="$(tabj 7 "$(term 656 boxmon /somewhere/else "$(ours boxmon "/opt/mon/boxmon,--title,Ops%20board" /started/here "/opt/mon/boxmon --title 'Ops board'")")")"
new_case argument-with-spaces
place --where side --cwd "$MON_DIR" -- /opt/mon/boxmon --title "Ops board"
code 0; called "split|101|right|$(started "$MON_DIR" boxmon "/opt/mon/boxmon,--title,Ops%20board" /opt/mon/boxmon --title "Ops board")"; count 1
ok "an argument with a space is kept whole and written into the identity without a space"

new_case argument-with-spaces-reuse "$ALL,$SPACED"
place --where side --cwd "$MON_DIR" -- /opt/mon/boxmon --title "Ops board"
code 0; count 0; has "already open: pane 656 in tab 7"
ok "a monitor with an argument that has a space is recognized again"

new_case argument-with-spaces-differs "$ALL,$SPACED"
place --where side --cwd "$MON_DIR" -- /opt/mon/boxmon --title Ops board
code 0; count 1; hasnt "already open"
ok "two words are not the same as one argument with a space"

new_case reuse-parked "$ALL" "$OURS_BLOCK"
place --where side "${MON[@]}"
code 0; count 0; has "already running: pane 606 is parked"; has "block=606"
ok "a copy that was set aside in the app still counts as running"

new_case move-parked "$ALL" "$OURS_BLOCK"
place --where side --move "${MON[@]}"
code 4; count 0; has "cannot be moved from here"
ok "--move leaves a set-aside copy alone and says to bring it back first"

new_case move-side "$ALL,$OURS"
place --where side --move "${MON[@]}"
code 0; called "move|606|right-of|101"; count 1; has "placed: boxmon, pane 606"
ok "--move brings the running copy beside the chat"

new_case move-float "$ALL,$OURS"
place --where float --move "${MON[@]}"
code 0; called "pip|606|--over|101|--corner|br"; count 1
ok "--move to float floats the running copy"

new_case move-tab "$ALL,$OURS"
place --where tab --move "${MON[@]}"
code 0; called "move|606|new-tab"; called "rename|tab|606|boxmon"; count 2
ok "--move to tab gives the running copy its own tab"

new_case move-mosaic "$ALL,$OURS"
place --where mosaic --move "${MON[@]}"
code 0; called "move|606|right-of|404"; count 1
ok "--move to mosaic puts the running copy on the Mosaic"

# ── Which monitor is which ───────────────────────────────────────────────
# A bare program name is one monitor from any folder.
new_case bare-name-any-folder "$ALL,$(tabj 8 "$(term 828 boxtop "$DIR_A" "$(ours boxtop boxtop "$DIR_A" boxtop)")")"
place --where side --cwd "$DIR_B" -- boxtop
code 0; count 0; has "already open: pane 828 in tab 8"
ok "a bare program name started in one folder is reused from another"

new_case bare-name-foreign-pane "$ALL,$(tabj 8 "$(term 838 boxtop "$DIR_A" boxtop)")"
place --where side --cwd "$DIR_B" -- boxtop
code 0; count 0; has "already open: pane 838 in tab 8"
ok "a bare program name in a pane the script did not start is reused from another folder"

new_case bare-name-old-wrapper "$ALL,$(tabj 8 "$(term 848 boxtop "$DIR_A" "/bin/bash $TITLED boxtop boxtop")")"
place --where side --cwd "$DIR_B" -- boxtop
code 0; count 0; has "already open: pane 848 in tab 8"
ok "a bare program name in a pane from before anything was recorded is reused from another folder"

new_case bare-name-on-path-stays-bare
: > "$TMP/work/boxtop"
place --where side --cwd "$MON_DIR" -- boxtop
code 0; called "split|101|right|$(started "$MON_DIR" boxtop boxtop boxtop)"; count 1
rm -f "$TMP/work/boxtop"
ok "a program on the PATH stays a bare name even when the folder holds a file of that name"

new_case bare-file-not-on-path
: > "$TMP/work/localmon"
place --where side --cwd "$MON_DIR" -- localmon
code 0; called "split|101|right|$(started "$MON_DIR" localmon "$WORK/localmon" "$WORK/localmon")"; count 1
rm -f "$TMP/work/localmon"
ok "a bare name that is no program on the PATH but a file here is run from here"

new_case folder-dependent-command-is-one-monitor "$ALL,$(tabj 8 "$(term 829 npm "$DIR_A" "$(ours npm "npm,run,monitor" "$DIR_A" "npm run monitor")")")"
place --where side --cwd "$DIR_B" -- npm run monitor
code 0; count 0; has "already open: pane 829 in tab 8"
ok "a command that depends on its folder without naming a file there counts as one monitor"

# The same script name in two folders, each holding the file, is two monitors.
PY_A="$(tabj 8 "$(term 808 mon "$DIR_A" "$(ours mon "python3,$DIR_A/mon.py" "$DIR_A" "python3 mon.py")")")"
new_case folder-other "$ALL,$PY_A"
place --where side --cwd "$DIR_B" -- python3 mon.py
code 0; called "split|101|right|$(started "$DIR_B" python3 "python3,$DIR_B/mon.py" python3 mon.py)"; count 1
hasnt "already open"
ok "python3 mon.py in another folder that has its own mon.py is another monitor"

new_case folder-same "$ALL,$PY_A"
place --where side --cwd "$DIR_A" -- python3 mon.py
code 0; count 0; has "already open: pane 808 in tab 8"
ok "python3 mon.py in the same folder is the running monitor, and is reused"

new_case folder-move "$ALL,$PY_A"
place --where below --move --cwd "$DIR_B" -- python3 mon.py
code 0; called "split|101|down|$(started "$DIR_B" python3 "python3,$DIR_B/mon.py" python3 mon.py)"; count 1
[ -z "$(calls | grep '^move' || true)" ] || fail "$CASE: --move must not move another folder's monitor"
ok "--move never moves the monitor that runs another folder's script"

new_case folder-file-argument "$ALL,$(tabj 8 "$(term 818 mon "$DIR_A" "$(ours pyrun "/opt/mon/pyrun,$DIR_A/mon.py" "$DIR_A" "/opt/mon/pyrun mon.py")")")"
place --where side --cwd "$DIR_B" -- /opt/mon/pyrun mon.py
code 0; called "split|101|right|$(started "$DIR_B" pyrun "/opt/mon/pyrun,$DIR_B/mon.py" /opt/mon/pyrun mon.py)"; count 1
ok "a full-path program with a script from the folder is one monitor per folder"

new_case launcher-per-folder "$ALL,$(tabj 8 "$(term 819 run "$DIR_A" "$(ours run "$DIR_A/run.sh" "$DIR_A" "$DIR_A/./run.sh")")")"
place --where side --cwd "$DIR_B" -- ./run.sh
code 0; called "split|101|right|$(started "$DIR_B" run "$DIR_B/run.sh" "$DIR_B/./run.sh")"; count 1
ok "a small launcher file in each folder makes one monitor per folder"

# What was recorded at the start decides, not where the program is now.
new_case moved-folder-still-recognized "$ALL,$(tabj 8 "$(term 858 mon /somewhere/else "$(ours mon "python3,$DIR_A/mon.py" "$DIR_A" "python3 mon.py")")")"
place --where side --cwd "$DIR_A" -- python3 mon.py
code 0; count 0; has "already open: pane 858 in tab 8"
ok "a monitor that changed folder after it started is still recognized"

# A file the command names can appear after the start. The monitor stays the same.
: > "$TMP/dir-a/out.log"
new_case log-file-appears "$ALL,$(tabj 8 "$(term 859 boxmon /somewhere/else "$(ours boxmon "/opt/mon/boxmon,--log,out.log" "$DIR_A" "/opt/mon/boxmon --log out.log")")")"
place --where side --cwd "$DIR_A" -- /opt/mon/boxmon --log out.log
code 0; count 0; has "already open: pane 859 in tab 8"
ok "the same call from the same folder is the same monitor after its log file appeared"

new_case log-file-appears-id-only "$ALL,$(tabj 8 "$(term 860 boxmon "$DIR_A" "$(id_only boxmon "/opt/mon/boxmon,--log,out.log" "/opt/mon/boxmon --log out.log")")")"
place --where side --cwd "$DIR_A" -- /opt/mon/boxmon --log out.log
code 0; count 0; has "already open: pane 860 in tab 8"
ok "the same holds for a pane from before the start folder was recorded, by its listed folder"

new_case log-file-other-folder "$ALL,$(tabj 8 "$(term 859 boxmon /somewhere/else "$(ours boxmon "/opt/mon/boxmon,--log,out.log" "$DIR_B" "/opt/mon/boxmon --log out.log")")")"
place --where side --cwd "$DIR_A" -- /opt/mon/boxmon --log out.log
code 0; count 1; hasnt "already open"
ok "the same words in another folder, where they name a file, are another monitor"
rm -f "$TMP/dir-a/out.log"

new_case script-missing-file "$ALL,$(tabj 8 "$(term 868 mon "$DIR_A" "$(ours mon "python3,absent.py" "$DIR_A" "python3 absent.py")")")"
place --where side --cwd "$DIR_B" -- python3 absent.py
code 0; count 0; has "already open: pane 868 in tab 8"
ok "an argument that names no file in the folder is kept as typed, so the words alone decide"

new_case foreign-script-same-folder "$ALL,$(tabj 8 "$(term 878 mon "$DIR_A" "python3 mon.py")")"
place --where side --cwd "$DIR_A" -- python3 mon.py
code 0; count 0; has "already open: pane 878 in tab 8"
ok "a pane the script did not start is matched from its listed command and folder"

new_case foreign-script-other-folder "$ALL,$(tabj 8 "$(term 878 mon "$DIR_A" "python3 mon.py")")"
place --where side --cwd "$DIR_B" -- python3 mon.py
code 0; count 1; hasnt "already open"
ok "a pane the script did not start, running another folder's script, is another monitor"

RELATIVE="$(tabj 8 "$(term 888 mon /somewhere/else "$(ours mon "$WORK/tools/mon.sh" /started/here "$WORK/tools/mon.sh")")")"
new_case relative-reuse "$ALL,$RELATIVE"
plain_file mon.sh
place --where side --cwd "$MON_DIR" -- tools/mon.sh
code 0; count 0; has "already open: pane 888 in tab 8"; same_mode mon.sh
ok "a relative launcher is recognized as the running monitor by its full path"

new_case launcher-through-link "$ALL,$RELATIVE"
plain_file mon.sh
ln -sf "$TMP/work/tools/mon.sh" "$TMP/work/linked.sh"
place --where side --cwd "$MON_DIR" -- "$TMP/work/linked.sh"
code 0; count 0; has "already open: pane 888 in tab 8"
rm -f "$TMP/work/linked.sh"
ok "a launcher reached through a link is the same monitor as the file it points at"

# An upgrade re-points a link. From the same folder it is still the same call.
mkdir -p "$TMP/work/v1" "$TMP/work/v2"
: > "$TMP/work/v1/mon"
: > "$TMP/work/v2/mon"
chmod +x "$TMP/work/v1/mon" "$TMP/work/v2/mon"
ln -sfn "$TMP/work/v2" "$TMP/work/current"
RELINKED="$(tabj 8 "$(term 887 mon /somewhere/else "$(ours mon "$WORK/v1/mon" "$MON_DIR" "$TMP/work/current/mon")")")"
new_case relinked-launcher-same-folder "$ALL,$RELINKED"
place --where side --cwd "$MON_DIR" -- "$TMP/work/current/mon"
code 0; count 0; has "already open: pane 887 in tab 8"
ok "a launcher link that was re-pointed is still the same monitor when called from the same folder"

new_case relinked-launcher-other-folder "$ALL,$RELINKED"
place --where side --cwd "$DIR_B" -- "$TMP/work/current/mon"
code 0; count 1; hasnt "already open"
ok "from another folder a re-pointed launcher link is a new monitor, as the skill says"

new_case script-dot-slash-same "$ALL,$PY_A"
place --where side --cwd "$DIR_A" -- python3 ./mon.py
code 0; count 0; has "already open: pane 808 in tab 8"
ok "python3 ./mon.py and python3 mon.py in one folder are one monitor"

new_case absolute-argument-same-file "$ALL,$PY_A"
place --where side --cwd "$DIR_B" -- python3 "$DIR_A/mon.py"
code 0; count 0; has "already open: pane 808 in tab 8"
ok "a script given by full path from another folder is the same monitor as from its own folder"

new_case argument-with-comma "$ALL,$(tabj 8 "$(term 889 boxmon /somewhere/else "$(ours boxmon "/opt/mon/boxmon,--hosts,a,b" /started/here "/opt/mon/boxmon --hosts a b")")")"
place --where side --cwd "$MON_DIR" -- /opt/mon/boxmon --hosts a,b
code 0; called "split|101|right|$(started "$MON_DIR" boxmon "/opt/mon/boxmon,--hosts,a%2Cb" /opt/mon/boxmon --hosts a,b)"; count 1
ok "a comma inside an argument does not blur into two arguments"

# A plain-word argument is not a file just because a folder has that name.
new_case folder-named-like-argument "$ALL,$(tabj 8 "$(term 898 boxmon "$DIR_A" "/opt/mon/boxmon status")")"
place --where side --cwd "$DIR_B" -- /opt/mon/boxmon status
code 0; count 0; has "already open: pane 898 in tab 8"
ok "a folder named like an argument does not make it another monitor"

new_case argument-names-a-file "$ALL,$(tabj 8 "$(term 899 boxmon "$DIR_A" "/opt/mon/boxmon report")")"
place --where side --cwd "$DIR_B" -- /opt/mon/boxmon report
code 0; called "split|101|right|$(started "$DIR_B" boxmon "/opt/mon/boxmon,$DIR_B/report" /opt/mon/boxmon report)"; count 1
ok "an argument that names a file in the start folder is read as that file"

# ── --beside project ─────────────────────────────────────────────────────
LABS="$(tabj 10 "$(page 313 "Alpha labs" hq-projects.board '["northwind","alpha-labs-9z",""]')")"
EXACT="$(tabj 11 "$(page 323 "Short one" hq-projects.board '["northwind","alpha",""]')")"
AGAIN="$(tabj 12 "$(page 333 "Alpha launch" hq-projects.board '["northwind","alpha-launch-1a2b",""]')")"
ACME="$(tabj 13 "$(page 343 "Acme short" hq-projects.board '["acme","alpha",""]')")"

new_case project-ambiguous "$ALL,$LABS"
place --where side --beside project:alpha "${MON[@]}"
code 4; count 0; has "More than one open project page matches"; has "alpha-labs-9z"; has "alpha-launch-1a2b"
ok "an id start that fits two open projects is refused, not guessed"

new_case project-exact-wins "$ALL,$LABS,$EXACT"
place --where side --beside project:alpha "${MON[@]}"
code 0; called "split|323|right|$LAUNCH"; count 1
ok "the whole project id wins over pages whose id only starts with it"

new_case project-open-twice "$ALL,$AGAIN"
place --where side --beside project:alpha-launch "${MON[@]}"
code 0; called "split|303|right|$LAUNCH"; count 1
ok "one project open in two tabs is still one project"

new_case project-empty
place --where side --beside project: "${MON[@]}"
code 2; count 0; has "Give the project's id"
ok "project: with no id is a wrong call"

new_case project-company-chosen "$ALL,$EXACT,$ACME"
place --where side --beside project:acme/alpha "${MON[@]}"
code 0; called "split|343|right|$LAUNCH"; count 1
ok "project:<company>/<id> picks that company's page when two companies share an id"

new_case project-company-unclear "$ALL,$EXACT,$ACME"
place --where side --beside project:alpha "${MON[@]}"
code 4; count 0; has "More than one open project page matches"; has "northwind/alpha"; has "acme/alpha"
ok "an id that two companies share is refused until the company is given"

new_case project-company-not-open "$ALL,$EXACT,$ACME"
place --where side --beside project:globex/alpha "${MON[@]}"
code 4; count 0; has "The page of project globex/alpha is not open"
ok "project:<company>/<id> for a company with no such page open is not found"

# ── --close, --check, --list ─────────────────────────────────────────────
new_case close-foreign "$ALL,$OURS"
place --close 505
code 4; count 0; has "was not started by this script"
ok "--close refuses a pane it did not start"

new_case close-ours "$ALL,$OURS"
place --close 606
code 0; called "close|606"; count 1; has "closed: pane 606"
ok "--close closes a pane it started"

new_case close-missing
place --close 999
code 4; count 0; has "No pane has the id 999"
ok "--close of an unknown pane changes nothing"

new_case check "$ALL,$OURS"
printf 'boxmon  1 hosts  2 disks\nrow two\nrow three\nrow four\nrow five\n' > "$CASE/screen"
place --check 606
code 0; called "capture|606"; has "live tab=7"; has "boxmon  1 hosts  2 disks"; hasnt "row five"
ok "--check reports a live pane and its first lines"

new_case check-missing
place --check 999
code 4; count 0; has "No pane has the id 999"
ok "--check of a pane that is gone is exit 4, not found"

new_case check-stopped "$ALL,$NEW_DEAD"
printf 'Traceback (most recent call last):\nNameError: boom\n' > "$CASE/screen"
place --check 900
code 5; called "capture|900"; has "stopped tab=9"; has "NameError: boom"
ok "--check of a stopped pane shows what the monitor printed"

new_case list "$ALL,$OURS" "$(term 636 parkedmon /home /opt/mon/parkedmon)"
place --list
code 0; count 0; has "101  tab 2  chat"; has "202  tab 3  page"; has "404  tab 1  mosaic"; has "boxmon  (monitor)"; has "636  parked  terminal"
ok "--list names each pane's place and kind and marks the monitors it started"

# ── Refusals ─────────────────────────────────────────────────────────────
new_case not-running
RUNNING=0
place --where side "${MON[@]}"
code 3; has "HQ Desktop is not running"; has "--where terminal"; untouched
ok "a closed app stops with exit 3 and offers the Terminal window"

new_case not-installed
TERNBIN="$TMP/bin/absent"
place --where side "${MON[@]}"
code 3; has "is not installed here"; untouched
ok "a missing app stops with exit 3"

new_case not-a-mac
PLATFORM=Linux
place --where side "${MON[@]}"
code 6; has "macOS only for now"; has "Linux"; untouched
ok "another system stops with exit 6 before anything is called"

new_case not-a-mac-terminal
PLATFORM=Linux
place --where terminal "${MON[@]}"
code 6; untouched
[ ! -e "$TMP/home/.cache" ] || fail "$CASE: nothing must be written"
ok "the Terminal window is refused on another system too"

new_case refused
echo "no such pane" > "$CASE/refuse"
place --where side "${MON[@]}"
code 5; has "HQ Desktop refused: no such pane"; hasnt "block="
ok "a refusal from the app is passed on with exit 5"

new_case not-live
panes "$ALL,$NEW_DEAD" > "$CASE/after.json"
place --where side "${MON[@]}"
code 5; has "the monitor is not running in it: stopped tab=9"; hasnt "block="
ok "a pane whose monitor stopped at once is reported, not counted as placed"

new_case garbage
echo "not json" > "$CASE/panes.json"
place --where side "${MON[@]}"
code 5; count 0; has "did not answer with its list of panes"
ok "an unreadable list of panes stops before anything is opened"

new_case no-chat
PANE=""
place --where side "${MON[@]}"
code 4; count 0; has "there is no chat to put it beside"
ok "outside a chat, the default place asks for a pane"

new_case chat-gone
PANE=4242
place --where side "${MON[@]}"
code 4; count 0; has "is not open in HQ Desktop any more"
ok "a chat pane that was closed is not guessed at"

new_case home-closed "$MOSAIC,$CHAT"
place --where side --beside home "${MON[@]}"
code 4; count 0; has "Home is not open"
ok "--beside home needs Home to be open"

new_case project-closed
place --where side --beside project:zeta "${MON[@]}"
code 4; count 0; has "The page of project zeta is not open"
ok "--beside project needs that project's page to be open"

new_case mosaic-closed "$CHAT"
place --where mosaic "${MON[@]}"
code 4; count 0; has "The Mosaic has not been opened"
ok "mosaic needs the Mosaic to have been opened"

new_case ambiguous
place --where side --beside notes "${MON[@]}"
code 4; count 0; has "More than one pane has"
ok "title words that match two panes ask for the id"

new_case wrong-calls
place "${MON[@]}";                       code 2; has "Say where it goes"
place --where attic "${MON[@]}";         code 2; has "There is no place"
place --where side;                      code 2; has "Give the monitor's command"
place --where float --corner mid "${MON[@]}"; code 2; has "--corner is"
place --sideways;                        code 2; has "Unknown option"
place --check;                           code 2; has "--check needs a pane id"
untouched
ok "wrong calls stop with exit 2 before the app is asked anything"

new_case folder-missing
place --where side --cwd "$TMP/no-such-folder" -- /opt/mon/boxmon
code 2; has "was not found"; untouched
ok "a --cwd folder that does not exist is a wrong call"

new_case folder-relative-pane
place --where side --cwd sub -- /opt/mon/boxmon
code 0; called "split|101|right|$(started "$WORK/sub" boxmon /opt/mon/boxmon /opt/mon/boxmon)"; count 1
ok "a relative --cwd reaches the app as a full path"

# ── No file changes on --dry-run or on a refusal ─────────────────────────
new_case dry
place --where float --dry-run "${MON[@]}"
code 0; count 0; has "would run:"; has " split 101 right "; has " pip NEW-PANE --over 101 --corner br"
[ ! -e "$CASE/placed" ] || fail "$CASE: --dry-run opened a pane"
ok "--dry-run prints the calls and makes none"

new_case dry-close "$ALL,$OURS"
place --close 606 --dry-run
code 0; count 0; has " close 606"
ok "--dry-run with --close closes nothing"

new_case dry-keeps-mode
plain_file dry.sh
place --where side --dry-run --cwd "$MON_DIR" -- tools/dry.sh
code 0; count 0; same_mode dry.sh; has "would run: chmod u+x"
ok "--dry-run leaves a real launcher's mode alone and says what it would do"

new_case dry-terminal-keeps-mode
plain_file dryterm.sh
place --where terminal --dry-run --cwd "$MON_DIR" -- tools/dryterm.sh
code 0; count 0; same_mode dryterm.sh
[ ! -e "$TMP/home/.cache" ] || fail "$CASE: --dry-run must write nothing"
ok "--dry-run for the Terminal window leaves the launcher's mode alone"

new_case refusal-keeps-mode
plain_file refused.sh
PLATFORM=Linux
place --where side --cwd "$MON_DIR" -- tools/refused.sh;                code 6; same_mode refused.sh
PLATFORM=Darwin; RUNNING=0
place --where side --cwd "$MON_DIR" -- tools/refused.sh;                code 3; same_mode refused.sh
RUNNING=1
place --where side --beside project:zeta --cwd "$MON_DIR" -- tools/refused.sh; code 4; same_mode refused.sh
place --where attic --cwd "$MON_DIR" -- tools/refused.sh;               code 2; same_mode refused.sh
echo "no such pane" > "$CASE/refuse"
place --where side --cwd "$MON_DIR" -- tools/refused.sh;                code 5; same_mode refused.sh
ok "a refused call (other system, app closed, page not open, wrong call, app refusal) leaves the launcher's mode alone"

# ── The Terminal window, outside the app ─────────────────────────────────
new_case terminal
place --where terminal --name "Box Mon" "${MON[@]}"
launcher="$CACHE/Box-20Mon.command"
code 0; called "open|$launcher"; count 1; has "opened: Box Mon in a Terminal window"
[ -x "$launcher" ] || fail "$CASE: the launcher should exist and be executable"
[ "$(sed -n 2p "$launcher" 2>/dev/null)" = "cd $MON_DIR || exit 1" ] || fail "$CASE: the launcher should change to the given folder"
[ "$(sed -n 3p "$launcher" 2>/dev/null)" = "exec /bin/bash $TITLED Box\\ Mon /opt/mon/boxmon --local" ] || fail "$CASE: the launcher should run the monitor through the wrapper"
ok "terminal writes a launcher that starts the monitor through the wrapper, and opens it"

new_case terminal-launcher-terminal-check
place --where terminal --name probe --cwd "$MON_DIR" -- "$TMP/bin/probe" --flag
code 0; called "open|$CACHE/probe.command"
wrap TERM=xterm-kitty TERMINFO="$TMP/empty-ti" bash "$CACHE/probe.command"
code 0; has "TERM=xterm-256color"
wrap TERM=xterm-kitty TERMINFO="$TMP/pane-ti" bash "$CACHE/probe.command"
code 0; has "TERM=xterm-kitty TERMINFO=$TMP/pane-ti"
ok "a monitor started from the Terminal launcher gets the same terminal check"

new_case terminal-names-distinct
place --where terminal --name "Box Mon" --cwd "$MON_DIR" -- /opt/mon/one
place --where terminal --name "Box-Mon" --cwd "$MON_DIR" -- /opt/mon/two
[ "$(sed -n 3p "$CACHE/Box-20Mon.command" 2>/dev/null)" = "exec /bin/bash $TITLED Box\\ Mon /opt/mon/one" ] || fail "$CASE: \"Box Mon\" should keep its own launcher"
[ "$(sed -n 3p "$CACHE/Box-2dMon.command" 2>/dev/null)" = "exec /bin/bash $TITLED Box-Mon /opt/mon/two" ] || fail "$CASE: \"Box-Mon\" should get a launcher of its own"
ok "two names that differ only in punctuation get two launchers"

new_case terminal-dry
place --where terminal --dry-run "${MON[@]}"
code 0; count 0; has "would write"; has "would run: open"
[ ! -e "$TMP/home/.cache" ] || fail "$CASE: --dry-run must write nothing"
ok "--dry-run for the Terminal window writes and opens nothing"

new_case terminal-command
: > "$TMP/work/mon.command"
place --where terminal -- "$TMP/work/mon.command"
code 0; called "open|$TMP/work/mon.command"; count 1
[ ! -e "$TMP/home/.cache" ] || fail "$CASE: a ready .command launcher needs no wrapper"
ok "a .command launcher with no arguments is opened as it is"

new_case terminal-reuse "$ALL,$OURS"
place --where terminal "${MON[@]}"
code 0; count 0; has "already running in HQ Desktop: pane 606"; has "block=606"
[ ! -e "$TMP/home/.cache" ] || fail "$CASE: no launcher should be written for a monitor that already runs"
ok "terminal reuses a copy that already runs in a pane instead of opening a second one"

new_case terminal-reuse-move "$ALL,$OURS"
place --where terminal --move "${MON[@]}"
code 2; count 0; has "cannot be moved into a Terminal window"
ok "terminal with --move refuses, since a pane cannot leave the app"

new_case terminal-app-closed "$ALL,$OURS"
RUNNING=0
place --where terminal "${MON[@]}"
code 0; called "open|$CACHE/boxmon.command"; count 1
[ -z "$(grep '^ls|' "$CASE/calls" || true)" ] || fail "$CASE: a closed app has no list of panes to read"
ok "with the app closed there is nothing to check, so the Terminal window opens"

new_case terminal-app-not-answering
echo "not json" > "$CASE/panes.json"
place --where terminal "${MON[@]}"
code 5; count 0; has "did not answer with its list of panes"
[ ! -e "$TMP/home/.cache" ] || fail "$CASE: nothing must be written when the app cannot be asked"
ok "with the app open but not answering, no Terminal window opens, so no second copy can start"

new_case terminal-relative-cwd
place --where terminal --cwd sub --name rel -- /opt/mon/boxmon
code 0; called "open|$CACHE/rel.command"
[ "$(sed -n 2p "$CACHE/rel.command" 2>/dev/null)" = "cd $WORK/sub || exit 1" ] || fail "$CASE: the launcher must change to the full path of the folder"
ok "a relative --cwd is written into the launcher as a full path"

new_case terminal-stale-launcher
mkdir -p "$CACHE"
printf '#!/bin/bash\ncd /old || exit 1\nexec /opt/mon/old-command\n' > "$CACHE/rel.command"
chmod 444 "$CACHE/rel.command"
place --where terminal --cwd "$MON_DIR" --name rel -- /opt/mon/boxmon
if [ "$rc" = 0 ]; then
  called "open|$CACHE/rel.command"
  [ "$(sed -n 3p "$CACHE/rel.command")" = "exec /bin/bash $TITLED rel /opt/mon/boxmon" ] || fail "$CASE: an older command was left in the launcher that was opened"
else
  code 5; count 0
fi
ok "a launcher that cannot be written in place is never opened with its old command"

new_case terminal-folder-blocked
mkdir -p "$TMP/home/.cache"
: > "$CACHE"
place --where terminal --cwd "$MON_DIR" --name rel -- /opt/mon/boxmon
code 5; count 0; has "Nothing was opened"
ok "a launcher folder that cannot be made stops with exit 5 and opens nothing"

new_case terminal-link-at-launcher
mkdir -p "$CACHE"
echo "keep me" > "$TMP/victim"
ln -s "$TMP/victim" "$CACHE/rel.command"
place --where terminal --cwd "$MON_DIR" --name rel -- /opt/mon/boxmon
code 5; count 0; has "not a plain file"
[ "$(cat "$TMP/victim")" = "keep me" ] || fail "$CASE: the file the link points at was overwritten"
ok "a link at the launcher's path is refused and its target is left alone"

new_case terminal-folder-at-launcher
mkdir -p "$CACHE/rel.command"
place --where terminal --cwd "$MON_DIR" --name rel -- /opt/mon/boxmon
code 5; count 0; has "not a plain file"
ok "a folder at the launcher's path is refused"

new_case terminal-linked-folder
mkdir -p "$TMP/home/.cache" "$TMP/elsewhere"
ln -s "$TMP/elsewhere" "$CACHE"
place --where terminal --cwd "$MON_DIR" --name rel -- /opt/mon/boxmon
code 5; count 0; has "link to somewhere else"
[ -z "$(ls -A "$TMP/elsewhere")" ] || fail "$CASE: a launcher was written through the link"
ok "a launcher folder that is a link elsewhere is refused and nothing is written there"

new_case terminal-open-fails
plain_file openfail.sh
cat > "$TMP/bin/open" <<'FAKE'
#!/usr/bin/env bash
exit 1
FAKE
place --where terminal --cwd "$MON_DIR" -- tools/openfail.sh --flag
code 5; has "The Terminal window did not open"; same_mode openfail.sh
cat > "$TMP/bin/open" <<'FAKE'
#!/usr/bin/env bash
printf 'open|%s\n' "$1" >> "$CASE/calls"
FAKE
ok "a Terminal window that does not open is exit 5 and the launcher's mode is put back"

if [ "$failed" != 0 ]; then
  echo "create-monitor-place: $failed check(s) failed, $pass case(s) passed" >&2
  exit 1
fi
echo "create-monitor-place: $pass checks passed"
