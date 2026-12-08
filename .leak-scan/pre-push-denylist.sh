#!/usr/bin/env bash
# Pre-push denylist scan (team-runs-on-main US-007).
#
# main takes direct pushes, so the private-name check that CI runs report-only
# (`.leak-scan/scan.sh denylist`) also runs here, on the pusher's machine,
# before anything reaches GitHub. It refuses the push instead of warning.
#
# Called from .leak-scan/git-hooks/pre-push with the hook's arguments and stdin:
#   <local ref> <local sha> <remote ref> <remote sha>   (one line per ref)
#
# What it scans: the lines each pushed ref adds compared with the remote's main
# (from their merge base, the same range CI uses), so lines that are already on
# main never block a push. Deleted refs are skipped.
#
# Which list: .leak-scan/denylist.yaml as it is on the remote's main, never the
# copy being pushed, so a push cannot shorten the list it is checked against.
# Public hq-core has no list file; there, set LEAK_SCAN_DENYLIST_YAML. With no
# list at all the push is refused.
#
# Matching follows scan.sh: every key under companies, persons, domains,
# products and operational is a pattern, matched as a whole word (letters,
# digits, "_" and "-" count as word characters); a hit line that contains an
# exceptions key is allowed. denylist.yaml and CONTRIBUTING.md are not scanned.
#
# This file and the hook live in .leak-scan/, which the release tarball leaves
# out, so they never ship in the installed scaffold. Never skip with --no-verify.

set -uo pipefail

remote_name=${1:-origin}
zero=0000000000000000000000000000000000000000
tab=$'\t'

say() { printf 'denylist scan: %s\n' "$*" >&2; }

tmp=$(mktemp -d 2>/dev/null || mktemp -d -t denyscan) || {
  say "cannot create a temp directory; push refused."
  exit 1
}
trap 'rm -rf "$tmp"' EXIT INT TERM

git fetch --quiet --no-tags "$remote_name" main 2>/dev/null || say "could not refresh $remote_name/main; using the last fetched copy."
main_ref="refs/remotes/$remote_name/main"

list="$tmp/denylist.yaml"
if [[ -n "${LEAK_SCAN_DENYLIST_YAML:-}" ]]; then
  printf '%s\n' "$LEAK_SCAN_DENYLIST_YAML" >"$list"
elif [[ "$(git cat-file -t "$main_ref:.leak-scan/denylist.yaml" 2>/dev/null)" == blob ]]; then
  git show "$main_ref:.leak-scan/denylist.yaml" | tr -d '\r' >"$list" || {
    say "cannot read $remote_name/main's .leak-scan/denylist.yaml; push refused."
    exit 1
  }
else
  say "$remote_name/main has no .leak-scan/denylist.yaml and LEAK_SCAN_DENYLIST_YAML is not set; push refused."
  exit 1
fi

# Same parser as scan.sh's yaml_keys.
yaml_keys() {
  awk -v sec="$2" '
    $0 ~ "^"sec":"      { in_sec=1; next }
    in_sec && /^[a-zA-Z]/ { in_sec=0 }
    in_sec && /^  [^ #]/ {
      sub(/:.*$/, "")
      gsub(/^  /, "")
      gsub(/^"|"$/, "")
      if (length($0) > 0) print
    }
  ' "$1"
}

: >"$tmp/patterns"
for section in companies persons domains products operational; do
  yaml_keys "$list" "$section" >>"$tmp/patterns"
done
yaml_keys "$list" exceptions >"$tmp/exceptions"
if [[ ! -s "$tmp/patterns" ]]; then
  say "the denylist has no terms, which looks like a broken list; push refused."
  exit 1
fi

# The lines a diff adds, as "<file>\t<line>\t<text>". Reads `git diff -U0`.
added_lines() {
  # File headers are read only between "diff --git" and the first "@@", so an
  # added line that itself starts with "++ " is not taken for a header.
  awk '
    /^diff --git / { file = ""; header = 1; next }
    header && /^\+\+\+ / { file = ($2 == "/dev/null") ? "" : substr($0, 7); next }
    /^@@ /         { header = 0; split($3, a, ","); line = substr(a[1], 2) + 0; next }
    !header && /^\+/ && file != "" { print file "\t" line "\t" substr($0, 2); line++ }
  '
}

status=0
scanned=0
while read -r _local_ref local_sha remote_ref _remote_sha; do
  [[ -n "${local_sha:-}" ]] || continue
  [[ "$local_sha" == "$zero" ]] && continue
  if git cat-file -e "$main_ref^{commit}" 2>/dev/null; then
    base=$(git merge-base "$main_ref" "$local_sha" 2>/dev/null) || base=""
  else
    base=""
  fi
  # No common history with main: everything on the ref is new.
  [[ -n "$base" ]] || base=$(git hash-object -t tree /dev/null)
  scanned=1

  git -c core.quotePath=false diff -U0 --no-color --no-ext-diff --no-textconv --no-renames \
    --src-prefix=a/ --dst-prefix=b/ "$base" "$local_sha" -- \
    ':(exclude).leak-scan/denylist.yaml' ':(exclude)CONTRIBUTING.md' \
    | added_lines >"$tmp/added" || {
      say "cannot diff $remote_ref against $remote_name/main; push refused."
      status=1
      continue
    }

  hits=0
  while IFS= read -r pat; do
    [[ -n "$pat" ]] || continue
    while IFS=$'\t' read -r file line text; do
      skip=0
      while IFS= read -r ex; do
        [[ -n "$ex" ]] || continue
        if [[ "$text" == *"$ex"* ]]; then skip=1; break; fi
      done <"$tmp/exceptions"
      [[ $skip -eq 1 ]] && continue
      say "$remote_ref: $file:$line has a denylist term ('$pat')."
      hits=$((hits + 1))
    done < <(grep -E -- "^[^${tab}]*${tab}[0-9]+${tab}(.*[^A-Za-z0-9_-])?${pat}([^A-Za-z0-9_-]|$)" "$tmp/added" || true)
  done <"$tmp/patterns"

  if [[ $hits -gt 0 ]]; then
    say "$hits line(s) in $remote_ref name a private company, person or domain; push refused."
    status=1
  fi
done

if [[ $status -ne 0 ]]; then
  say "take the names out (core ships to every HQ install), or, for a word that only looks like a listed name, add it under exceptions in .leak-scan/denylist.yaml on main first."
fi
[[ $scanned -eq 1 && $status -eq 0 ]] && say "clean."
exit "$status"
