#!/bin/sh
# Turn on the hq-core-staging pre-push checks in this clone (team-runs-on-main
# US-007). Run once per clone from any worktree:
#
#   sh .leak-scan/install-git-hooks.sh
#
# It writes a small pre-push hook into the clone's shared hooks folder, so
# every worktree of the clone gets it. HQ's machine-wide git hooks folder hands
# pushes on to that hook, and a clone with no machine-wide folder runs it
# directly.
#
# The installed hook runs the checks as they are on origin/main (after a
# fetch), not the copy in the branch being pushed, so a branch cannot weaken
# them, and worktrees on older branches are covered too. Until the checks are
# on main it runs the checkout's own copy. With neither, it refuses the push.
#
# It refuses to replace a pre-push hook it did not write; rerun it to update
# its own. Needs gitleaks 8.25 or newer (brew install gitleaks).

set -eu

marker="hq-core-staging pre-push (installed by .leak-scan/install-git-hooks.sh)"

say() { printf 'install-git-hooks: %s\n' "$*" >&2; }

common=$(git rev-parse --path-format=absolute --git-common-dir) || {
  say "run this inside an hq-core-staging clone."
  exit 1
}
hooks="$common/hooks"

# A hooks folder set for this clone means git never reads $hooks.
local_path=$(git config --local --get core.hooksPath 2>/dev/null || true)
if [ -n "$local_path" ]; then
  say "this clone sets core.hooksPath=$local_path, so git would not run a hook in $hooks."
  say "unset it (git config --local --unset core.hooksPath) or add .leak-scan/git-hooks/pre-push to that folder yourself."
  exit 1
fi

# A machine-wide hooks folder is fine only when its pre-push hands on to the
# clone's own hook, as HQ's does.
global_path=$(git config --global --get core.hooksPath 2>/dev/null || true)
if [ -n "$global_path" ]; then
  case "$global_path" in \~/*) global_path="$HOME/${global_path#\~/}" ;; esac
  if ! grep -q 'hq-git-hooks-dispatcher' "$global_path/pre-push" 2>/dev/null; then
    say "the machine-wide core.hooksPath ($global_path) is not HQ's, so git would not run a hook in $hooks."
    say "add .leak-scan/git-hooks/pre-push to that folder's pre-push yourself."
    exit 1
  fi
fi

target="$hooks/pre-push"
if [ -e "$target" ] && ! grep -qF "$marker" "$target" 2>/dev/null; then
  say "$target already exists and was not written by this script; left it alone."
  say "call .leak-scan/git-hooks/pre-push from it yourself."
  exit 1
fi

mkdir -p "$hooks"
tmp="$target.tmp.$$"
cat >"$tmp" <<'HOOK'
#!/bin/sh
# MARKER
# Runs .leak-scan/git-hooks/pre-push from origin/main. Rerun the installer to update.
remote_name=${1:-origin}
top=$(git rev-parse --show-toplevel) || exit 1
git fetch --quiet --no-tags "$remote_name" main 2>/dev/null ||
  echo "pre-push: could not refresh $remote_name/main; using the last fetched copy." >&2
main="refs/remotes/$remote_name/main"
if [ "$(git cat-file -t "$main:.leak-scan/git-hooks/pre-push" 2>/dev/null)" = blob ]; then
  tmp=$(mktemp -d 2>/dev/null || mktemp -d -t prepush) || exit 1
  trap 'rm -rf "$tmp"' EXIT INT TERM
  mkdir -p "$tmp/.leak-scan/git-hooks"
  for f in git-hooks/pre-push pre-push-leak-scan.sh pre-push-denylist.sh; do
    git show "$main:.leak-scan/$f" >"$tmp/.leak-scan/$f" || {
      echo "pre-push: cannot read .leak-scan/$f from $remote_name/main; push refused." >&2
      exit 1
    }
  done
  sh "$tmp/.leak-scan/git-hooks/pre-push" "$@"
  exit $?
fi
if [ -f "$top/.leak-scan/git-hooks/pre-push" ]; then
  exec sh "$top/.leak-scan/git-hooks/pre-push" "$@"
fi
echo "pre-push: no .leak-scan/git-hooks/pre-push on $remote_name/main or in this checkout; push refused." >&2
exit 1
HOOK
sed "s|^# MARKER\$|# $marker|" "$tmp" >"$tmp.2" && mv "$tmp.2" "$target" && rm -f "$tmp"
chmod +x "$target"
say "pre-push checks are on for every worktree of this clone ($target)."
command -v gitleaks >/dev/null 2>&1 || say "gitleaks is not installed yet; pushes are refused until it is (brew install gitleaks)."
