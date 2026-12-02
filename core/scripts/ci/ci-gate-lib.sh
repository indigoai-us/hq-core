#!/usr/bin/env bash
# Shared helpers for the pr-checks path gates (should-run-*.sh).
# Source this file; it defines functions only.

# ci_gate_forced MODE
# Succeeds when the event mode always runs the full suite: the nightly
# schedule, a manual workflow_dispatch, or a forced full run (the `full-ci`
# PR label or the workflow_dispatch full_run input).
ci_gate_forced() {
  case "${1:-}" in
    schedule|workflow_dispatch|forced) return 0 ;;
    *) return 1 ;;
  esac
}

# Top-level entries a path gate knows how to classify. A change under any other
# top-level entry is unknown, so every gated suite runs.
CI_GATE_KNOWN_TOP_LEVEL=" .agents .claude .claudeignore .codex .cursor .gitattributes .github .gitignore .grok .hqignore .ignore .leak-scan .obsidian .shellcheckrc AGENTS.md LICENSE README.md changelog.d companies core docs personal reports repos research test tests workspace "

# ci_gate_full_run_reason ROOT DIFF-RANGE...
# Prints a reason and succeeds when the change set must run every gated suite:
# git diff fails, the diff is empty, or a changed path is a workflow, a
# composite action, a CI script, a lockfile, or under an unknown top-level
# entry. Fails (prints nothing) when the path gate may decide. DIFF-RANGE is
# passed to git diff as given ("BASE HEAD" or "BASE...HEAD").
ci_gate_full_run_reason() {
  local root="$1" changed path top
  shift
  if ! changed="$(git -C "$root" diff --name-only "$@" 2>/dev/null)"; then
    echo "git diff $* failed"
    return 0
  fi
  if [[ -z "$changed" ]]; then
    echo "empty diff"
    return 0
  fi
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    case "$path" in
      .github/workflows/*|.github/actions/*|core/scripts/ci/*)
        echo "CI file changed: $path"
        return 0 ;;
    esac
    case "${path##*/}" in
      package-lock.json|npm-shrinkwrap.json|pnpm-lock.yaml|yarn.lock|bun.lock|bun.lockb|Cargo.lock|poetry.lock|uv.lock|Gemfile.lock|go.sum)
        echo "lockfile changed: $path"
        return 0 ;;
    esac
    top="${path%%/*}"
    if [[ "$CI_GATE_KNOWN_TOP_LEVEL" != *" $top "* ]]; then
      echo "unknown path: $path"
      return 0
    fi
  done <<< "$changed"
  return 1
}

# ci_gate_core_yaml_stamp_only BASE HEAD ROOT
# Succeeds when core/core.yaml changed between BASE and HEAD and every changed
# line is a release stamp (hqVersion or updatedAt). Release-stamp commits are
# about half of the pushes to main and change no shell behavior, so they do
# not select the platform shell smoke jobs on their own.
ci_gate_core_yaml_stamp_only() {
  local base="$1" head="$2" root="$3" diff line saw_change=0
  diff="$(git -C "$root" diff --unified=0 --no-color "$base" "$head" -- core/core.yaml)" || return 1
  [[ -n "$diff" ]] || return 1
  while IFS= read -r line; do
    case "$line" in
      'diff --git '*|'index '*|'--- '*|'+++ '*|'@@ '*) continue ;;
      '+hqVersion: '*|'-hqVersion: '*|'+updatedAt: '*|'-updatedAt: '*) saw_change=1 ;;
      *) return 1 ;;
    esac
  done <<< "$diff"
  [[ "$saw_change" -eq 1 ]]
}
