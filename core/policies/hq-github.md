---
id: hq-github
title: GitHub — always pass an explicit repo to gh
scope: global
when: (gh && (pr || run || issue || release || workflow || api || label || repo || secret || variable || ruleset || cache)) || (git && (push || fetch || remote))
on: [PreToolUse]
enforcement: hard
version: 3
created: 2026-04-29
updated: 2026-09-24
applies_to: [github]
public: true
vendor_public_ok: true
tags: [vendor:github, gate]
source: split-from-hq-github
---

## Rule

ALWAYS pass explicit `-R {owner}/{repo}` (or `--repo`) to every resource-scoped `gh` command (`pr`, `run`, `issue`, `release`, `workflow`), and use fully-qualified `gh api repos/{owner}/{repo}/...` paths — never rely on cwd `origin`.

Before acting on a PR, verify its identity (`gh pr view <N> -R <owner>/<repo> --json number,headRefName,state,url`) and confirm `headRefName`/`url` match the expected branch and repo.

## Reference

```bash
gh pr merge <N> --repo {owner}/{repo} --squash
gh run view <run-id> -R {owner}/{repo}
gh api repos/{owner}/{repo}/actions/runs/<id>
```

Full GitHub reference (GraphQL review threads, commit status slicing, GitHub App vs PAT) lives on demand in `hq-github-reference` (`qmd get -c hq-infra hq-github-reference`).
