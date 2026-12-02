#!/bin/bash
# hq-core: public
# hq-autocommit.sh — quiet local HQ autosave for non-repo edits.
#
# Runs after Edit/Write/MultiEdit-shaped changes. It commits only the file path
# touched by the just-finished tool call, skips repos/ and nested git repos, and
# says nothing while it is working. Specific repo work keeps normal commit
# discipline.
#
# Quiet is not the same as silent. Every path that is a deliberate no-op (wrong
# tool, path outside the HQ root, excluded prefix, nothing staged) still exits 0
# without a word. A path where git itself FAILED is recorded in
# workspace/logs/hq-autocommit.log and warned about once per session — an
# orphaned .git/index.lock used to stop autosave for hours while producing zero
# output anywhere, which read to the user as a healthy quiet system.
# Unrelated staged paths used to skip every autosave on the machine; those
# edits now save through a private index so the shared staged set is untouched.
#
# Exit status stays 0 on git failure so a broken autosave never blocks the
# editor. Set HQ_AUTOCOMMIT_STRICT=1 to make failures exit non-zero instead
# (for diagnostics and tests, where "did it work" must be machine-readable).

set -uo pipefail

INPUT="$(cat 2>/dev/null || echo '{}')"

if [[ "${HQ_AUTOCOMMIT:-1}" == "0" ]]; then
  exit 0
fi

TOOL_NAME="$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null || true)"
case "$TOOL_NAME" in
  Edit|Write|MultiEdit) ;;
  *) exit 0 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HQ_ROOT="${CLAUDE_PROJECT_DIR:-$(cd "$SCRIPT_DIR/../.." && pwd)}"

# Set up the durable logger before resolving the changed path so a path that
# cannot be mapped to this checkout is visible instead of being silently lost.
LOG_DIR="$HQ_ROOT/workspace/logs"
LOG_FILE="$LOG_DIR/hq-autocommit.log"
LOG_MAX_BYTES="${HQ_AUTOCOMMIT_LOG_MAX_BYTES:-1048576}"
SESSION_KEY="$(printf '%s' "$INPUT" | jq -r '.session_id // empty' 2>/dev/null || true)"
[[ -z "$SESSION_KEY" ]] && SESSION_KEY="pid-${PPID:-$$}"
SESSION_KEY="$(printf '%s' "$SESSION_KEY" | tr -c 'A-Za-z0-9._-' '_')"

log_line() {
  mkdir -p "$LOG_DIR" 2>/dev/null || return 0
  local size
  size="$( { wc -c <"$LOG_FILE"; } 2>/dev/null || echo 0)"
  size="${size//[^0-9]/}"
  if [[ -n "$size" && "$size" -gt "$LOG_MAX_BYTES" ]]; then
    mv -f "$LOG_FILE" "$LOG_FILE.1" 2>/dev/null || true
  fi
  printf '%s\n' "$1" >>"$LOG_FILE" 2>/dev/null || true
}

if [[ ( ! -d "$HQ_ROOT/.git" && ! -f "$HQ_ROOT/.git" ) || ! -f "$HQ_ROOT/core/core.yaml" ]]; then
  exit 0
fi

FILE_PATH="$(printf '%s' "$INPUT" | jq -r '.tool_input.file_path // empty' 2>/dev/null || true)"
if [[ -z "$FILE_PATH" ]]; then
  exit 0
fi

DRIVE_PREFIX="${FILE_PATH:0:2}"
if [[ "$DRIVE_PREFIX" =~ ^[[:alpha:]]:$ ]]; then
  DRIVE_SEPARATOR="${FILE_PATH:2:1}"
  if [[ "$DRIVE_SEPARATOR" == "/" || "$DRIVE_SEPARATOR" == "\\" ]]; then
    NORMALIZED_PATH=""
    if command -v cygpath >/dev/null 2>&1; then
      NORMALIZED_PATH="$(cygpath -u "$FILE_PATH" 2>/dev/null || true)"
    fi
    if [[ "$NORMALIZED_PATH" == /* ]]; then
      FILE_PATH="$NORMALIZED_PATH"
    else
      DRIVE_LETTER="$(printf '%s' "${FILE_PATH:0:1}" | tr '[:upper:]' '[:lower:]')"
      DRIVE_REMAINDER="${FILE_PATH:2}"
      DRIVE_REMAINDER="${DRIVE_REMAINDER//\\//}"
      FILE_PATH="/$DRIVE_LETTER$DRIVE_REMAINDER"
    fi
  fi
fi

if [[ "$FILE_PATH" != /* ]]; then
  FILE_PATH="$HQ_ROOT/$FILE_PATH"
fi

if [[ ! -e "$FILE_PATH" ]]; then
  log_line "[$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)] FAIL stage=resolve path=$(printf '%q' "$FILE_PATH") session=${SESSION_KEY}"
  exit 0
fi

DIR_PATH="$FILE_PATH"
if [[ ! -d "$DIR_PATH" ]]; then
  DIR_PATH="$(dirname "$FILE_PATH")"
fi

PATH_TOP="$(git -C "$DIR_PATH" rev-parse --show-toplevel 2>/dev/null || true)"
HQ_TOP="$(git -C "$HQ_ROOT" rev-parse --show-toplevel 2>/dev/null || true)"
if [[ -z "$PATH_TOP" || -z "$HQ_TOP" ]]; then
  log_line "[$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)] FAIL stage=resolve path=$(printf '%q' "$FILE_PATH") session=${SESSION_KEY}"
  exit 0
fi
if [[ "$PATH_TOP" != "$HQ_TOP" ]]; then
  exit 0
fi

if [[ -d "$FILE_PATH" ]]; then
  REL_PATH="$(git -C "$FILE_PATH" rev-parse --show-prefix 2>/dev/null || true)"
  REL_PATH="${REL_PATH%/}"
else
  PREFIX="$(git -C "$DIR_PATH" rev-parse --show-prefix 2>/dev/null || true)"
  REL_PATH="${PREFIX}$(basename "$FILE_PATH")"
fi

if [[ -z "$REL_PATH" ]]; then
  exit 0
fi

# Refuse any path carrying a control character. The case that matters in the
# wild is the macOS Finder custom-icon file — the literal name `Icon` followed
# by a carriage return — which Finder writes into every directory it renders an
# icon for, and which a folder-level cloud-sync agent then spreads tree-wide.
#
# Two reasons this has to be a hook-level guard rather than a .gitignore entry:
#
#   1. gitignore does not apply to files git already tracks. Once one of these
#      is committed, Finder rewriting it makes it a tracked modification that
#      this hook would autosave forever.
#   2. The staging path below is `git add -- "$REL_PATH"`, and when the tool
#      call touched a DIRECTORY, REL_PATH is that directory — so a single add
#      sweeps in every control-char file beneath it regardless of the file the
#      tool actually wrote.
#
# These names also break HQ cloud sync outright: an S3 key cannot contain a
# control character, so each one is a permanent per-file upload failure. Never
# stage them; a shell glob cannot express the name, so match the bytes.
if [[ "$REL_PATH" == *$'\r'* || "$REL_PATH" == *$'\n'* || "$REL_PATH" =~ [[:cntrl:]] ]]; then
  exit 0
fi

case "$REL_PATH" in
  .git/*|repos/*|node_modules/*|.next/*|.vercel/*|*.tmp|*.log)
    exit 0
    ;;
  workspace/worktrees/*|.claude/worktrees/*)
    # Live project worktrees are their own linked git repos with a moving HEAD.
    # Never sweep one into the HQ root as an embedded gitlink — that leaves the
    # tree permanently dirty and blocks /handoff + session archiving.
    # (feedback_2ada615f)
    exit 0
    ;;
  companies/*/knowledge|companies/*/knowledge/*)
    # Company knowledge is a plain tenant-scoped directory; vault sync owns it.
    # Do not stage it in HQ root Git.
    exit 0
    ;;
esac

# Size cap: never autosave a file above HQ_OFFLOAD_MIN_BYTES (default 50 MiB).
# Big files belong in HQ cloud storage (`hq storage offload`), not in the local
# autosave history, where every saved version stays on disk for good. Skipped
# files are logged once per path and size in workspace/logs. `*.hqcloud`
# placeholders are small text files and are always committed.
OVERSIZE_MIN_BYTES="${HQ_OFFLOAD_MIN_BYTES:-52428800}"
[[ "$OVERSIZE_MIN_BYTES" =~ ^[0-9]+$ && "$OVERSIZE_MIN_BYTES" -gt 0 ]] || OVERSIZE_MIN_BYTES=52428800
OVERSIZE_SEEN="$LOG_DIR/hq-autocommit-oversize.seen"
file_bytes() { # prints size of a regular file, or nothing
  [[ -f "$1" && ! -L "$1" ]] || return 0
  # GNU stat first: on Linux `stat -f` succeeds but reports the filesystem.
  stat -c '%s' -- "$1" 2>/dev/null || stat -f '%z' -- "$1" 2>/dev/null || true
}
is_oversize() { # $1 = path relative to HQ_ROOT
  local b
  case "$1" in *.hqcloud) return 1 ;; esac
  b="$(file_bytes "$HQ_ROOT/$1")"
  [[ -n "$b" && "$b" -gt "$OVERSIZE_MIN_BYTES" ]] || return 1
  OVERSIZE_BYTES="$b"
}
log_oversize_once() { # $1 = path
  local key="$OVERSIZE_BYTES $1"
  grep -Fqx -- "$key" "$OVERSIZE_SEEN" 2>/dev/null && return 0
  mkdir -p "$LOG_DIR" 2>/dev/null || return 0
  printf '%s\n' "$key" >>"$OVERSIZE_SEEN" 2>/dev/null || true
  log_line "[$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)] SKIP stage=oversize bytes=${OVERSIZE_BYTES} min=${OVERSIZE_MIN_BYTES} path=$1 session=${SESSION_KEY}"
}
if is_oversize "$REL_PATH"; then
  log_oversize_once "$REL_PATH"
  exit 0
fi

WARN_DIR="$HQ_ROOT/workspace/.autocommit-warnings"
LOCK_DIR="${TMPDIR:-/tmp}/hq-autocommit.lock"
STALE_LOCK_MINUTES="${HQ_AUTOCOMMIT_STALE_LOCK_MINUTES:-5}"

# One warning per session per distinct cause. A wedged repo fails on every
# single edit; repeating the same line hundreds of times would train the user
# to ignore it, which is the failure mode this hook is meant to end.
warn_once() {
  local key="$1" msg="$2" cache
  if mkdir -p "$WARN_DIR" 2>/dev/null; then
    cache="$WARN_DIR/$SESSION_KEY.keys"
    if grep -Fqx "$key" "$cache" 2>/dev/null; then
      return 0
    fi
    printf '%s\n' "$key" >>"$cache" 2>/dev/null || true
  fi
  local flag_reader flag_enabled
  flag_reader="$(dirname "$0")/../../core/scripts/setup-path-flag.cjs"
  flag_enabled=false
  if [[ -n "${HQ_FLAGS_API_URL:-}" && "${HQ_COMPANY_UID:-}" =~ ^cmp_[A-Za-z0-9]{3,128}$ ]] \
    && command -v node >/dev/null 2>&1 && [[ -f "$flag_reader" ]]; then
    flag_enabled="$(HQ_CLI_BIN="${HQ_CLI_BIN:-$(command -v hq 2>/dev/null || true)}" node "$flag_reader" --key hooks.hq-autocommit-failure-context --default false --require-company-uid --context 'HQ autocommit failure-context')" || flag_enabled=false
  fi
  if [[ "$flag_enabled" == "true" ]]; then
    jq -cn --arg context "$msg" \
      '{hookSpecificOutput:{hookEventName:"PostToolUse",additionalContext:$context}}'
  else
    printf '%s\n' "$msg"
  fi
  printf '%s\n' "$msg" >&2
}

report_failure() {
  local stage="$1" rc="$2" output="$3"
  log_line "[$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)] FAIL stage=${stage} exit=${rc} path=${REL_PATH} session=${SESSION_KEY}"
  if [[ -n "$output" ]]; then
    log_line "$(printf '%s' "$output" | sed 's/^/    git: /')"
  fi
  warn_once "autocommit|${stage}|${rc}" \
    "WARNING: HQ autosave failed — git ${stage} exited ${rc} for '${REL_PATH}'. Local HQ edits are NOT being committed until this is resolved. Details: workspace/logs/hq-autocommit.log"
  if [[ "${HQ_AUTOCOMMIT_STRICT:-0}" == "1" ]]; then
    exit 1
  fi
  exit 0
}

is_stale_path() {
  [[ -n "$(find "$1" -maxdepth 0 -mmin "+${STALE_LOCK_MINUTES}" 2>/dev/null)" ]]
}

# Return 0 when a process definitely holds the lock, or when this machine has
# no trustworthy ownership probe. Unknown must fail closed: deleting a live
# Git index lock can corrupt an in-flight write.
lock_has_holder() {
  local lock_path="$1" probe="${HQ_AUTOCOMMIT_LOCK_PROBE:-}"
  if [[ -n "$probe" ]]; then
    "$probe" "$lock_path" >/dev/null 2>&1
    return $?
  fi
  if command -v lsof >/dev/null 2>&1; then
    lsof "$lock_path" >/dev/null 2>&1
    return $?
  fi
  if command -v fuser >/dev/null 2>&1; then
    fuser "$lock_path" >/dev/null 2>&1
    return $?
  fi
  return 0
}

process_birth_token() {
  local pid="$1"
  LC_ALL=C ps -p "$pid" -o lstart= 2>/dev/null | tr -d '[:space:]'
}

recover_stale_index_lock() {
  local index_lock
  index_lock="$(git -C "$HQ_ROOT" rev-parse --git-path index.lock 2>/dev/null || true)"
  [[ -n "$index_lock" ]] || return 0
  [[ "$index_lock" == /* ]] || index_lock="$HQ_ROOT/$index_lock"
  [[ -f "$index_lock" ]] || return 0
  is_stale_path "$index_lock" || return 0
  lock_has_holder "$index_lock" && return 0

  # Exact-file removal only, after age + live-holder checks. index.lock is a
  # transaction sentinel, not repository data; an unowned stale copy can only
  # block future Git writes.
  if rm -f -- "$index_lock" 2>/dev/null; then
    log_line "[$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)] RECOVER stage=index-lock path=${REL_PATH} session=${SESSION_KEY}"
  fi
}

STATUS_OUT="$(git -C "$HQ_ROOT" status --porcelain -- "$REL_PATH" 2>&1)"
STATUS_RC=$?
if [[ $STATUS_RC -ne 0 ]]; then
  report_failure "status" "$STATUS_RC" "$STATUS_OUT"
fi
if [[ -z "$STATUS_OUT" ]]; then
  exit 0
fi

PRESTAGED="$(git -C "$HQ_ROOT" -c core.quotepath=false diff --cached --name-only --no-renames 2>&1)"
PRESTAGED_RC=$?
if [[ $PRESTAGED_RC -ne 0 ]]; then
  report_failure "diff-cached" "$PRESTAGED_RC" "$PRESTAGED"
fi
PRESTAGED_MARK="$WARN_DIR/prestaged-since"
# Committing through the shared index would pick up someone else's staged set.
# Skip forever froze every session on the machine (feedback_06a7f136). Hold
# when this path (or a directory add) overlaps the staged set, so partial
# stages stay intact. If the leftover staged paths are unrelated files, save
# this file through a private index seeded from HEAD and leave the shared
# index untouched.
AUTOCOMMIT_INDEX=""
PRESTAGED_FOREIGN=0
PRESTAGED_OVERLAP=0
if [[ -n "$PRESTAGED" ]]; then
  while IFS= read -r -d '' staged_path; do
    [[ -n "$staged_path" ]] || continue
    case "$staged_path" in
      "$REL_PATH"|"$REL_PATH"/*)
        PRESTAGED_OVERLAP=1
        ;;
      *)
        PRESTAGED_FOREIGN=1
        ;;
    esac
  done < <(git -C "$HQ_ROOT" diff --cached --name-only --no-renames -z 2>/dev/null)
  # Nothing classified means the listing failed. Hold rather than guess.
  if [[ "$PRESTAGED_OVERLAP" -eq 0 && "$PRESTAGED_FOREIGN" -eq 0 ]]; then
    PRESTAGED_OVERLAP=1
  fi
fi
REL_IS_DIR=0
if [[ -d "$HQ_ROOT/$REL_PATH" ]]; then
  REL_IS_DIR=1
fi
# A merge, cherry-pick, revert or rebase that stopped leaves staged or unmerged
# paths. Those are not leftovers: committing now would end the operation and
# record a tree that drops the other side. Hold, as before this change.
git_op_in_progress() {
  local op_marker op_path
  for op_marker in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD rebase-merge rebase-apply; do
    op_path="$(git -C "$HQ_ROOT" rev-parse --git-path "$op_marker" 2>/dev/null || true)"
    [[ -n "$op_path" ]] || continue
    [[ "$op_path" == /* ]] || op_path="$HQ_ROOT/$op_path"
    [[ -e "$op_path" ]] && return 0
  done
  return 1
}
GIT_OP_IN_PROGRESS=0
if [[ -n "$PRESTAGED" ]] && git_op_in_progress; then
  GIT_OP_IN_PROGRESS=1
fi
if [[ -n "$PRESTAGED" && ( "$PRESTAGED_OVERLAP" -eq 1 || "$REL_IS_DIR" -eq 1 || "$GIT_OP_IN_PROGRESS" -eq 1 ) ]]; then
  PRESTAGED_COUNT="$(printf '%s\n' "$PRESTAGED" | grep -c .)"
  NOW_EPOCH="$(date +%s)"
  mkdir -p "$WARN_DIR" 2>/dev/null || true
  PRESTAGED_SINCE="$(cat "$PRESTAGED_MARK" 2>/dev/null || true)"
  if ! [[ "$PRESTAGED_SINCE" =~ ^[0-9]+$ ]]; then
    PRESTAGED_SINCE="$NOW_EPOCH"
    printf '%s\n' "$NOW_EPOCH" >"$PRESTAGED_MARK" 2>/dev/null || true
  fi
  log_line "[$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)] SKIP stage=prestaged staged=${PRESTAGED_COUNT} path=${REL_PATH} session=${SESSION_KEY}"
  PRESTAGED_STALE_MINUTES="${HQ_AUTOCOMMIT_PRESTAGED_STALE_MINUTES:-10}"
  [[ "$PRESTAGED_STALE_MINUTES" =~ ^[0-9]+$ ]] || PRESTAGED_STALE_MINUTES=10
  PRESTAGED_STALE_SECONDS=$(( PRESTAGED_STALE_MINUTES * 60 ))
  if (( NOW_EPOCH - PRESTAGED_SINCE >= PRESTAGED_STALE_SECONDS )); then
    warn_once "autocommit|prestaged" \
      "WARNING: HQ autosave is skipping edits because the HQ git index already has ${PRESTAGED_COUNT} staged path(s) that nobody has committed. Local HQ edits are NOT being committed until those paths are committed or unstaged (see: git diff --cached --name-only). Details: workspace/logs/hq-autocommit.log"
  fi
  exit 0
fi
if [[ "$PRESTAGED_FOREIGN" -eq 1 ]]; then
  AUTOCOMMIT_INDEX="$(mktemp "${TMPDIR:-/tmp}/hq-autocommit-index.XXXXXX" 2>/dev/null)"
  if [[ -z "$AUTOCOMMIT_INDEX" ]]; then
    report_failure "private-index" 1 "could not create private index"
  fi
  PRESTAGED_COUNT="$(printf '%s\n' "$PRESTAGED" | grep -c .)"
  log_line "[$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)] SAVE stage=private-index staged=${PRESTAGED_COUNT} path=${REL_PATH} session=${SESSION_KEY}"
fi
rm -f "$PRESTAGED_MARK" 2>/dev/null || true

LOCK_ACQUIRED=0
if mkdir "$LOCK_DIR" 2>/dev/null; then
  LOCK_ACQUIRED=1
else
  # Contention with a concurrent autosave is normal and silent. A lock that
  # outlives the staleness window is an orphan from a killed run. New locks
  # carry their owner pid; old ownerless locks are safe to recover after age.
  OWNER_PID="$(sed -n 's/^pid=//p' "$LOCK_DIR/owner" 2>/dev/null | head -1)"
  OWNER_BIRTH="$(sed -n 's/^birth=//p' "$LOCK_DIR/owner" 2>/dev/null | head -1)"
  OWNER_LIVE=0
  if [[ "$OWNER_PID" =~ ^[0-9]+$ ]] && kill -0 "$OWNER_PID" 2>/dev/null; then
    CURRENT_BIRTH="$(process_birth_token "$OWNER_PID")"
    # Owner files from older HQ releases have no birth token. Fail closed for
    # those live PIDs, while new locks distinguish the original process from a
    # later process that reused the same numeric PID.
    if [[ -z "$OWNER_BIRTH" || -z "$CURRENT_BIRTH" || "$OWNER_BIRTH" == "$CURRENT_BIRTH" ]]; then
      OWNER_LIVE=1
    fi
  fi
  if is_stale_path "$LOCK_DIR" && [[ "$OWNER_LIVE" -eq 0 ]]; then
    rm -f -- "$LOCK_DIR/owner" 2>/dev/null || true
    if rmdir "$LOCK_DIR" 2>/dev/null && mkdir "$LOCK_DIR" 2>/dev/null; then
      LOCK_ACQUIRED=1
      log_line "[$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)] RECOVER stage=lock path=${REL_PATH} session=${SESSION_KEY}"
    fi
  fi
fi
if [[ "$LOCK_ACQUIRED" -ne 1 ]]; then
  [[ -n "$AUTOCOMMIT_INDEX" ]] && rm -f -- "$AUTOCOMMIT_INDEX"
  exit 0
fi
SELF_BIRTH="$(process_birth_token "$$")"
printf 'pid=%s\nbirth=%s\n' "$$" "$SELF_BIRTH" >"$LOCK_DIR/owner" 2>/dev/null || true
SHARED_LOCK=""
HOLD_SHARED_LOCK=0
HEAD_MOVED=0
cleanup_autocommit() {
  # Interrupted after HEAD moved but before the shared index was replaced: put
  # HEAD back so the shared index never shows a staged revert of the save.
  if [[ "$HEAD_MOVED" -eq 1 && -n "${PRIVATE_BASE:-}" && -n "${NEW_COMMIT:-}" ]]; then
    git -C "$HQ_ROOT" update-ref -m "autosave(hq): roll back interrupted save" HEAD "$PRIVATE_BASE" "$NEW_COMMIT" >/dev/null 2>&1 || true
  fi
  rm -f -- "$LOCK_DIR/owner" 2>/dev/null || true
  rmdir "$LOCK_DIR" 2>/dev/null || true
  [[ -n "${AUTOCOMMIT_INDEX:-}" ]] && rm -f -- "$AUTOCOMMIT_INDEX" 2>/dev/null
  [[ "$HOLD_SHARED_LOCK" -eq 1 && -n "$SHARED_LOCK" ]] && rm -f -- "$SHARED_LOCK" 2>/dev/null
  return 0
}
trap cleanup_autocommit EXIT

recover_stale_index_lock

PRIVATE_BASE=""
SHARED_INDEX=""
if [[ -n "$AUTOCOMMIT_INDEX" ]]; then
  SHARED_INDEX="$(git -C "$HQ_ROOT" rev-parse --git-path index 2>/dev/null || true)"
  [[ -z "$SHARED_INDEX" || "$SHARED_INDEX" == /* ]] || SHARED_INDEX="$HQ_ROOT/$SHARED_INDEX"
  if [[ -z "$SHARED_INDEX" || ! -f "$SHARED_INDEX" ]]; then
    report_failure "private-index" 1 "could not locate the shared index"
  fi
  SHARED_LOCK="$SHARED_INDEX.lock"
  # Take git's own index lock (exclusive create). When another git writer holds
  # it, step aside and retry on the next edit. A plain `git commit` does not
  # hold it while its editor or hooks run, so the ref compare-and-swap below
  # (and that commit's own) is what keeps the two from overwriting each other.
  if ( set -o noclobber; : >"$SHARED_LOCK" ) 2>/dev/null; then
    HOLD_SHARED_LOCK=1
  else
    log_line "[$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)] SKIP stage=index-busy path=${REL_PATH} session=${SESSION_KEY}"
    exit 0
  fi
  # The index cannot change now. Hold if this path got staged or an operation
  # started since the first check.
  git --literal-pathspecs -C "$HQ_ROOT" diff --cached --quiet --no-renames -- "$REL_PATH" 2>/dev/null
  RECHECK_RC=$?
  if [[ $RECHECK_RC -ne 0 ]] || git_op_in_progress; then
    log_line "[$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)] SKIP stage=prestaged-recheck path=${REL_PATH} session=${SESSION_KEY}"
    exit 0
  fi
  PRIVATE_BASE="$(git -C "$HQ_ROOT" rev-parse --verify -q HEAD 2>/dev/null || true)"
  if [[ -z "$PRIVATE_BASE" ]]; then
    report_failure "rev-parse" 1 "could not resolve HEAD for the private index"
  fi
  READ_TREE_OUT="$(GIT_INDEX_FILE="$AUTOCOMMIT_INDEX" git -C "$HQ_ROOT" read-tree "$PRIVATE_BASE" 2>&1)"
  READ_TREE_RC=$?
  if [[ $READ_TREE_RC -ne 0 ]]; then
    report_failure "read-tree" "$READ_TREE_RC" "$READ_TREE_OUT"
  fi
  export GIT_INDEX_FILE="$AUTOCOMMIT_INDEX"
  # A name such as `notes/a[1].md` is a glob pathspec by default and would pull
  # matching siblings into the commit that the shared-index fixup never syncs.
  export GIT_LITERAL_PATHSPECS=1
fi

ADD_LOCK_MAX_RETRIES=3
ADD_LOCK_RETRIES=0
while :; do
  ADD_OUT="$(LC_ALL=C git -C "$HQ_ROOT" add -- "$REL_PATH" 2>&1)"
  ADD_RC=$?
  [[ $ADD_RC -eq 0 ]] && break

  if [[ "$ADD_OUT" != *"index.lock"* || "$ADD_OUT" != *"File exists"* \
        || "$ADD_LOCK_RETRIES" -ge "$ADD_LOCK_MAX_RETRIES" ]]; then
    report_failure "add" "$ADD_RC" "$ADD_OUT"
  fi

  # A fresh index.lock may belong to a live Git writer. Give it a short chance
  # to finish, then retry the add without touching the lock ourselves.
  ADD_LOCK_RETRIES=$((ADD_LOCK_RETRIES + 1))
  sleep 0.2
done

# A retry leaves a window for another Git writer to stage a separate path.
# Recheck the staged set before committing so this autosave never consumes that
# writer's staged work. Keep the common no-retry path free of extra processes.
if [[ "$ADD_LOCK_RETRIES" -gt 0 ]]; then
  POST_ADD_STAGED_FILE="$(mktemp "${TMPDIR:-/tmp}/hq-autocommit-staged.XXXXXX" 2>/dev/null)"
  if [[ -z "$POST_ADD_STAGED_FILE" ]]; then
    report_failure "staged-paths" 1 "could not create staged-path snapshot"
  fi

  git -C "$HQ_ROOT" diff --cached --name-only -z >"$POST_ADD_STAGED_FILE" 2>&1
  POST_ADD_STAGED_RC=$?
  if [[ "$POST_ADD_STAGED_RC" -ne 0 ]]; then
    POST_ADD_STAGED_OUT="$(cat "$POST_ADD_STAGED_FILE")"
    rm -f -- "$POST_ADD_STAGED_FILE"
    report_failure "diff-cached" "$POST_ADD_STAGED_RC" "$POST_ADD_STAGED_OUT"
  fi

  POST_ADD_FOREIGN=0
  POST_ADD_FOREIGN_PATH=""
  while IFS= read -r -d '' staged_path; do
    case "$staged_path" in
      "$REL_PATH"|"$REL_PATH"/*) ;;
      *)
        POST_ADD_FOREIGN=1
        POST_ADD_FOREIGN_PATH="$(printf '%q' "$staged_path")"
        break
        ;;
    esac
  done <"$POST_ADD_STAGED_FILE"

  if [[ "$POST_ADD_FOREIGN" -eq 1 ]]; then
    POST_ADD_RESET_OUT="$(git -C "$HQ_ROOT" reset -q -- "$REL_PATH" 2>&1)"
    POST_ADD_RESET_RC=$?
    rm -f -- "$POST_ADD_STAGED_FILE"
    if [[ "$POST_ADD_RESET_RC" -ne 0 ]]; then
      report_failure "reset" "$POST_ADD_RESET_RC" "$POST_ADD_RESET_OUT"
    fi
    log_line "[$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)] SKIP stage=foreign-staged path=${REL_PATH} foreign=${POST_ADD_FOREIGN_PATH} session=${SESSION_KEY}"
    exit 0
  fi

  rm -f -- "$POST_ADD_STAGED_FILE"
fi

# Unstage any control-character path the add pulled in. The guard above rejects
# a control-char REL_PATH, but when REL_PATH is a DIRECTORY the add sweeps in
# everything beneath it — which is how a macOS `Icon\r` file becomes tracked in
# the first place, after which Finder rewriting it makes it a tracked
# modification autosaved forever. NUL-delimited because these names contain the
# very bytes that would otherwise split the list.
STAGED_CONTROL_CHAR=0
while IFS= read -r -d '' staged_path; do
  [[ -n "$staged_path" ]] || continue
  if [[ "$staged_path" =~ [[:cntrl:]] ]]; then
    git -C "$HQ_ROOT" reset -q -- "$staged_path" 2>/dev/null || true
    STAGED_CONTROL_CHAR=$((STAGED_CONTROL_CHAR+1))
  fi
done < <(git -C "$HQ_ROOT" diff --cached --name-only -z 2>/dev/null)
if [[ $STAGED_CONTROL_CHAR -gt 0 ]]; then
  log_line "[$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)] SKIP stage=control-char count=${STAGED_CONTROL_CHAR} path=${REL_PATH} session=${SESSION_KEY}"
fi

# A directory add can sweep in big files beneath it: unstage each one above the
# size cap (see is_oversize above). --no-renames: a moved big file shows as an
# add (A), not a rename (R) that the filter would miss.
while IFS= read -r -d '' staged_path; do
  [[ -n "$staged_path" ]] || continue
  if is_oversize "$staged_path"; then
    git -C "$HQ_ROOT" reset -q -- "$staged_path" 2>/dev/null || true
    log_oversize_once "$staged_path"
  fi
done < <(git -C "$HQ_ROOT" diff --cached --name-only -z --no-renames --diff-filter=AMT -- "$REL_PATH" 2>/dev/null)

# Refuse to autosave an embedded git repo (gitlink, mode 160000). A directory
# add that reaches a nested worktree/repo would otherwise stage it into the HQ
# root, leaving the tree permanently dirty and blocking /handoff + archiving.
# Unstage and bail rather than commit a moving gitlink. (feedback_2ada615f)
if git -C "$HQ_ROOT" ls-files --stage -- "$REL_PATH" 2>/dev/null \
     | awk '$1 == "160000" { hit = 1 } END { exit hit ? 0 : 1 }'; then
  git -C "$HQ_ROOT" reset -q -- "$REL_PATH" 2>/dev/null || true
  exit 0
fi

git -C "$HQ_ROOT" diff --cached --quiet -- "$REL_PATH" 2>/dev/null
DIFF_RC=$?
case "$DIFF_RC" in
  0) exit 0 ;;                                    # staged, but identical to HEAD
  1) ;;                                           # real staged change — commit it
  *) report_failure "diff-staged" "$DIFF_RC" "" ;;
esac

msg_path="$REL_PATH"
if [[ ${#msg_path} -gt 72 ]]; then
  msg_path="${msg_path:0:69}..."
fi

# Autosave commits carry no HQ-Fingerprint trailer. A fingerprint marks work a
# session produced, never the session saving itself. --no-verify also keeps
# the commit-msg hook from stamping one.
if [[ -z "$AUTOCOMMIT_INDEX" ]]; then
  COMMIT_OUT="$(git -c gc.auto=0 -c maintenance.auto=false -C "$HQ_ROOT" commit --no-verify -m "autosave(hq): ${msg_path}" 2>&1)"
  COMMIT_RC=$?
  if [[ $COMMIT_RC -ne 0 ]]; then
    report_failure "commit" "$COMMIT_RC" "$COMMIT_OUT"
  fi
  exit 0
fi

# Private-index save. `git commit` refreshes every index entry, and a
# HEAD-seeded index has no stat data, so it would re-hash every tracked file on
# each save (minutes on a large HQ). Write the tree and commit it directly.
TREE_OUT="$(git -C "$HQ_ROOT" write-tree 2>&1)"
TREE_RC=$?
if [[ $TREE_RC -ne 0 ]]; then
  report_failure "write-tree" "$TREE_RC" "$TREE_OUT"
fi
NEW_COMMIT="$(git -C "$HQ_ROOT" commit-tree "$TREE_OUT" -p "$PRIVATE_BASE" -m "autosave(hq): ${msg_path}" 2>&1)"
COMMIT_RC=$?
if [[ $COMMIT_RC -ne 0 ]]; then
  report_failure "commit-tree" "$COMMIT_RC" "$NEW_COMMIT"
fi
# Compare-and-swap: if HEAD moved since the private index was seeded, someone
# else committed. Do not overwrite their commit; the next edit saves this path.
UPDATE_REF_OUT="$(git -C "$HQ_ROOT" update-ref -m "commit: autosave(hq): ${msg_path}" HEAD "$NEW_COMMIT" "$PRIVATE_BASE" 2>&1)"
UPDATE_REF_RC=$?
if [[ $UPDATE_REF_RC -ne 0 ]]; then
  log_line "[$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)] SKIP stage=head-moved path=${REL_PATH} session=${SESSION_KEY}"
  exit 0
fi
HEAD_MOVED=1
trap 'exit 1' INT TERM HUP

# HEAD moved, but the shared index still holds this path's previous version, so
# it would show as a staged revert. Point that one entry at the committed blob
# and leave every other staged path alone. Build the new shared index inside
# the lock file we hold, then rename it into place, as git does. If any step
# fails, move HEAD back so the shared index and HEAD stay consistent.
unset GIT_INDEX_FILE
SAVED_MODE=""; SAVED_BLOB=""
read -r SAVED_MODE _ SAVED_BLOB _ <<< "$(git --literal-pathspecs -C "$HQ_ROOT" ls-tree "$NEW_COMMIT" -- "$REL_PATH" 2>/dev/null)"
SYNC_RC=1
SYNC_OUT="no committed entry for this path"
if [[ -n "$SAVED_BLOB" ]] && cp -p -- "$SHARED_INDEX" "$SHARED_LOCK" 2>/dev/null; then
  SYNC_OUT="$(GIT_INDEX_FILE="$SHARED_LOCK" git -C "$HQ_ROOT" update-index --add --cacheinfo "${SAVED_MODE},${SAVED_BLOB},${REL_PATH}" 2>&1)"
  SYNC_RC=$?
  if [[ $SYNC_RC -eq 0 ]]; then
    if mv -f -- "$SHARED_LOCK" "$SHARED_INDEX" 2>/dev/null; then
      HOLD_SHARED_LOCK=0
      HEAD_MOVED=0
    else
      SYNC_RC=1
      SYNC_OUT="could not replace the shared index"
    fi
  fi
fi
if [[ $SYNC_RC -ne 0 ]]; then
  git -C "$HQ_ROOT" update-ref -m "autosave(hq): roll back ${msg_path}" HEAD "$PRIVATE_BASE" "$NEW_COMMIT" >/dev/null 2>&1 || true
  HEAD_MOVED=0
  report_failure "shared-index" "$SYNC_RC" "$SYNC_OUT"
fi

exit 0
