---
id: hq-pr-review-light-local-footprint
title: Local PR reviews reuse one cached checkout per repo, run only affected checks, and clean up
when: (review || reviewer || conductor) && (pr || pull || clone || checkout || /tmp || install || vitest || tsc || suite)
on: [UserPromptSubmit, AssistantIntent, PreToolUse]
enforcement: hard
tier: 1
version: 2
created: 2026-10-22
updated: 2026-12-18
source: owner-directive
public: true
tags: [review, conductor, performance, disk]
---

## Rule

Review others' PRs locally through `hq core review-checkout`: one cached checkout per repo, affected checks only, one heavy run at a time, clean up after.

The review stays thorough. Only the machine footprint shrinks.

1. **One cached checkout per repo.** Run `hq core review-checkout prepare --repo OWNER/NAME --pr N`. It keeps one checkout at `workspace/review-cache/<owner>__<name>`. Never `git clone` a copy per PR or per PR head, and never put review checkouts in `/tmp`. If `prepare` exits 73, another review owns the checkout: wait for it, or run its `cleanup` if it was abandoned. Do not work around the refusal with a fresh clone.
2. **Install only when a lockfile changed.** `prepare` prints `install=needed|skip|none`. Install only on `needed`, through `heavy`, then run `hq core review-checkout installed --repo OWNER/NAME`.
3. **Run only what the diff touches.** `hq core review-checkout affected --repo OWNER/NAME` lists touched packages and test files. Run those tests and that package's type check and lint. Do not run a repo's full suite locally.
4. **Full suites come from CI.** Read `gh pr checks N -R OWNER/NAME`. If CI has not run, or is red for a reason the diff could cause, say so in the review instead of re-running the whole suite here.
5. **One heavy run at a time.** Wrap every install, build, type check and test run in `hq core review-checkout heavy -- <command>`. Queue the next review behind it.
6. **Clean up after posting.** Run `hq core review-checkout cleanup --repo OWNER/NAME --pr N` and delete any other log or probe file the review made. Notes worth keeping go to `workspace/reports/reviews/`, not `/tmp`.

`hq core review-checkout stray` lists leftover per-PR clones under `/tmp`. It deletes nothing; remove the ones your own reviews created.

## Reference

The full text behind the Rule section above: procedure, commands, examples and edge cases.

When you review someone else's pull request locally (`/review` on a PR, a
reviewer rota, a conductor's review duty), the review stays thorough and the
machine footprint stays small. Use `hq core review-checkout`.

1. **One cached checkout per repo.** Run
   `hq core review-checkout prepare --repo OWNER/NAME --pr N`.
   It keeps a single checkout at `workspace/review-cache/<owner>__<name>`,
   fetches `pull/N/head` into it and checks it out. Never `git clone` a new
   copy per PR or per PR head, and never put review checkouts in `/tmp`.
   One review owns the checkout from `prepare` until its `cleanup`. While it
   does, `prepare` for another PR of that repo exits 73 and names the active
   PR. Wait for that review to finish, or run its `cleanup` if it was
   abandoned. Do not work around the refusal with a fresh clone.
2. **Install only when a lockfile changed.** `prepare` prints
   `install=needed|skip|none`. Install only on `needed`, through `heavy`, then
   run `hq core review-checkout installed --repo OWNER/NAME`.
3. **Run only what the diff touches.** `hq core review-checkout affected --repo
   OWNER/NAME` lists the touched packages and test files. Run those tests,
   that package's type check and lint (for example `vitest related`, the
   package's own `test` script, the script's own `.test.sh`). Do not run a
   repo's full suite locally.
4. **Full suites come from CI.** Read the PR's GitHub checks
   (`gh pr checks N -R OWNER/NAME`). If CI has not run, or is red for a reason
   the diff could cause, say so in the review instead of re-running the whole
   suite on this machine.
5. **One heavy run at a time.** Wrap every install, build, type check and test
   run in `hq core review-checkout heavy -- <command>`. It holds
   one lock per HQ, so reviews never run heavy commands in parallel. Queue the
   next review behind it.
6. **Clean up after posting.** When the review is posted, run
   `hq core review-checkout cleanup --repo OWNER/NAME --pr N`. It deletes the
   per-review scratch directory and PR ref, releases the checkout for the
   next review, and keeps the cached checkout.
   Delete any other log or probe file the review made. Review notes worth
   keeping go to `workspace/reports/reviews/`, not `/tmp`.

`hq core review-checkout stray` lists leftover per-PR clones under `/tmp`
(`rv-*`, `rev-*`, `review-*`, `pr-*`) with their sizes. It deletes nothing;
remove the ones your own reviews created.

This covers checking out a PR for review. The `hq-core-review` audit script
keeps its own private worktree and cleans it up on exit; it needs no change.
