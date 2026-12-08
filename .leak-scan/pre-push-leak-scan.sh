#!/bin/sh
# Pre-push leak scan (team-runs-on-main US-001).
#
# Main takes direct pushes, so this runs on the pusher's machine before any
# commit reaches GitHub. GitHub push protection is the server-side check; the
# gitleaks job on main pushes is the backstop after landing.
#
# Called from the repo's pre-push hook with the hook's arguments and stdin:
#   <local ref> <local sha> <remote ref> <remote sha>   (one line per ref)
#
# What it scans: every commit the push adds, for every ref pushed (main or a
# branch). A new branch scans the commits that are on no ref of the remote yet.
# Merge commits are scanned with --remerge-diff, and merges with three or more
# parents against each parent, so a resolution that types a secret is caught.
#
# Which rules: the .gitleaks.toml on the remote's main, never the branch's own
# copy. If main has no config, gitleaks' default rules. The ignore file is an
# empty file, so a .gitleaksignore added on the branch waives nothing, and
# inline gitleaks:allow comments are not honoured. The scan reads the git
# directory, not the worktree, so neither file is picked up from the checkout.
#
# Fails closed: a finding, a missing gitleaks, or a scan that cannot run
# refuses the push. Install gitleaks with `brew install gitleaks` (macOS),
# `winget install gitleaks` (Windows) or from github.com/gitleaks/gitleaks.
# Never skip it with --no-verify.

set -u

remote_name=${1:-origin}
zero=0000000000000000000000000000000000000000

say() { printf 'leak scan: %s\n' "$*" >&2; }

if ! command -v gitleaks >/dev/null 2>&1; then
  say "gitleaks is not installed, so the push is refused."
  say "Install it (brew install gitleaks) and push again."
  exit 1
fi

# [[allowlists]] in a .gitleaks.toml needs gitleaks 8.25 or newer.
gl_version=$(gitleaks version 2>/dev/null | sed -n 's/^v\{0,1\}\([0-9][0-9]*\)\.\([0-9][0-9]*\).*/\1 \2/p' | head -n 1)
# shellcheck disable=SC2086 # split "major minor" into two arguments
set -- "$remote_name" $gl_version
if [ $# -lt 3 ] || [ "$2" -lt 8 ] || { [ "$2" -eq 8 ] && [ "$3" -lt 25 ]; }; then
  say "gitleaks 8.25 or newer is needed (found: $(gitleaks version 2>/dev/null || echo unknown)); push refused."
  say "Upgrade it (brew upgrade gitleaks) and push again."
  exit 1
fi

git_dir=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || {
  say "cannot find the git directory; push refused."
  exit 1
}

tmp=$(mktemp -d 2>/dev/null || mktemp -d -t leakscan) || {
  say "cannot create a temp directory; push refused."
  exit 1
}
trap 'rm -rf "$tmp"' EXIT INT TERM

# Refresh the remote's main so the rules come from what is live, not a stale
# copy. A failed fetch keeps the last known main; with no known main at all the
# default rules apply.
git fetch --quiet --no-tags "$remote_name" main 2>/dev/null || say "could not refresh $remote_name/main; using the last fetched copy."

base="refs/remotes/$remote_name/main"
config="$tmp/gitleaks.toml"
if git cat-file -e "$base:.gitleaks.toml" 2>/dev/null; then
  if [ "$(git cat-file -t "$base:.gitleaks.toml")" != blob ]; then
    say "$remote_name/main's .gitleaks.toml is not a regular file; push refused."
    exit 1
  fi
  git show "$base:.gitleaks.toml" | tr -d '\r' >"$config" || {
    say "cannot read $remote_name/main's .gitleaks.toml; push refused."
    exit 1
  }
else
  printf '[extend]\nuseDefault = true\n' >"$config"
fi
: >"$tmp/empty-ignore"

scan() {
  # $1: git log options naming the commits to scan.
  gitleaks git "$git_dir" \
    --config "$config" \
    --gitleaks-ignore-path "$tmp/empty-ignore" \
    --ignore-gitleaks-allow \
    --no-banner --redact --verbose --exit-code 1 --log-level warn \
    --log-opts "$1"
}

status=0
scanned=0
while read -r _local_ref local_sha remote_ref remote_sha; do
  [ -n "${local_sha:-}" ] || continue
  [ "$local_sha" = "$zero" ] && continue  # deleting a ref adds nothing
  if [ "$remote_sha" = "$zero" ] || ! git cat-file -e "$remote_sha^{commit}" 2>/dev/null; then
    range="$local_sha --not --remotes=$remote_name"
  else
    range="$remote_sha..$local_sha"
  fi
  # shellcheck disable=SC2086 # $range is several git arguments on purpose
  if [ -z "$(git rev-list -n 1 $range 2>/dev/null)" ]; then
    continue  # nothing new on this ref
  fi
  scanned=1
  if ! scan "--text --no-renames --remerge-diff $range"; then
    say "possible secret in the commits for $remote_ref; push refused."
    status=1
    continue
  fi
  if ! scan "--text --no-renames -m --min-parents=3 $range"; then
    say "possible secret in an octopus merge for $remote_ref; push refused."
    status=1
  fi
done

if [ "$status" -ne 0 ]; then
  say "remove the value from every commit (rewrite the branch), move it to the HQ vault (hq secrets set), and rotate it if it was real."
  say "a false positive is waived only by a .gitleaks.toml allowlist that is already on main."
fi
[ "$scanned" -eq 1 ] && [ "$status" -eq 0 ] && say "clean."
exit "$status"
