- Fixed (secret scan, feedback_b0af3152): `commit-secret-scan.sh pr-check` now runs `hq scan secrets --repo <top> --range <base_sha>..HEAD` when the installed hq CLI advertises `--range` (hq-cli #2208, 5.345.171+). It scans only what the branch's commits added, so values already on the base and old copies of untouched lines are no longer flagged, and rules and allowlists come from the base's `.gitleaks.toml`. Exit codes 0 and 1 pass through; 2 and any other non-zero code fail as 2. Older CLIs keep the snapshot scan from #1629 unchanged. Regression tests: `core/scripts/tests/commit-secret-scan.test.sh`.
## [Unreleased]
- Changed (`/hq-sync` goes through `hq`): the skill ran the old sync program directly, which the server now refuses. It runs `hq sync push --all` and `hq sync pull --all`, hands each vault on the new sync over by name, and says in plain words what happened to each one. It never counts a handed-over vault as moved, and it asks for an HQ update when hq-cli is older than 5.345.375. `/setup`, `/new-agent`, `/new-hire`, `/hq-files`, `/hq-share`, `/schedule`, `/designate-team` and `/daily-brief` now read exit 3 from `hq sync` as handed over, not failed. Regression test: `.claude/skills/hq-sync/tests/hq-sync-run.test.sh`.
- Changed (choices are always asked with the picker): the HQ and HQ Operator output styles told sessions to write a choice as a numbered list in chat, while `decision-queue-one-at-a-time` asked for one clickable picker. Both styles, that policy, `hq-audience-mode`, `quiet-by-default-narration` and the `/startwork`, `/hq-heal`, `/team-access`, `/to-tickets`, `/idea`, `/execute-task` and `/retro` skills now say the same thing: ask with the host's picker (`AskUserQuestion`, `request_user_input` or `ask_question`), write the finding behind the choice in full first, and use a numbered list only on a host with no picker.
- Docs (safe deletes): the charter, `/hq-files`, `/hq-sync` and the deleted-file recovery policy now explain how deleting works when a company has safe deletes on. Deleting a synced file on your machine only takes it off that device; the vault copy stays. To delete for everyone, run `hq files delete <path> --dry-run` to preview, then delete after confirming; `hq sync undo` reverses it. `hq sync off --list` shows what is not syncing here and `hq sync on <path>` brings a path back. Deleting locally is a supported way to free space. `/hq-files` also documents the new `edit` access level (add and change, but not delete, move or rename). Safe deletes is switched on per company; do not release this before the company safe-deletes rollout.
- Fixed (console docs, feedback_ede84a02): `hq-console.md` no longer lists `/personal/profile` as the place to edit name, avatar, secondary emails, or sign-in methods. That page is account deletion only, and only when `console.account-delete` is on; with the flag off the nav item is hidden and a direct visit goes to the landing page. Name and avatar are in the HQ desktop app Settings. Secondary emails are not edited on the console profile page. Regression test: `core/scripts/tests/hq-console-profile-docs.test.sh`.
- Fixed (slow guards on fleet bots): `HQ_MASTER_CHILD_TIMEOUT` now limits directory-layer hooks only on events whose hooks cannot block the tool call, prompt or compaction: PostToolUse, PostToolUseFailure, PostCompact, Notification, SessionEnd, SubagentStart and PermissionDenied. Hooks on those events can still add context, so a SubagentStart context hook that runs past the limit (2 s on fleet bots) still loses its output, as before this change. On every other event (PreToolUse, UserPromptSubmit, PreCompact, SessionStart and any event not listed) a directory hook gets `HQ_MASTER_BLOCKING_CHILD_TIMEOUT` (default 120 s), so a guard such as a review gate that calls `gh pr view` is no longer killed at the 2 s fleet limit and turned into a block. SessionStart is on the long limit because its hooks bind the session: `35-work-mesh-session-start.sh` runs its offline `hq mesh context reconcile` preflight and, on a bind, `hq mesh context default get`, each with its own 2 s limit, so its foreground path can run past 2 s. Stop and SubagentStop keep `HQ_MASTER_STOP_CHILD_TIMEOUT` and the Stop budget. The native hq-hook engine models this event list from the first hq-cli release whose list also has SessionStart on the long limit; until then it hands directory hooks to master-hook, and older hq-cli releases answer them with the old 2 s limit or hand them to master-hook. Regression test: `core/scripts/tests/master-hook-blocking-child-timeout.test.sh`.
- Fixed (HQ worktree block, owner way out): the plain-language lead of the block shown when a chat opens inside `.claude/worktrees` now gives the exact way out. It names the HQ folder to select, says to set the environment to Local (Choose Environment > Local) before the first message, and says this choice is made in the Claude app, so deleting and reinstalling HQ does not change it. The old line only said to open a new chat from the company's sidebar group, which a new owner does not have, and the new chat could open in a worktree again. `core/scripts/tests/block-hq-worktree-session.test.sh` covers the paragraph on SessionStart, UserPromptSubmit, PreToolUse, the cwd-only case and an unknown canonical path.
- Added (signals settings and `/signals run`, re-land of the part of #1742 that #1776 deferred): `core/settings/signals.yaml` and `core/settings/signals-adapters.yaml` ship again, and `/signals` gains a `run` subcommand. The hq-cli release they need is published; `core.yaml` already requires hq-cli 5.345.217 or later, which reads both files. `signals.yaml` holds every key hq-cli reads, each set to the hq-cli built-in default: `maxTurns` 40, `maxBudgetUsd` 2.00, `lateStartHour` 22, `briefWaitMinutes` 20, `incremental.max_turns` 12, `incremental.max_budget_usd` 0.40, `rider.interval_seconds` 20 and `rider.detect_interval_seconds` 60, so a computer with the file runs as one without it. `signals-adapters.yaml` lists the five adapters hq-cli registers (meetings, slack, linear, attio, gmail), all enabled, with the built-in hq-flags key for slack, linear and gmail; the earlier per-adapter `schedule` hints are dropped because hq-cli does not act on them. `/signals run` runs `hq signals run --trigger job --json` for the morning job and `--trigger chat --force` for "Try now", first runs the daily brief's engine check (`brief_gate.py engine`) and, when it cannot confirm the engine is on, adds or moves no job and says so; otherwise it moves the built-in hot-signal-sync job, or adds a prompt-driven job (which passes `--catch-up` when the bot's late-run notice is present, on the classic CLI bot runtime) only when that job is gone. Its failed-run reply says the brief still builds with a note that signals are out of date, and promises no retry, since only the built-in job schedules one. `agents-and-bots.md` no longer says a daily-brief trigger for a signals run is unavailable. Regression test: `core/scripts/tests/signals-settings.test.sh` (pinned hq-cli values, the daily brief's settings reader, the `/signals run` skill text and the engine check, and with `HQ_CLI_REPO` set a comparison with the hq-cli source), run in the daily-brief-tests CI group.
- Fixed (daily brief stale-signals notice, wording): the text a person reads now fits the cards and reads plainly. Dates are short ("Oct 1", with the year only when it is not this year's by the brief's local day), formatted by one helper, `brief_gate.human_date`; machine fields such as `last_good_run.date` keep the ISO date. The corner tag on a stale signal card is "From Oct 1" instead of "Signals from 2026-10-01": at most 17 characters, so it fits the smallest card with a company badge, where the old tag ran past the edge and lost the day. Each part of the notice card now says something the others do not. The title says how old the signals are, date first, under the tag "Stale signals": "Last updated Oct 1" (the last good run's date), "Last updated Oct 1 · Acme Inc" when the brief covers more than one company, and "No signals yet · Acme Inc" when no run has ever finished. The date leads because the app draws two lines of title: a line at the narrowest S card holds at least 17 characters (114 px of text at a widest-glyph 6.5 px), which fits "Last updated" on line 1 and the longest date on line 2, so only the name, one block of "·" and at most 15 characters, can be clipped. On the opened card the same title takes two lines at 19 characters a line, except a named title with last year's date, which takes three. The opened text says why, in one plain sentence led by the company's name ("Acme Inc: sign-in to a connected account failed."), since the app draws a badge only when the page's cards span more than one company; when no run has ever finished it says so first ("No run has finished yet, so signal cards are hidden. Sign-in failed."). The card sets `drill.bot`, so Ask my bot sends one statement with nothing repeated ("Signals for Acme Inc were last updated Oct 1. Sign-in to a connected account failed."). No sentence uses a possessive of a company name. Hard caps: 76 characters for the opened text, so the two lines the app shows hold all of it, and 43 for the title; a long name is cut with an ellipsis (27 characters and between words in the opened text, 15 and two words in the title) and the date and the reason are never cut. The notice `line` no longer says "press Try now", since the brief page has no such control; the sentence moved to a new field, `try_now_line`, in `signals_stale`, `brief-data.json.signals_stale` and `brief.json.signals_notices`, and the closing reply, which offers Try now, appends it. The page built by code for a stale brief greets the reader by `brief-data.json.person.name` when the data has one; with none the headline reads "Good morning, here is your brief." instead of "Good morning, You." (the app always writes a comma and the name field after the greeting, and rejects a blank name). A brief whose signals are not stale is unchanged. Regression tests: `StaleWording` in `test_brief_page.py`.
- Fixed (credential guards, regression from #1911): `redact-credential-output.sh` printed a scheme-less hyphenated Authorization value (for example a UUID-style API key) in clear when whitespace followed it. The rule read any hyphenated word as a scheme and masked only the next word. The hyphenated scheme alternative now lists only `Klaviyo-API-Key` and `AWS4-HMAC-SHA256` (any case), so an unknown hyphenated word is the credential value and the whole value is masked again, in plain, tab, JSON, escaped-JSON, `curl -H`, verbose and `Proxy-Authorization` forms, and in the lower-case form written with an equals sign. A new rule also covers an unknown scheme word, hyphenated or not (`X-Api-Key`, `DPoP`, `Splunk`, `SSWS`), followed by a token of 8 or more characters: the scheme word and the token are both masked. Before, the guard masked only the scheme word and the token printed in clear (the non-hyphenated schemes leaked on main as well). Bearer, Basic, Token, Digest, Negotiate, NTLM, Klaviyo-API-Key and AWS4 handling from #1911 is unchanged. Regression tests: `core/scripts/tests/redact-credential-output.test.sh` [13].
- Fixed (policy enforcement gate, feedback_c058483f): the count phrase "attachment count" or "attachment counts" no longer declares an attached brief. Agent wording such as "file and attachment counts ... the full file" matched, failed closed with a path the agent could not satisfy, and blocked every later Slack post in that conversation. Every other use of "attached" or "attachment" still declares a brief, for example "follow the brief in the attachment" or "the spec is in the attachment: spec.md", and still fails closed. Regression tests: `core/scripts/tests/policy-enforcement-gate.test.sh`.
- Changed (daily brief signals gate): a failed signals run no longer costs the brief. When today's run fails (a sign-in or setup failure, a failure whose retry time has not come or whose retry failed too, a run that ended without a finished record or could not be started) or the wait reaches `briefWaitMinutes` with the run still going, `/daily-brief` Step 0 now goes on to Step 1 and builds the brief from every other source; before, it built nothing and replied that the brief was waiting for signals. `brief_gate.py check` still exits 2 with `state: failed`, now with `action: build-stale` and a `signals_stale` object (`code`, `reason`, `detail`, `last_good_run`, `try_now`, `retry`, `next_retry_at`, `line`, `section_line`, and the same fields per company in `companies`); a `waiting` gate carries it too, for the second exit 1 in a row. `last_good_run` is the newest earlier run folder, up to 30 days back, where the company was ready and the extract step finished, so a skipped run does not count. The sentences are fixed in code and code carries them the whole way; the agent does not word or copy the notice. Each company's notice is kept in `brief-gate.json.staleCompanies`, which every gate write carries forward for companies outside its own scope, so a check for another company cannot drop it. `brief-sweep.py` copies the company's entry to `brief-data.json.signals_stale` (`brief_signals.gate_stale`). `brief_page.py notice` (new) and `attach` write `brief.json.signals_notices`, a list of `{company, code, reason, last_good_run, try_now, line, section_line}` (the app does not draw this field or `learned_notes`; the page is where the reader sees the notice). On the page, each stale company gets its own notice card (`signals-stale-<slug>`, a `broke` note with the warning glyph, the company's badge and the tag "Stale signals") first beside the lead; its title, which the app draws on the closed card, says what happened to that company's signal cards: "last good run <date>" or "signal cards left out". Cards that come from a stale company's signals (to-dos, decisions, anything citing a meeting or an email) get the corner tag "Signals from <date>" and a `why` that starts with `section_line`, or are left out when the company has no good run; a company with fresh signals is not marked. A stale brief ships a valid page: `notice` writes one built by code when `brief.json` has none, and `attach` attaches that page in place of a written page that is missing or invalid, and restores a notice card the written page dropped or changed. The page built by code reads `brief-data.json` only (never `page.json` or `page-draft.json`) and is checked with the page validator before it is written; when none passes, both commands exit 2 and write no page, and the closing reply carries the notice. `notice` exits 1 when `brief-data.json` cannot be read; `attach` keeps exit 0 there, as before, and says so in its output. `brief_rank.py --check` reports `signals_notice_problems` when `brief.json` does not match the `brief-data.json` beside it or a stale brief has no valid page with the notice. The closing reply (Step 6) gives one line per stale company with "Try now", which re-runs signals and, when the gate comes back ready, rebuilds the brief with no notice; on exit 1 it now continues with the plain wait command, so a company that is only waiting is started. A ready, running, off or error gate carries no `signals_stale`, a gate error still builds the brief as before, and the flag-off probe is still read-only. Regression tests: `StaleSignalsTest`, `StaleNoticeKeepingTest` and `StalePageSkillTextTest` in `test_brief_gate.py`, `GateStaleNotice` in `test_brief_signals.py`, `StaleSignalsPage` in `test_brief_page.py`.
- Added (daily brief signals gate): `/daily-brief` Step 0 waits for today's local signals run before it builds, when a morning job runs the signals engine on this computer. `.claude/skills/daily-brief/scripts/brief_gate.py check` reads `workspace/signals/runs/<today>/{company}.json` and `{company}.lock` as `hq signals run` writes them (run record schema v2), writes `brief-gate.json` (`waiting`, `running`, `failed` with `nextRetryAt`, `ready` or `off`) for the desktop, and with `--start-run` starts one `hq signals run --trigger brief --company <slug>` per waiting company in the background and waits for it up to `briefWaitMinutes` (default 20), counted across calls; `--max-seconds` keeps each call under a short command timeout. A run still going at the limit is left running and the brief is not built; the reply names the reason and the retry time. A partial run whose adapters step failed still counts as ready when its extract step finished, and the brief names the failure in a warning line; when extract did not finish, it counts as failed. A failure with `errorKind` `config` or `auth` is not retried on its own (`retry: manual`) until the person presses Try now, which uses the same short-call wait (`--retry-now`) for the failed companies only. The gate fails open: an error in the gate itself exits 4 (`state: error`) and the brief builds as before. Step 0 first asks the read-only `brief_gate.py engine` whether the engine runs here, so a flag-off brief writes no gate file and reads no company. Process liveness uses the Windows process API on Windows, and `hq` is resolved through PATHEXT. When the hq-cli flag `cli.bot-signals-engine-job` is off (the default) and no job run is recorded today (or yesterday's job time plus 2 hours has passed), the gate answers `off` and the brief builds exactly as before: no run is started and no local-signals or yesterday's-run section is added. `brief_gate.py summary` prints yesterday's run totals and per-adapter cursor freshness for the brief's signals section. Regression tests: `.claude/skills/daily-brief/scripts/test_brief_gate.py`.
- Fixed (daily brief signals gate, engine on): "Try now" (`brief_gate.py check --retry-now`) now starts a run for a company the gate shows as failed with no record of its own (the run wrote nothing, exited 2 or could not be started) and for the no-company case; before, it started nothing and the same retry time came back. A run that could not be started now keeps a retry slot. An error pass keeps the previous gate's company list, and a call with no `--companies` and no `summary.json` judges the companies with a record in today's run folder, so it no longer starts one run for every company, including one waiting on a manual fix. With the engine off, `brief_gate.py engine` replaces a same-day `brief-gate.json` left in another state with an `off` gate once, so the desktop does not show "Waiting for signals" next to a finished brief; with no file or an `off` file it still writes nothing, and a `running` or `waiting` gate checked in the last 5 minutes is left for the session polling it. `off` gates keep the company list and retry times for a later flag-on the same day. Each `brief-gate.json` write uses its own temp file before the atomic rename, so concurrent writers cannot leave a half-written file. A retry that has come due is now started: a `check` without `--start-run` reads the retry time and leaves it, and the `--start-run` call that starts the run sets the next retry time 15 minutes on. Before, Step 0's first check used the retry and the wait call that followed started nothing, so a run that failed with a transient error was never retried that day. The wait call in Step 0 now has its own exit table in SKILL.md and fails open like the first check: exit 4, any other exit, or output without a `state` builds the brief as before, and only exit 2 stops it. After a wait timed out on a run that still holds its lock, later calls answer `failed` at once while that same lock is held, instead of waiting `briefWaitMinutes` again on every pass; `--retry-now` waits again. A v1 running record keeps the wait limit across calls. A `--companies` value with a path part exits 4, and `briefWaitMinutes` is kept between 1 and 180.
- Fixed (credential guards, feedback_166f01a7, PR 1911 review C1 and C2): `block-credential-file-read.sh` fails closed on environment values it cannot resolve. When a command names a credential file, an interpreter or awk whose environment holds a value from another variable, a substitution or `${X:-...}` is blocked, as are `env -S` / `--split-string` and `shopt -so allexport` (treated like `set -o allexport`). `BASH_ENV` and `ENV` (prefix, `env`, or exported earlier) and `--init-file` / `--rcfile` are now read operands of the shell, so `BASH_ENV=<credential file> bash -c :` is blocked. False blocks removed: `grep --include='*.env.example'` and other `*.env.<template>` globs, and an environment value under `~/.ssh` or `~/.aws` that is not a key or `~/.aws/credentials` (agent socket, `AWS_CONFIG_FILE=~/.aws/config`). Regression tests: `core/scripts/tests/credential-read-guard.test.sh` section [27].
- Fixed (credential guards, feedback_166f01a7): three pattern gaps, closed by tightening. (1) `redact-credential-output.sh` now redacts any Slack token (`xoxb-`, `xoxp-`, `xoxa-`, `xoxo-`, `xoxs-`, `xoxr-`, `xoxe-`) wherever it appears in Bash or Read output, including free text such as an `op item get` notes field, JSON strings and multi-line output, with no key name needed; the prefix is kept (`xoxb-[REDACTED]`). (2) `block-credential-file-read.sh` now blocks an interpreter (python, node, ruby, ...) whose environment names a credential file: a `NAME=/path/.env` prefix, `env NAME=...`, or an earlier `export` / `declare -x` in the same command, as in `F=/srv/app/.env python3 -c "open(os.environ['F'])"`. A `*.env` name such as `prod.env` inside interpreter code now counts when a quote closes the string after it. (3) A recursive `grep`, `rg` or `ag` whose file-name filter selects credential files (`grep -rl --include=.env`, `rg -l -g .env`, `ag -G`) is now a loud block that explains why: hidden or git-ignored files such as `.env` can drop out of such a search without a warning. Before, it ran and could return an incomplete list. Listing files with `find <dir> -name .env` and `grep -l PATTERN <named path>` still pass. Regression tests: `core/scripts/tests/redact-credential-output.test.sh` [12] and `core/scripts/tests/credential-read-guard.test.sh` [27].
- Fixed (credential guards, feedback_166f01a7, review follow-up): more gaps closed by tightening. (1) A `*.env` name in an interpreter's environment now blocks: values are checked as if a quote closed them, so `F=/srv/app/prod.env python3 -c "open(os.environ['F'])"` and `app.env` with `node -e` no longer pass. (2) `redact-credential-output.sh` redacts a Slack token whatever comes right before it, including ANSI color codes from `grep --color=always` or `rg --color=always` and plain letters or digits. (3) The environment check also follows `export F` before the assignment, `set -a` / `set -o allexport`, `F+=...`, `printf -v F ...` then `export F`, and `local -x`, and covers awk programs that read `ENVIRON`. `.envrc` counts as a credential name in interpreter code. `ag --file-search-regex` (the long form of `-G`) gets the same loud block as `ag -G`. The hook header now says that `rg --files` with a credential file-name filter (`rg --files -g '.env'`) is blocked too. Regression tests: `core/scripts/tests/redact-credential-output.test.sh` [12] and `core/scripts/tests/credential-read-guard.test.sh` [27].
- Fixed (credential guards, feedback_3a8f7046): `redact-credential-output.sh` now redacts a Klaviyo private key (`pk_` followed by 20 or more letters or digits, with a word boundary or the start of the text before it) wherever it appears, with no key name or header needed; the prefix is kept (`pk_[REDACTED]`). The Authorization header rule now masks the whole value in every form: besides Bearer, Basic, Token and Digest it takes Negotiate, NTLM and any hyphenated scheme such as `Klaviyo-API-Key` or `AWS4-HMAC-SHA256` (with its comma-separated parts), in a `curl -H` argument, a JSON header or a verbose request line. Before, the scheme `Klaviyo-API-Key` was read as the value and the key after it stayed in clear. Prose such as "Authorization failed" has no colon and stays readable. Regression tests: `core/scripts/tests/redact-credential-output.test.sh` [13].
- Fixed (scope guard, follow-up to #1879, regression of feedback_94966335): a handoff summary passed as `--summary "$(cat <<'EOF' ... EOF)"` whose JSON names the bound company and holds a `$(...)` in a quoted value was refused as an unresolvable path. The shell lexer in `core/scripts/hook-lib.sh` now (1) reads double quotes in a message heredoc body the way Bash 3.2 counts parentheses, so a line keeps the body hidden when each double-quoted span closes on its line and holds no bare parenthesis and no quote inside a `$(` of its own; a quoted `(` with a bare `)` on a later line still prints the lines after it; (2) treats the `--summary` and `--title` text of `core/scripts/handoff-finalize.sh`, run directly or as the first operand of `bash`/`sh`, as message text like a PR body or commit message; (3) leaves a hidden body line out of the outer word as well, so it does not reach guards as a record of its own. Company paths in that text are still checked by the scope guard's full-text scan.
- Tests (resumework): `core/scripts/tests/resumework-resolve-prefix.test.sh` now covers lookup of a nested archived thread by its complete `T-` id, by the complete id with `.json`, and by the bare id without `T-`. All three resolve to the one archived thread. The resolver is unchanged: the `T-` prefix handling shipped earlier already matches a complete id against nested archive file names.
- Fixed (scope guard on long Write and Edit content, feedback_346a71a9): for Read, Write, Edit, MultiEdit and NotebookEdit, `mandatory-scope-authorizer` now case-folds only the extracted `file_path` or `notebook_path`, not the whole hook payload. The payload of a Write or Edit carries the full new content, and on case-insensitive volumes (macOS APFS) the fold ran over all of it before any check. Its cost grows with every mention of the HQ root or of `companies/` in the content, so under the stock macOS `/bin/bash` 3.2 that Cursor and the Claude desktop app use for hooks, an edit of a path-dense company README ran past the 25 s guard cap and was refused with "guard timed out". The checks for these tools read only the path, so hook time no longer depends on content size. Folding the decoded path is also stricter than folding JSON text, where an escape such as `Companies` could hide a case variant. Bash, Grep and Glob still fold the whole payload; the long Bash payload cost is handled separately in #1852. Regression test: `core/scripts/tests/scope-authorizer-file-tool-fold-path.test.sh` (Linux and stock macOS Bash legs in `pr-checks.yml`).
- Fixed (start_session auto mode, feedback_da78413b): `spawn-company-handoff.sh` pre no longer denies a brief whose last line is the tag this parent already wrote. Auto mode refuses hook `updatedInput`, so the caller retries with the tagged brief and was blocked. Replay of another session's nonce is still denied. Regression test: case 23 in `core/scripts/tests/spawn-company-handoff.test.sh`.
- Fixed (security, company isolation, desk follow-up to feedback_0a9cbd6a): the scope guard now checks the Skill tool. Claude Code reads a skill's SKILL.md itself when the Skill tool runs, so no Read reached `.claude/hooks/mandatory-scope-authorizer.sh`, and an HQ-root session or an hq bot turn bound to one company could load another company's skill body by name. The guard now refuses a Skill call whose name matches a skill of a company outside the session's scope. The names of a company skill are its folder name under `companies/<slug>/skills/` (or `companies/<slug>/.claude/skills/`) and its frontmatter `name`, compared without case, and also as `<slug>:<name>` and `hq-<slug>:<name>`. The requested name is compared as given, after each `:` and with leading `hq-` removed, so `otherco:x`, `hq-otherco:x`, `companies/otherco:x` and a bare `x` all match otherco's `x`. A name that starts with an out-of-scope company prefix is refused whatever follows. An unbound session treats every company as out of scope. The rule reads only the company SKILL.md files. It does not follow links, read the transcript or look for the folder Claude Code would load, so it costs about as much as a Read check: the name set is cached in `workspace/.scope-skill-names/` and rebuilt when a company skill folder or SKILL.md changes. A core or own-company skill whose name a company skill also uses is refused outside that company, and the refusal names the company skill and says to bind the company (`core/scripts/hq-session.sh`) or rename one of the two skills. Also fixed: a Read, cat or Grep of a copied company skill mirror (`.claude/skills/<slug>:<name>`, or a user-level `hq-<slug>:<name>` copy) is now checked as that company's path, so an unbound session or one bound to another company can no longer read the copy. In Bash the mirror is checked on each word's value after quote removal and brace expansion, so `otherco\:x`, `otherco"":x`, `otherco':'x`, `.claude/sk\ills/otherco:x`, `{otherco:x,y}` and `other{co,}:x` are refused like `otherco:x`, and a skills path that holds a `$'...'` escape is refused. A mirror whose source in `companies/` was removed or renamed still answers to its folder and frontmatter names as its company's skill; the name-set cache is now `workspace/.scope-skill-names/v2`. Plugin, personal and core skills with names no company skill uses are unchanged. `hook-registry.json` dispatches the guard for `Skill`, and `core/scripts/hook-corpus/corpus.json` is regenerated for that row. Not changed: the skill list still shows every company's skill names and descriptions in an HQ-root session, because Claude Code has no per-session skill filter. Regression cases: the Skill and copied-mirror sections of `core/scripts/tests/scope-authorizer-symlink-dirs.test.sh`.
- Fixed (scope guard, feedback_bc1ed7ee): `git -C repos/private/<repo>` or `cd repos/private/<repo>` on a symlink to a checkout outside HQ that the owner root list does not cover was refused with a generic reason, so the user had to resolve the link by hand. The block now says which check failed. For an unlisted checkout it names the link, the directory it resolves to and the line to add to `$HOME/.hq/repo-symlink-roots`, and for a git checkout it gives the real path to use until then (`git -C <real path> status`). A link into a company folder, a path that leaves the checkout, a sensitive path and a rejected root (`/`, `$HOME`, the HQ root, a folder above one of them) each get their own reason. Owner list lines may now start with `~/` for a folder under `$HOME`; other relative lines are still ignored. What is allowed is unchanged: a listed checkout works for `git -C` and `cd` as before, the list stays owner-only, and `companies/manifest.yaml` is still not the registry. Regression cases: `core/scripts/tests/scope-hook-false-blocks.cases.sh` (run by `mandatory-scope-authorizer.test.sh`).
- Fixed (hook speed on Windows, feedback_45868a9c): the policy hook launched `derive-trigger-facts` twice for every PostToolUse, once for the tool output facts and once more as PreToolUse for the command facts of the same payload. `.claude/hooks/inject-policy-on-trigger.sh` now asks for both in one launch with `derive-trigger-facts.sh PostToolUse --with-command-facts` (hq-cli #2508) and reads the two records from a file, as the PreToolUse and UserPromptSubmit pair already did. The flag is passed only when the resolved hq CLI package is at or above the release that adds it (`POLICY_FACT_COMMAND_PAIR_CLI_FLOOR`, read with the same builtin version check as the companion floor), or when the tree's helper is a local stand-in for the release forwarder and the engine bridge is off. An older CLI, whose JS companion and Rust engine answer an unknown argument with a shell fallback, never sees it and keeps today's two native launches; so does a CLI whose version the hook cannot read. Which policies fire is unchanged: the records are the same two fact sets and `run_in_background` is still dropped from the command facts. The engine bridge passes the same flag under the same rule. Regression test: `.claude/hooks/tests/inject-policy-posttool-one-fact-launch.test.sh`.
- Fixed (Work Mesh clarification on Codex, feedback_7192fc45): the Codex branch of `core/hooks/UserPromptSubmit/35-work-mesh-turn-start.sh` told the agent to pass every decision option to `request_user_input` in one call, but `request_user_input` takes 2 to 3 choices per question (`hq-codex-decision-gate-fallback`, `decision-queue-one-at-a-time`). With more than 3 options it now pages them the way the `AskUserQuestion` branch does (#1824): one question per call, in the order given, the next 2 options plus a third choice labelled 'More options' that opens the next page, and every remaining option on the last page once 3 or fewer remain. Option ids and labels stay as listed, and a decision with 3 or fewer options gets the same single-call text as before. Regression test: `core/scripts/tests/work-mesh-live-hooks.test.sh`.
- Fixed (disk use, timeout journal files of a running session): two per-session files in `workspace/.hook-timeout-journal/` grew for as long as their session ran. `<session>.tsv`, the timing journal, gets one row per dispatched hook and was cut back to the 40 rows its reader takes only when a timeout was reported, so a session that reported none kept every row. `master-hook.sh` now cuts it back at most once every 10 minutes (the time of the last check is kept in `<session>.tsv.compact-stamp`), under the same compaction lock as before. An event that is not due reads the stamp with builtins and starts no process; a due event starts one `wc`, and the `tail` and `mv` only when the journal holds more than 40 rows. Rows written by the Codex and Grok adapter core go to the same journal and are cut back by the same check. `<session>.tsv.meta` got four lines from `inject-policy-on-trigger.sh` on every run. `master-hook.sh` rewrites that file at the start of an event only while its timeout sentry is on, so with the sentry off, or with the injector run by an adapter and no master hook, the file grew by four lines per run. The injector now rewrites the file on every run: the runtime lines that head it and one set of the four policy lines, 6 lines in all, with builtins and no process. A file that grew under the old append is rewritten to 6 lines by the next run. Regression check: `core/scripts/tests/master-hook-timeout-journal-size-bound.test.sh`.
- Fixed (/garden policies pass, feedback_34db91b5): `core/scripts/garden-policy-pass.sh` proposed heavily used rules for retirement. On a 17-day-old install it flagged 60 of 182 rules as having "no retrievals in 90 days". It counted only direct reads from the retrieval ledger and ignored trigger-loader injections, which is how most rules are used. It also judged a 90-day window over 17 days of history. Three changes:
  - Ids that the trigger loader delivered within `--days` now count as use. The pass reads the per-session `.txt`, `.turn.txt` and `.full.txt` ledgers in `workspace/orchestrator/policy-trigger-state/` that were modified inside the window, plus `.seen.tsv` rows whose epoch is inside it. Footers and deferred queues do not count.
  - A rule read or injected within the window is never retired, whatever other candidate rule matches it. It is listed as `stay` with the reason.
  - Absence of use is judged only when the retrieval ledger or the trigger-state ledgers reach back at least `--days`. Otherwise the rule stays with "covers less than N days; absence not judged".

  Regression tests: sections [5] and [6] of `core/scripts/tests/garden-policy-pass.test.sh`. The existing fixture's ledger now reaches back past the window.
- Fixed (/delegate, feedback_6ea99712): `core/scripts/hq-delegate-repo.sh` put the HQ root in front of an absolute `repo.path`, so a project whose PRD names a repo outside the HQ tree failed with `not a git repository: <root>//Users/...`. An absolute `repo.path` (including a Windows drive path) is now used as-is, and an HQ-relative path still resolves under the root. `hq-delegate-verify.sh` looks for that repo's `.env.schema` the same way. (`hq-delegate-secrets.sh` has the same prefixing, but open PR #1833 rewrites that block, so it is left for that PR or a follow-up.) Regression test: case 7 of `core/scripts/tests/hq-delegate-repo.test.sh`.
- Fixed (lanes Stop gate, feedback_746a422a): `core/scripts/lib/resolve-hq-bin.sh`, which the lanes senior Monitor Stop gate and the lanes reminder use to find `hq`, did not search the HQ desktop app's toolchain. A session launched from the app could therefore block every turn end with "hq CLI is missing from PATH" even though hq was installed. The fixed install list now includes `~/Library/Application Support/Indigo HQ/toolchain/npm-global/bin`. When hq comes from a toolchain `npm-global/bin`, the toolchain's `node/bin` is also appended to PATH, so a `#!/usr/bin/env node` hq can run. Both directories go through the existing ownership and write-permission checks, and no environment variable can add a directory. Regression cases: the toolchain block in `core/scripts/tests/lanes-senior-monitor-stop-gate.test.sh`.
- Fixed (register-project, feedback_2b8e4bc8 follow-up): `core/scripts/register-project.sh` updated every Board entry that matched the project (same id, mesh project id or `prd_path`), so an existing duplicate entry stayed on the board with fresh thread and channel ids. When more than one entry in `companies/<co>/board.json` matches, `register-project.sh <co> <project>` and `register-project.sh --board <co> <id>` now refuse before they call `hq mesh` or change board.json, and print the matching ids and `bash core/scripts/board-project-id.sh check <co>`, which lists every duplicate id. Remove or renumber the duplicates so one entry remains, then re-run. A single match and a new project register as before. The hq-cli native port prints the same message. Regression test: `core/scripts/tests/register-project.test.sh`.
- Fixed (security, missing or unusable hook registry): with no daemon check, a `.claude/hooks/hook-registry.json` that was missing or could not be read gave master-hook no registry rows, so every PreToolUse guard, the scope authorizer included, was skipped and a cross-company read went through. For Bash, Read, Grep, Glob, Edit, Write, MultiEdit and NotebookEdit (the tools the scope authorizer guards) master-hook now does this. With no registry file it runs `mandatory-scope-authorizer.sh` on its own, as the Codex and Grok adapters already do, and refuses with the missing-safety-check line when that script is gone too. A registry path that cannot be read or parsed (an empty or truncated file, trailing text, a document that is not an object, a `hooks` value that is not an object, an unreadable file, or a directory, FIFO, device or dangling symlink at the path) refuses the call with one line, `BLOCKED: the HQ hook registry .claude/hooks/hook-registry.json cannot be read or parsed, so the guards cannot run; failing closed. From a terminal outside this session run git -C "<root>" checkout -- ".claude/hooks/hook-registry.json" (or hq rescue), then retry.` A path that is not a regular file is never handed to jq, and the unreadable verdict is not cached, so a registry restored with an older mtime applies at once. Other tools, other events and the Codex and Grok adapters keep their behaviour. Regression test: `core/scripts/tests/master-hook-registry-fail-closed.test.sh`, which also pins the missing scope authorizer refusal with the daemon down and up.
- Fixed (merged write guard shadow, feedback_47e16565): the SessionStart refresh no longer prints `HQ merged write guard shadow input invalid (SyntaxError)` on every session start. master-hook pipes the payload with `printf '%s'`, with no trailing newline, and `.claude/hooks/merged-write-guard-shadow-refresh.sh` and `merged-write-guard-shadow.sh` read stdin with a line loop that dropped a last line without a newline. The refresh then parsed an empty string, and the PreToolUse shadow found no session id and recorded nothing. Both loops now keep that last line. Regression test: `core/scripts/tests/merged-write-guard-shadow.test.sh` case 1b.
- Fixed (Cursor company binding): in Cursor, a chat could not bind a company and stayed on its `personal` SessionStart binding. Cursor sends `conversation_id` on every hook and `session_id` only on sessionStart, and exports no chat id to shell commands. `core/scripts/lib/session-id.sh` adds `session_id_from_payload` (`.session_id // .conversation_id // .conversationId`), used by master-hook, the scope authorizer, the Work Mesh hook, `hook-lib.sh` and `core/hooks/Stop/70-work-mesh-turn-end.sh`. master-hook gives children a Claude-shaped Cursor payload (`session_id` from `conversation_id`, tool `Shell` as `Bash`, so the Bash guards now check Cursor shell commands). On an allowed Cursor shell call it returns `updatedInput` with the command prefixed by `export HQ_SESSION_ID=<conversation_id>;` (not on Windows), and a command that opens with `core/scripts/hq-session.sh set company_slug <slug>` is bound on the payload id by the hook. Regression tests: `core/scripts/tests/master-hook-cursor-session.test.sh`, `session-id.test.sh`, `mandatory-scope-authorizer.test.sh` ("[cursor]").
- Fixed (slow Stop): Stop and SubagentStop hooks now share one `HQ_MASTER_STOP_BUDGET` (default 30 s, counted from the first budgeted Stop hook). Directory-layer Stop hooks time out after `HQ_MASTER_STOP_CHILD_TIMEOUT` (default 10 s, was 120 s each) and registry Stop hooks keep their registry timeout, each capped by what is left of the budget; a hook the budget cannot reach is skipped with a stderr note. `conduct-lanes-link-deliver` (conduct link delivery), `lanes-senior-monitor-stop-gate` and the blocking Stop gates (`checkpoint-stop-gate`, `enforce-capability-link-render`, `enforce-final-message-link-placement`, `enforce-humanize-before-send`) are exempt, so a slow earlier hook cannot make an enforcement gate fail open: they keep their own timeouts, are never skipped for budget, and their run time is not charged to it. On a Cursor Stop payload the Claude-only Stop gates (`checkpoint-stop-gate`, `enforce-capability-link-render`, `enforce-final-message-link-placement`, `enforce-humanize-before-send`, `lanes-senior-monitor-stop-gate`) do not run: Cursor sends no `stop_hook_active` and sets no loop limit for Claude-style hooks, so their block could repeat as automatic follow-ups. Regression test: `core/scripts/tests/master-hook-cursor-session.test.sh`.
- Fixed (credential redaction, feedback_c4aa4a7e): `redact-credential-output.sh` no longer hides the secret name in `gcloud secrets versions access <version> --secret=<NAME>`. gcloud reads that flag as a secret name, but the key rules treated the name after `--secret=` as a credential and showed `[REDACTED]`, so the command could not be pasted. The name is now shown only when the whole line is exactly that command (leading spaces or a `$ ` prompt and trailing spaces are allowed), the version is `latest` or 1 to 4 digits, and the name is all upper or all lower case, at most 80 characters, with two to five `-` or `_` segments. One segment must be a secret word (`key`, `secret`, `token`, `password`, `passwd`, `pass`, `pwd`, `credential`, `auth`, `apikey`, or a plural). Every segment is under 16 characters, a segment over 7 characters does not mix letters and digits, at most one segment has a digit, and at most three segments are not a secret word, of which at most one has 8 to 12 characters. A passphrase or token in that slot (`correct-horse-battery`, a mixed-case value) is redacted as before. Every other form is redacted exactly as before: `--set-secrets` and `--update-secrets` lists, mount paths, `projects/<project>/secrets/<NAME>` values, a quoted name, another flag, word or command on the same line, and another tool's `--secret=`. Regression tests: `core/scripts/tests/redact-credential-output.test.sh` section [11].
- Fixed (policy injector on Windows, feedback_45868a9c): the policy injector's fast path now also resolves a Windows pnpm global `hq` shim. pnpm's shim execs the package under its global directory (`"$basedir/global/5/node_modules/@indigoai-us/hq-cli/dist/index.js"`, or `../global/...` from a `bin` folder), and the resolver used to accept only npm's `"$basedir/node_modules/..."` target. So on pnpm installs every hook event fell through to the forwarder and started Node, about 1.6 s per call. The resolver now accepts any quoted `"$basedir/<relative>"` exec target that ends in `node_modules/@indigoai-us/hq-cli/dist/index.js` and holds only plain path characters. The last one in the shim wins, and the file must exist. The CLI version floor and the package.json memo check still apply, and a shim for another package, or a target with a shell expansion in it, keeps the forwarder. npm shims already resolved since #1396. Regression tests: `.claude/hooks/tests/inject-policy-fact-helper-windows-shim.test.sh` section 7.
- Docs (ontology gardener is off by default, feedback_4cec1f06): `core/knowledge/public/hq-core/ontology-gardener.md` now says the cloud gardener runs only for a company whose owner turned on the `ontologyEnabled` setting, that it is off by default, and that while it is off no `ontology/`, `signals/` or `company-brief.md` appears in the vault and no error is reported. It names the commands to check it (`hq company --company <slug> settings get`, which shows `ontologyEnabled` from the hq-cli release that carries the matching fix) and to turn it on (`hq company --company <slug> settings set --ontology-enabled true`). The trigger section now says the 4-hour schedule applies only to enabled companies. Before, the doc described the schedule as running for every company.
- Fixed (credential guard, feedback_d7a993c8): `block-credential-file-read.sh` now has a 20-second budget for checking a Bash command. Every simple command and command substitution costs a parse, so a long inline script ran the guard for 54 s, close to its 60 s registry timeout. When the budget runs out, the guard blocks the call (fails closed) and tells you to put the commands in a script file and run that file. It is no longer left running until the master hook kills it with no verdict. `HQ_CREDENTIAL_GUARD_BUDGET_SECONDS` can lower the budget (tests use 1 s) but never raise it. Commands that finish within the budget get the same verdicts as before, and the registry keeps the guard `fail_closed`. The clock is checked during the whole analysis: while the command's tokens are read, in the binding, substitution and grouping passes before the per-command loop, and in the substitution prescan. On macOS `/bin/bash` (3.2), those early passes alone took about 20 s on a long command. Regression tests: `core/scripts/tests/credential-read-guard-time-budget.test.sh`, wired into `pr-checks.yml` for Linux bash and macOS `/bin/bash`.
- Fixed (security, missing safety guard scripts): a PreToolUse safety guard (registry `"safety": true`) whose script is missing now blocks the tool call, the same as an unreadable one, with `BLOCKED: a required HQ safety check is missing (<id>). Run hq rescue from a terminal (or re-run /update-hq) to repair it, then retry.` Before, master-hook and the Codex and Grok adapters skipped the row, so deleting or renaming a guard script switched it off; only `fail_closed` rows blocked in master-hook. It applies to master-hook sequential and parallel dispatch, and to the Codex and Grok adapters through a new `missing` dispatch record from `hqad_iter_registry`; the Codex `HQ_CODEX_LAUNCH_FAIL_OPEN=1` switch does not pass it. The row's prefilter and hook profile still apply first, so a guard that would not have run for the call, or that `HQ_DISABLED_HOOKS` turns off, is still skipped. A guard marked both `safety` and `fail_closed` gets the new message. Missing scripts on other events, and missing non-safety rows without `fail_closed`, are still skipped. The adapters read `safety` from `hook-registry.json` with jq; when they fall back to the critical guard set they still skip missing scripts as before. The fallback applies when `hook-registry.json` is absent or unreadable, when the hook payload is malformed (an unparseable payload, payload frame or payload field), when the registry's event entry is malformed, and when a registry frame is malformed. The native `hq-hook dispatch` engine gives the same verdict (hq-cli). Regression tests: `core/scripts/tests/master-hook-safety-guard-timeout.test.sh` section 4f and the missing-guard cases in `core/scripts/tests/adapter-safety-guard-exit.test.sh`.
- Added (`/free-disk-space`): two modes for disk that the cache and worktree modes missed. `prune-hq-history` runs `git prune --expire=1.hour.ago` on the HQ root git (objects written in the last hour stay, so a git command running at the same time keeps its new objects) after a dry run that counts the unreachable loose objects and their size on disk; it holds the autosave lock and stops if autosave is running. `trash-disabled-mirror` moves an HQ sync git recovery copy that sync has disabled (`~/.hq/hq-root-git/<id>` with `hq-sync-mirror-disabled.json`) to the Trash only when every object in it (commits reachable from its refs, HEAD and reflogs, and unreferenced objects such as a dangling commit or a lone blob) exists in the current HQ root's git; it keeps a copy with any object the HQ root lacks, a non-bare copy with an index or working-tree changes, a copy that cannot be read, every copy when the HQ root is shallow, an active copy, and a copy the HQ root lists in `objects/info/alternates`, and it never deletes. `prune-hq-history` refuses while a repo under the HQ root or a recovery copy borrows the HQ root's objects through `objects/info/alternates` (for example a `clone --shared`). Both refuse `--apply` without `--yes`. `scan` now sizes `<hq>/.git` and `~/.hq`, reports loose versus packed HQ git size, warns when the last autosave commit is 7 or more days old, lists disabled HQ sync recovery copies (without claiming they hold the HQ root's objects), and reports a lower bound (`partial`, `>=`) for an area that times out instead of `unknown`. Regression tests: `core/scripts/tests/free-disk-space.test.sh`.
- Fixed (`hq-storage.sh large --json`): the report no longer fails with `jq: Argument list too long` on a repo with a few hundred thousand objects. The history and current parts reach jq through files instead of `--argjson`. Regression test: `core/scripts/tests/hq-storage.test.sh`.
- Fixed (policy text, feedback_fbc0cbc3): `core/policies/hq-surface-generated-deliverables-immediately.md` told sessions to send every deliverable with `SendUserFile` but said nothing for when that tool refuses the file, for example in a host that sends files only inside a project thread. A new rule 5 says the deliverable is then still unsent: in the same turn, open the file or give one clickable link, and share it with `/hq-share` or `/deploy` when the user needs it elsewhere, naming the refusal in one line. Regression check added to `core/scripts/tests/hq-surface-generated-deliverables-policy-format.test.sh`.
- Fixed (session company binding, feedback_763b7911): a held or resumed session with no company now binds the sole manifest company at SessionStart, exactly as a new session does. Before, a session that already had `~/.hq/work-context/sessions/<sid>.json` (one started before the company existed, or resumed) got the manifest fallback only when its Work Context said `unresolved`, so it stayed unbound and the scope hook refused every `companies/<co>` read until a manual `hq-session.sh set company_slug`. The fallback still applies only when the manifest lists exactly one real company, never on fleet machines, and never replaces a bind: `session_auto_bind_apply_manifest_locked` in `core/scripts/lib/session-auto-bind.sh` reads the binding again under the session's `.company-lock-set.lock` (the lock `hq-session.sh` and scope minting share) and keeps an explicit, parent or spawn bind that landed meanwhile. A device default still never relabels a held session without the `repairHeldWithDefault` opt-in.
- Fixed (hook timeout reports, early phases dropped): `hook_timeout_attach_debug_context` in `hook-timeout-probe.sh` keeps a timeout report under the 2,048-byte receiver limit by dropping `phase_timings` entries. It dropped the oldest entries first, so the one-off `startup`, `source` and `config_load` phases were lost first once a dispatch ran enough children (one more child hook in the fixture was enough). It now drops older repeats of a phase first, oldest first, so repeated `external_command` samples go before the early phases and the latest sample of each phase stays; only then does it drop the oldest remaining entries. The byte limit is unchanged. Regression test: the early-phase case in `core/scripts/tests/hook-timeout-sentry.test.sh` section 21.
- Fixed (nested HQ installs, feedback_fa035609): an HQ install inside another HQ install's tree (a second HQ, or a test fixture under `repos/` or `workspace/`) now resolves to its own root. `core/scripts/resolve-hq-root.sh` returns the nearest root at or above the cwd: that root beats the `~/.hq/root` pointer, and it beats `HQ_ROOT` when `HQ_ROOT` names a directory that contains it. Before, the pointer and an inherited `HQ_ROOT` both won over the cwd walk-up, so a nested install resolved its parent. `master-hook.sh` now rebinds an inherited `HQ_ROOT` that names an HQ install (it has `core/core.yaml`) containing its own root to its own root before it runs child hooks, and unsets the company variables inherited with it (`HQ_ACTIVE_COMPANY`, `HQ_COMPANY`, `HQ_COMPANY_SLUG`, `HQ_COMPANY_UID`, `HQ_POLICY_COMPANY`, `HQ_SPAWN_COMPANY`, `HQ_SPAWN_COMPANIES`), so child hooks read this install's sessions and company scope. Claude Code itself still reads `.claude/settings.local.json` (env such as PATH, and permissions) and `.claude/skills` at the git repository root, and CLAUDE.md files from every folder above the cwd; a hook cannot change that. At SessionStart in a nested install, master-hook names those files and the fix (`git init` the nested install or move it out, and list the parent CLAUDE.md files under `claudeMdExcludes`). It names only files that exist, and only up to the outer HQ root, so a CLAUDE.md above HQ (such as `~/.claude/CLAUDE.md`) is never listed. `HQ_NESTED_ROOT_WARNING=0` silences the note; tests whose fixtures sit inside the checkout and compare master-hook output set it. `hook-gate.sh`'s fallback, used when its own `core/scripts/hook-lib.sh` is missing, now anchors the root lookup on its own install, so an HQ root planted under the cwd cannot supply `hook-lib.sh`. Regression test: `core/scripts/tests/nested-hq-root-isolation.test.sh`.
- Fixed (policy triggers on non-Bash tools): `.claude/hooks/inject-policy-on-trigger.sh` exited early on every PreToolUse and PostToolUse event whose tool was not Bash, and the registry dispatched it only for Bash, so a policy's `when:` never matched an Agent/Task prompt or a Write/Edit file path or content. On PostToolUse the hook now builds trigger text for those tools: Agent and Task from `description` and `prompt`; Write, Edit, MultiEdit and NotebookEdit from the file path plus the first 8192 characters of the new content (`content`, `new_string`, each `edits[].new_string`, `new_source`); Read from the file path. Tool output and `old_string` are not scanned. The text is extracted in the hook's existing jq call and evaluated through the same fact helper, output budgets, dedupe ledger and 30-minute seen window as a Bash command, with one fact-helper launch per event. `.claude/hooks/hook-registry.json` adds a PostToolUse entry for `Agent|Task|Write|Edit|MultiEdit|NotebookEdit|Read`. For these tools `.claude/hooks/master-hook.sh` runs the policy-vocabulary prefilter on the same bounded trigger text instead of the whole tool input and output, so a Read or Edit whose text holds no policy word skips the injector without starting it. Other tools and non-Bash PreToolUse are still skipped, the PreToolUse enforcement re-run stays Bash-only, and the hook still exits 0 on any error. Regression test: `core/scripts/tests/inject-policy-non-bash-tools.test.sh`.
- Fixed (hook latency, completion-marker leak): `master-hook.sh` left one zero-byte `<invocation>.<n>.done` file in `workspace/.hook-timeout-completions/` on every event where a hook ran through the hq-hook engine bridge and the engine gave no verdict (any exit but 0 or 2, such as 75 for a script-hash mismatch). The sequential fallback took a second marker and only that one was queued for the end-of-dispatch removal. The bridge run's marker is now queued too. The age-based sweep removed these files after an hour; until then each one added to the directory every event globs. Regression test: `core/scripts/tests/master-hook-completion-marker-leak.test.sh`.
- Fixed (scope guard timeouts on 16.0.46, feedback_075f4505, 6e8aaa84, 8e92cfec, 180ba972, 13a3d9e0): `mandatory-scope-authorizer` still hit the 25 s hook cap on long command chains and on python or node heredocs under the 6000-character scan limit, which #1852 did not cover. Four spots did whole-command work once per word or per path: `scope_token_is_standalone_word` ran `${text//[;|&<>...]/ }` over the whole command for every word it checked (close to length x length under the stock macOS `/bin/bash` 3.2, so a 4 KB chain of `ls ... | wc -l; jq ...` commands took 34 to 45 s, a 5.8 KB chain over 60 s, and a `handoff-finalize.sh` call with a 4.7 KB single-quoted `--summary` over 60 s); `scope_candidate_is_inert_text` masked the whole command again for every company path in it; `scope_check_tar_program_options` matched its tar regex over the whole command once per simple command, which is every line of a heredoc program; and about 2,500 token checks per 5 KB heredoc forked the hook to read `$(scope_command_head_index)`. The word view and the tar-word test are now built once per command text, the inert-text check tests separators and newlines on the raw text before masking (the mask never changes them), and the head index is set without a subshell. On the authorizer alone under `/bin/bash` 3.2 (C locale, busy machine), a 5.8 KB chain now takes about 5 s, the finalize call above about 7 s, and 5.8 KB python and node heredocs about 6 s, down from over 60 s, over 60 s, and 10 to 15 s; under `en_US.UTF-8` the heredocs went from 19 to 34 s to about 10 s. A long single-quoted argument with a `;` in every sentence (`--summary 'line 1 about companies/x work; line 2 ...'`, 4 KB) is only slightly faster (about 11 s to 9 s) and can still reach the guard's own 18 s budget under UTF-8 or load, where it is blocked with the "Command too long" message (fail closed), not by the host timeout. Allow and block decisions are unchanged. Regression test: new section 6 of `core/scripts/tests/mandatory-scope-authorizer-bash32-payload.test.sh` (Linux and stock macOS Bash legs in `pr-checks.yml`).
- Fixed (/resumework, feedback_76a8b4f7): `resumework-resolve.sh` now resolves a partial thread id that starts with `T-`, such as `T-20261109-135034-theme-settings-`. The name search used `find -name "T-*<id>*.json"`, so an id that already began with `T-` needed `T-` twice in the file name and only an exact full id matched. An id that starts with `T-` is now matched as a prefix of the file name (`<id>*.json`, and the same rule for vault keys), so a short `T-a` or `T--` cannot resolve to one unrelated thread mid-name; any other id keeps the substring match. Full ids, prefixes with or without `T-`, and slugs all resolve; an ambiguous prefix still lists every candidate, newest first; a bare `T-` matches nothing and runs no vault search; and ids with find pattern characters are still rejected. Regression test: `core/scripts/tests/resumework-resolve-prefix.test.sh`.
- Fixed (hook latency and disk use, timeout journal never pruned): nothing removed files from `workspace/.hook-timeout-journal/`. Each session left its timing journal (`<session>.tsv`) and the cache files beside it, and a dispatch that was killed left its breadcrumb and phase files, so the directory grew by several files per session. With `HQ_HOOK_PARALLEL=1`, `master-hook.sh` found its per-child breadcrumbs with a glob at the end of every event, which reads the whole directory. The breadcrumb names are now built from the child indexes, so no event reads the directory, parallel or sequential. `master-hook.sh` now sweeps the directory at most once every 60 minutes (the time of the last sweep is kept in `workspace/.hook-timeout-journal.swept`, with the same stamp check as the completion-marker sweep): one `find` removes per-dispatch files older than 60 minutes and per-session files older than 7 days. A journal is appended to on every event of its session, so a session that is still running keeps it; the cache files are rebuilt by their readers when missing. A directory that already holds thousands of files is cleaned by the first event after the update with no manual step. An event that is not due reads no directory and starts no process for the sweep. Regression check: `core/scripts/tests/master-hook-timeout-journal-prune.test.sh`.
- Fixed (hook latency, scope check ran twice with hqd on): in the HQ-root project with the hqd socket on, a PreToolUse ran `mandatory-scope-authorizer.sh` and `inject-policy-on-trigger.sh` twice, once from the hook registry and once through hqd's `policy.check`, and a blocked command printed its block message twice (once under the session id, once under `hqd-<company>-<session id>`). The registry owns the check, because it also runs with the daemon down. `master-hook.sh` now sends no `policy.check` when its own registry loop runs the scope authorizer for the tool call. The hqd call stays when the registry will not run the authorizer in that invocation: another harness dispatched the registry, the authorizer is opted out, its script is missing, or the registry has no authorizer row for the tool. `hqd-hook-shim.sh` no longer sends `session.get` on events with no hqd operation (UserPromptSubmit, PostToolUse, Stop and every event other than SessionStart, PreToolUse and SessionEnd); the reply was discarded. On those events the shim exits 0 without contacting the daemon, so it no longer prints the `HQ daemon unreachable` line there, and `master-hook.sh` does not start it. Regression checks: `core/scripts/tests/master-hook-hqd-single-check.test.sh`, `core/scripts/hqd-hook-shim.test.sh` and `core/scripts/tests/master-hook-hqd-adapter-skip.test.sh`.
- Fixed (security, safety guards that crash or fail): a PreToolUse safety guard (registry `"safety": true`) now allows only with exit 0. Exit 2 stays its own block. A signal death, exit 1, or any other code blocks the tool call with `guard crashed, blocked: <id> was killed by signal 11 (SIGSEGV, exit 139), so this tool call was not checked.` or `guard failed, blocked: <id> exited <n> without a verdict, so this tool call was not checked.` Before, master-hook passed 139 on and Claude Code, Codex and Grok all ran the call unchecked. Exit 1 blocks because a guard's internal error (`set -e`, or an unbound variable under `set -u`) exits 1 under bash 5 but 127 under `/bin/bash` 3.2, so the same bug allowed on one shell and blocked on the other. Non-safety hooks keep exit 1 as a non-blocking hook error. The rule applies on every runner path: master-hook sequential and parallel dispatch (exec, source, timeout, perl and plain-bash runners), the hq-hook bridge fallback in master-hook, the Codex adapter (which exited with the guard's raw status, and Codex treats any exit but 2 as non-blocking), the Windows Codex launcher `hq-codex-hook.cmd` (it passes the adapter's exit code on), and the Grok adapter (it already denied every non-zero exit and now leads the deny reason with the same message). A guard marked both `safety` and `fail_closed` gets the new message instead of `BLOCKED: ... failing closed`. Timeouts keep the `guard timed out, blocked` reason. On Codex, the operator switch `HQ_CODEX_LAUNCH_FAIL_OPEN=1` still passes a guard that could not be launched (the adapter's existing launch-failure test: exit 126 or 127 with a launch cause, an unreadable script, or no hook-lib launcher), safety guards included, and only when the switch is set to `1` in the adapter's own environment; it is read once before any library is sourced. A safety guard that ran and exited 1, died by a signal, exited any other code, or exited 126 or 127 by itself still blocks with the switch set. The `test-codex-hook-adapter.sh` stub gate now launches guards with `bash <script>` like the real `hook-gate.sh`, since a direct exec of an unreadable file under `set -e` exits 1 on macOS `/bin/bash` 3.2 and 126 on bash 5. Regression tests: `core/scripts/tests/master-hook-safety-guard-timeout.test.sh` sections 4a, 4c, 4d and 4e, `core/scripts/tests/adapter-safety-guard-exit.test.sh` (including the `HQ_CODEX_LAUNCH_FAIL_OPEN` cases), and `core/scripts/test-codex-hook-adapter.sh`.
- Fixed (scope guard under Homebrew bash 5.3 on macOS): `mandatory-scope-authorizer` died with SIGSEGV in about 1 run in 15. With LANG empty, its `unset LC_ALL` (and the `local LC_ALL=C` in `bash-arith-subst-guard-lib.sh`) made bash's libintl `setlocale("")` call CoreFoundation inside a forked subshell, which is not fork-safe. The guard now sets an unexported `LANG=C` when LANG is empty, so every locale reset names a locale. `master-hook.sh` sets the same unexported `LANG=C` before any child runs: its perl runner's `LC_ALL=C perl` unwind crashed master-hook's own forked subshell the same way, about 1 run in 10 when coreutils `timeout` is missing, which reported an allowing safety guard as crashed. With no LANG, Homebrew bash 5.3 had resolved the shell locale to UTF-8 through CoreFoundation, so both shells now use C byte semantics; the checks that decide already run under `LC_ALL=C`, and hooks see the same environment as before. Decisions are unchanged: 68 payloads, unbound and bound sessions, `/bin/bash` 3.2 and bash 5.3, main and this change gave the same exit code and stderr.
- Fixed (policy benchmark, feedback_7ff5406c): `policy-benchmark.sh live` no longer reports a median of 0. It counts only each session's `<sid>.txt` ledger, not the injector's `.turn.txt`, `.full.txt`, `.footer.txt` and `.deferred-soft.txt` files in the same folder, and an empty ledger now adds one 0 instead of two (`grep -c` prints 0 and exits 1, so `|| echo 0` printed a second 0). Regression test: `core/scripts/tests/policy-benchmark.test.sh` case 4.
- Fixed (/startwork company resolve, feedback_fdbd311f): `core/scripts/startwork-context.sh resolve --arg` now compares slugs and company names with case, hyphens, underscores and spaces removed, so `movefwd`, `MoveFwd` or `move_fwd` reach the `move-fwd` company instead of returning no candidates. An exact slug still wins first. A slug or name that normalizes equal to the argument wins next, then a unique normalized slug prefix. When two companies normalize equal (for example `north-star` and `northstar` for `North_Star`), or an argument is a prefix of two, resolve still exits 3 with both as candidates. An argument with no letters or digits matches nothing, and candidate order no longer depends on the locale. Regression test: the hyphen- and case-insensitive resolve block in `core/scripts/tests/startwork-context.test.sh`.
- Fixed (Codex hooks ran twice, feedback_bf4df70e): `core/scripts/remove-retired-core-hooks.sh` now also cleans the user's Codex hooks file (`${CODEX_HOME:-~/.codex}/hooks.json`). Codex loads that file in every session, so legacy `hook-gate.sh` entries registered there ran next to the HQ adapter from `.codex/config.toml`. Only entries in the legacy form `'<hq-root>/.codex/hooks/hook-gate.sh' <id> '<hq-root>/.codex/hooks/<id>.sh'` for this HQ root, where `<id>.sh` is one of the retired legacy scripts and is no longer on disk after the file pass, are removed (a retired script kept for local edits keeps its entry and keeps running); the user's own hooks (including the user's own scripts in `.codex/hooks/` run through `hook-gate.sh`), `hq install --global` entries and entries for other HQ roots are kept. The file is backed up under `workspace/.hq-update-check/settings-backups/` first, and removed when nothing else is left in it. If the file stops parsing between the count and the rewrite, or the rewritten copy does not parse, nothing is written, and the temp copy is removed even on an interrupt. `--check` reports the count without writing. Regression test: `core/scripts/tests/remove-retired-core-hooks.test.sh` case 14.
- Fixed (core-write guard, feedback_fff53135): a Bash `cp`, `mv` or `rsync` onto `.claude/settings.local.json` or `.claude/personal-context.md` (and onto other core.yaml exclude paths) with a relative path is no longer refused. `block-core-writes-bash.sh` removes every word that names an always-writable path before it parses the command, so in `cp .claude/settings.backup.json .claude/settings.local.json` the source took the destination's place and the copy was refused, while a python rewrite of the same file passed. The guard itself is frozen (`merged-write-guard-shadow.test.sh`) and is unchanged; the two hook-lib helpers it calls for this step, `hq_bash_strip_core_yaml_exclude_tokens` and `hq_strip_tokens_containing_literals` (no other caller), now replace a word whose whole path is always writable with a stand-in in place when every command is a plain `cp`/`mv`/`rsync`/`mkdir`/`touch`/`tee` with options that cannot create or copy a link, or a text command. Any other shape (`ln`, `cp -s`/`-l`/`-a`/`-r`, `rsync -a`, `sudo`, an interpreter, a heredoc, ...) keeps the old removal, so a link planted at an always-writable path that points into `.claude/hooks/` stays blocked as on main. Only a whole path is masked: the exact file, a path inside an excluded directory, a temp or backup sibling of the two fixed files, or a bare file name when every `cd` goes to `.claude`. A word that merely contains such a path, or has a `..` segment, is checked like any other word, so `cp evil.sh .claude/kit/../hooks/x.sh` and `.claude/hooks/settings.local.json/../x.sh` are now blocked (main allowed them). Still refused: `cp`/`mv`/`rsync` onto these files with an absolute path, because the guard's second scan re-reads the original command and checks absolute targets; changing that needs the frozen guard. Regression tests: `core/scripts/tests/block-core-writes-bash-writable-mask.test.sh` (own CI step; not replayed by the parity harness), `core/scripts/tests/hook-lib-strip-exclude-tokens.test.sh`.
- Fixed (hook context flood, feedback_d69d01c0): `master-hook.sh` now bounds the total hook context of one turn-start event: 32 KB on SessionStart and 16 KB on UserPromptSubmit, for Claude and for Codex (the Codex adapter runs the same master-hook). Each child already had its own bound, but nothing bounded their sum, so one handoff turn could inject about 60 KB of reminders, hints and status text around the task. Over the budget, output from the task and handoff hooks (auto-startwork, rewrite-resume-sentinel, spawn-company-handoff, auto-session-project, the conduct hooks), from a hook that exited 2, and from inject-policy-on-trigger is kept and placed first. JSON that carries a control field, `systemMessage` (text the user sees) or a `sessionTitle` is always kept, and so is output from once-only notice hooks that record a notice as shown before they print (welcome-brief-ready, the setup reminder, natural-language-router, the deferred desktop-update notice, the work-mesh clarification, the hq-monitor queue drain, session-title and the check-hq-update settings-healed notice). The rest is kept in arrival order while it fits, and one closing line names what was left out. Under the budget the output is unchanged. `HQ_HOOK_CONTEXT_BUDGET_BYTES` changes the budget (0 turns it off). Tool events keep only their per-hook bounds. The duplicate delivery from twice-registered Codex hooks is fixed separately (feedback_bf4df70e). Regression test: `core/scripts/tests/master-hook-context-budget.test.sh`.
- Fixed (/delegate verify, feedback_38d04516): `hq-delegate-verify.sh` no longer reports a referenced file as missing when the file is in the vault but its row in the `hq files browse` table was not recognised (or the listing came back throttled). Before failing a referenced file, the verifier now reads it back with `hq files cat <key> --company <co>`. A file that reads passes as "read back"; a file that does not read still fails, is named, and blocks the pickup DM as before. The other finding on that row (`--audience both` refused for person senders) was fixed by #1673 in hq-core v16.0.45. Regression test: `core/scripts/tests/hq-delegate-verify.test.sh`.
- Fixed (security, shell lexer): a quote character inside a trailing comment no longer hides the command before it from the Bash guards. `hq_shell_simple_commands` in `core/scripts/hook-lib.sh` had no comment handling, so in `cp evil.sh .claude/hooks/x.sh #'` the quote opened a string that ran to the end of the input and no record was emitted; block-core-writes-bash, the scope authorizer and the other guards that use the lexer then allowed the cp, which Bash runs. An unquoted `#` at the start of a word now begins a comment to the end of the line, as in Bash, and input that ends inside a quote emits the words read so far. A `#` inside a word (`a#b`, `$#`) is unchanged. Found in review of #1854. Regression tests: `core/scripts/tests/hook-lib-comment-lexer.test.sh` (run as its own CI step, outside the guard parity harness), `core/scripts/tests/scope-case-fold.test.sh`.
- Fixed (shell lexer, found while reviewing feedback_fff53135): `hq_shell_simple_commands` in `core/scripts/hook-lib.sh` now reads ANSI-C quoting and the PID expansion the way Bash does. Inside `$'...'` a backslash escapes the next character, so an escaped quote no longer ends the string early and leaves a quote open over the rest of the line. A quote right after `$$` is an ordinary single quote. Before this, commands such as `echo $'\''; cp evil.sh .claude/hooks/x.sh` hid the `cp` from every Bash guard that uses the lexer, so the write was allowed. Regression test: `core/scripts/tests/hook-lib-ansi-c-lexer.test.sh` (lexer records and `block-core-writes-bash.sh` end to end), now run in CI.
- Fixed (security, shell lexer): `hq_shell_simple_commands` in `core/scripts/hook-lib.sh` now reads three more shapes the way Bash does, so a write into a protected folder that Bash runs is no longer hidden from block-core-writes-bash and the other guards that use the lexer. (1) Escapes inside an ANSI-C string are decoded into the word as Bash 5 decodes them (hex, octal, `\u`, `\U`, `\c` and the one-letter escapes; a NUL byte ends the rest of the string); the raw output keeps the word as written. An escaped quote decodes to a bare quote like every other escape, so a protected path with an escaped quote in it reads as the path Bash runs. The one exception is a string that holds nothing but escaped quotes (for example `$'\''`): it keeps the dollar sign and the escapes as written, the shape the strip-exclude and block-core-writes-bash tests assert, because it holds no text that could spell a path. Bash 3.2 has no `\u` or `\U` escape and keeps both as written, so for those the record is printed a second time with the Bash 3.2 reading, and a guard blocks if either reading is protected. A decoded newline, tab, space or separator byte becomes `?`, so it cannot split a record (guards read records line by line) or a target word (block-core-writes-bash splits targets on whitespace again). (2) A backtick substitution starts a new parse: a `#` at the start of a word inside it is a comment only up to the closing backtick, and a quote opened inside it ends at the closing backtick. (3) A heredoc body is read as data up to its delimiter line: quotes and `#` in the body are ordinary characters, so an apostrophe no longer opens a quote over the commands after the heredoc. Body words are still shown to guards, and `$(...)` in an unquoted body is still read as a command. (A backtick in an unquoted body starts a substitution for quotes and comments, but its first word keeps the backtick, so the command in it is not recognised yet; a follow-up PR fixes that.) A `<<` inside `$((...))`, `((...))`, `$[...]`, `${...}` or the subscript of `name[...]` at the start of a command is a shift and starts no heredoc, nor does a `<<` directly inside a compound array assignment (`a=( [1<<2]=3 )`, `declare -A m=( [k<<]=v )`); a `$(...)` inside any of these reads `<<` as a heredoc again, and a `[` in a case pattern ends at the pattern's `)`; and a heredoc inside a backtick substitution ends at the closing backtick, so a comment on a later line is not read as words that replace a write target. Input that ends in a backslash now still emits its last command. Not covered here: block-core-writes-bash's own text prefilter exits before the lexer runs when an escape replaces a character of the protected folder name itself. Regression test: `core/scripts/tests/hook-lib-lexer-escapes-backticks-heredocs.test.sh` (its own CI step, outside the guard parity harness).
- Fixed (Work Mesh event ids under comma-decimal locales): `work_mesh_ulid` (core/scripts/lib/work-mesh-enqueue.sh) read the time part of an event id from `EPOCHREALTIME` by splitting on a dot. Under a locale whose decimal separator is a comma or another character (de_DE, fr_FR, ar_EG), bash prints `EPOCHREALTIME` with that separator, so the split failed: the id had a wrong time part or the helper exited with "value too great for base", and the Work Mesh hook event was dropped. All three callers now share one parser, `hq_epochrealtime_parse` in `core/scripts/lib/epochrealtime.sh`, which takes the seconds as the leading digits and the fraction as every digit after them, so the result is the same in every locale: `work_mesh_ulid`, `hqad_event_watchdog_now_ms` (`hook-adapter-core.sh`) and the queue item ids in `hook-stop-async.sh`. Behaviour under dot locales is unchanged. Regression test: `core/scripts/tests/work-mesh-ulid-comma-locale.test.sh` (parser cases with dot, comma and Arabic-decimal strings run everywhere; the end-to-end case skips when no non-dot-decimal locale is installed).
- Fixed (/startwork Repos list, feedback_6f38938d): `startwork-context.sh` now reads manifest `repos:` items indented deeper than the key (the usual 6-space YAML list) and shows the basename for absolute paths. Before, only 4-space `    - ` items matched, so a valid list was skipped and the block printed `Repos (0): none`. Regression test: `core/scripts/tests/startwork-context.test.sh` ("repo list items indented deeper than the key").
- Fixed (scheduled tasks and the company scope guard, feedback_99a188cd): a Claude Code scheduled-task run that started with no company bound (no sole company, no device default) stayed unbound, so the scope guard refused its first command under `companies/<co>/` and the unattended task failed. The first-prompt company bind in `.claude/hooks/natural-language-router.sh` skipped it twice: it only rebinds a device-default session, and the run's first line is the `<scheduled-task ...>` wrapper, which the mention scan strips. A scheduled-task run now binds the one company its evidence names: the run's cwd under `companies/<slug>/`, `companies/<slug>` paths in the task text, and a cue in the task's first line (`prompt_company_mention_scheduled_task_resolve` in `core/scripts/lib/prompt-company-mention.sh`). All evidence must name the same real company; two companies or none binds nothing. It applies to an unbound session or a device-default one, never over an explicit or other strong bind, and records `company_source: scheduled_task`. `hq-session.sh set company_slug` accepts `HQ_SESSION_REQUIRE_SOURCE=none`, which re-checks under the lock that the session still has no company. Ordinary first prompts still never bind an unbound session. Regression test: case 12 in `core/scripts/tests/prompt-company-first-message-bind.test.sh`.
- Changed (/conduct runner default): `conduct.runner` in `core/settings/orchestrator.yaml` now ships `subagent`. A lane is a standing role worker in every mode; under `subagent` it runs on a resumable Agent subagent or a conduct child session and no runner record is written. `runner` is the advanced mode, served by `/conduct-runners`. The old values `mixed` and `lane` are read as `runner` for one release, with one warning line. The new `core/scripts/conduct-runner-resolve.sh` prints the resolved runner from the `--runner` flag, the `conduct_runner` session pin, `personal/settings/orchestrator.yaml`, `core/settings/orchestrator.yaml`, then `subagent`. `core/scripts/conduct-standing.sh` accepts `runner` and falls back to `subagent`. To keep the old behaviour, set `conduct.runner: runner` in `personal/settings/orchestrator.yaml`. Tests: `core/scripts/tests/conduct-runner-default.test.sh`, `core/scripts/tests/conduct-standing.test.sh`.
- Changed (/conduct dispatch split): `.claude/skills/conduct/dispatch.md` is split in three. `.claude/skills/_shared/conduct-dispatch-core.md` holds the parts both modes use (runner resolution, engine roster, choosing the worker, the brief and envelope contract, reading the outcome, and the status rows). `.claude/skills/conduct/dispatch.md` now covers the default path only: standing lanes on resumable subagents or child sessions, one-off subagents, and linked sessions; the only `hq lanes` command it names is `hq lanes link`. Everything about runners (`hq lanes create`, pool slots, admission, signed-out account cards, sending to a running lane, role lanes, the round watcher) moved to `.claude/skills/conduct-runners/dispatch.md`. Every heading of the old file is in exactly one of the three. References in `_shared/lane-dispatch-protocol.md`, `_shared/pool-lane-protocol.md` and `overnight/SKILL.md` now point at the runners file. Tests: `core/scripts/tests/conduct-dispatch-headings.test.sh` (new), `core/scripts/tests/conduct-dispatch-split.test.sh`.
- Changed (/conduct default mode): `.claude/skills/conduct/SKILL.md` now describes default mode only. A lane is a standing worker with a role (an HQ worker, a `--workers` role, or `generic`) backed by a named, resumable Agent subagent or a conduct child desktop session, recorded as a `lane` object in the session's `runs.json`. Tasks route inline, to a lane, to a one-off subagent, or to a child session. `allowed-tools` keeps only `Bash(hq lanes link:*)` from the lanes CLI. `/conduct --runner runner` (and `lane` or `mixed`, read as `runner` for one release) and `conduct.runner: runner` in `personal/settings/orchestrator.yaml` hand the session to `/conduct-runners`, the advanced mode for detached runners. The always-on block in `.claude/skills/conduct/conductor-core.md` and its routing table use the same four routes. `/conduct off`, `tell`, and `adopt` are unchanged.
- Added (/conduct-runners): `.claude/skills/conduct-runners/SKILL.md` is the advanced mode of `/conduct`, where a lane runs on a runner (a detached `hq lanes` process with admission, keep-alive, Outpost placement, and non-Claude engines). It holds the standing worker lanes (`hq lanes create`, `hq lanes keep-alive`, `conduct-standing.sh`), role lanes from `lanes-workers.sh`, signed-out account cards, and the admission fallback to a subagent. Background subagents in this mode register with `hq lanes create --runner subagent` and report through `hq lanes progress`, so `hq lanes list` shows all of the session's work. A session reaches it by name, with `/conduct --runner runner`, or when `conduct.runner` resolves to `runner`. `.claude/skills/conduct-runners/conductor-core.md` carries a second always-on block for that setting. The status row template moved to `.claude/skills/conduct-runners/lane-rows.html`. Reports over a conduct link use the same shape in both modes.
- Fixed (security, company isolation, desk follow-up to feedback_0a9cbd6a and #1862's review minors 1 and 2): `mandatory-scope-authorizer.sh` checks a copied company skill mirror in Bash on the lexical form of the path as well as the spelled one, so an empty, `.` or `<dir>/..` segment before a quoted or escaped mirror name no longer hides it: `cat .claude/skills//otherco\:x/SKILL.md`, `.claude/skills/./otherco"":x`, `.claude/skills/signals/../otherco\:x`, and the same with `cd` and `cp -R`, are refused. A literal brace after a `skills/` segment, such as an `xargs -I{}` placeholder (`xargs -I{} cat .claude/skills/otherco{}`) or a python f-string template, is refused because the folder it names is filled in at run time, the same way a brace in a `companies/` path already was. A `${name}` expansion is left to the variable checks, and a `}` after the last segment of a JSON object (`jq '{path: ".claude/skills/x"}'`) is read as punctuation, so those core-skill commands are not refused. The Skill rule now reads a company skill's frontmatter `name` the way YAML does: tags (`!!str`, `!x`, `!<uri>`) and anchors (`&a`) are dropped, an alias (`*a`) takes its anchored value, double-quoted escapes (`\x61`, `é`, an escaped line break) are decoded, quoted, plain and block scalars continued on more-indented lines are joined, and a mapping indented as a whole is read. A name it cannot decode (a flow collection, an unknown alias or escape, a reserved indicator, an unclosed quote) refuses every Skill call while that company is out of scope, and the refusal names the skill to fix. A quoted block indicator (`name: "|"` with an indented next line) still adds that line, as before. A name longer than 1024 bytes is undecodable, so a very large frontmatter name can no longer make the name-set build time out. Recorded names and the requested name are compared in one canonical spelling (ASCII lower case, white space runs as one space, non-ASCII and control byte runs as `?`, edge characters outside `[a-z0-9._:-]` trimmed), so a case or tab variant of a company skill name is refused too. A requested name is canonicalised one line at a time with its line breaks kept, and each line is looked up on its own, as #1862 does, so `x` + line break + `anatomy` is still refused. The name-set cache moves to `workspace/.scope-skill-names/v3` with a `v3.stamp` that records the cache file's inode, change time and size; a cache rewritten outside the guard no longer matches it and is rebuilt. Write, Edit, MultiEdit and NotebookEdit into `workspace/.scope-skill-names/`, and Bash commands that name the folder (in any case, after quote removal, or through a dot glob or brace), are refused; reads included, and the refusal says to read the cache with the Read tool. Regression cases: the frontmatter, canonical-name, long-name, name-set cache and path-spelling sections of `core/scripts/tests/scope-authorizer-symlink-dirs.test.sh`.
- Fixed (Work Mesh on Windows): `session_auto_bind_run_with_timeout` (core/scripts/lib/session-auto-bind.sh) could not start hq on Windows, because node `spawn()` without a shell gets ENOENT for the npm `hq` sh shim and EINVAL for `hq.cmd`. The SessionStart preflight and the detached reconcile therefore never reached hq, and observations were discarded unread. On Windows the wrapper now finds the launcher on PATH (or at the given path), reads the JS entry that the npm or pnpm `hq.cmd` (or the sh shim) names, and runs it with the same node. A `.cmd` that names no entry goes through the PowerShell adapter from `windows-cmd-spawn.mjs`, and a shebang script runs through bash. Arguments stay an argv array. Timeouts stop the child directly, since Windows has no process groups. macOS and Linux are unchanged. Regression test: `core/scripts/tests/session-auto-bind-windows-spawn.test.sh`.
- Fixed (policy gate, feedback_ac1806a1): a one-to-one `hq dm` is no longer held to the work-broadcast contract. A prompt such as "share the launch work-broadcast page" requires the `work-broadcast` skill, and `policy-enforcement-gate.sh` then applied that receipt, the 4-line limit and the "not mechanically inspectable" block to every outbound action, including `hq dm agent@example.com "..."`. A send whose only deliveries are `hq [cowork] dm [send] <one email | prs_ | agt_ uid> ...` is now exempt from a work-broadcast requirement that the prompt set. A matched policy that declares `required-skill: work-broadcast` still applies to such a DM; the gate keeps policy-declared skills apart (`policySkills` in the session state) and the refusal says a matched policy declared it. Channels (`#name`, bare name, `--channel`, `--thread`), groups (comma lists), several DMs in one command, non-literal recipients, unknown options, any Slack host, webhook or broadcast endpoint anywhere in the command (such as a `curl` to `hooks.slack.com` before the DM), substitutions, shell wrappers, and any segment whose command word holds a quote, backslash, `$`, glob or brace character (such as `h\q` or `$H`) stay gated as broadcasts. The DM's literal body (a quoted argument, `--details`/`--prompt`, or `"$VAR"` bound by a literal assignment earlier in the same command) still goes through every deterministic delivery gate, and an opaque body still fails closed there. `--attach`, a second positional message word and an unquoted `#` comment make the body opaque, so an unread file or words that are never sent cannot pass a forbid or require pattern. Refusals and the prompt-time notice now name what set each requirement, for example `work-broadcast (prompt words "work-broadcast")` or `(required by a matched policy)`. Regression tests: `core/scripts/tests/policy-enforcement-gate.test.sh`.
- Fixed (security, credential guard): five git command shapes printed a tracked credential file while `block-credential-file-read.sh` allowed them. (1) The guard's own git listings printed a name with a non-ASCII byte, `"`, `\` or a control character in quotes with octal escapes, so a tracked `<e-acute>/.npmrc` read as `.npmrc"` and `git log -p -- <e-acute>`, `git archive HEAD <e-acute>`, `git grep ... HEAD -- <e-acute>` and `git show <rev> -- <e-acute>` passed; every listing now runs with `-z`. (2) and (4) Alias text was split on whitespace from its first line only, so `alias.x = "log" -p`, `lo\g -p`, `'show' <rev>` and a value holding a newline (`log<LF>-p`, also as `-c alias.x=$'log\n-p'`) passed; the text is now split the way git splits it (quotes and backslashes removed; space, tab, newline and carriage return separate words), and each `-c` value is kept whole. (3) `<rev>^@`, `<rev>^!` and `<rev>^-<n>` failed `rev-parse --verify` and were taken as paths, so `git show HEAD~1^!` and `git log -p HEAD^@` passed; a word git accepts as a revision is now listed as one. (5) The guard's command tokenizer stores a tab inside a word as a space and a newline as a control byte, so `git log -p -- 't<TAB>ab'` was listed as `t ab` and passed; a git path word with a stored newline, or with a space when the command holds a tab or `$'...'` quoting, now counts as every file. Two shapes found in review are closed too: an unquoted glob in a git path word (`git log -p -- s?b`, `s[[:alpha:]]b`) is listed both as written (git reads it as a pathspec when the shell leaves it unexpanded) and as every name it matches in the shell's directory and the call's directory, dot files and case variants included (`**`, a `(` qualifier, a leading `~`, pathspec magic such as `:(literal)`, or a glob that matches nothing (nullglob would leave git no pathspec) count as every file; a brace expansion the guard does not finish blocks; before `--`, a glob word that could expand to an option (`?p`, `-[p]`, `*patch`; not `--grep=fix*`) blocks, and one matching a name git reads as a revision counts as every commit; a `:` in a glob path word is part of the name except in a `git show <rev>:<path>` object, and an unquoted glob object word of `git show` or `git cat-file` before `--` that the tree proof does not pass (`HEAD:?npmrc`, `HEAD?.npmrc`, `H*`) now blocks, since the shell can match it to a file named `HEAD:.npmrc`); a brace word in a git reader is expanded into its words (`git log {-p,--stat}`); a brace or glob word among git's options or as the subcommand (`git {log,-p}`, `git -c {alias.x=log\ -p,x}`, `git l[o]g -p`) blocks, as does `git -C ~+` or `~-` patch output; and a `-c alias.NAME=VALUE` value the shell computes (`$'log\x20-p'`, `$X`, `$(...)`, backticks) blocks as an alias the guard cannot read. Block messages and exit codes are unchanged. Regression tests: section [26] of `core/scripts/tests/credential-read-guard.test.sh`, under `LC_ALL=C` and `en_US.UTF-8`. The native guard in hq-cli must apply the same changes.
- Fixed (security, credential guard): a credential path spelled with a letter that a case-insensitive volume folds to ASCII passed `block-credential-file-read.sh`. On APFS, `cat ~/.aw<U+017F>/credentials` (long s) opens `~/.aws/credentials`, and bash's `nocasematch` does not fold U+017F in any locale (nor U+212A, the Kelvin sign, under `LC_ALL=C`). When a payload holds a non-ASCII character or a `\u` escape, the guard now also checks a folded copy: in every string value, U+00DF and U+1E9E become `ss`, U+017F `s`, U+212A `k`, U+0130 and U+0131 `i`, the ligatures U+FB00 to U+FB06 `ff`, `fi`, `fl`, `ffi`, `ffl`, `st`, `st`, and fullwidth letters, digits, `.`, `_` and `-` their ASCII forms. Other fullwidth punctuation is not folded, since a folded `#` or `"` would hide the rest of the command in the folded copy. The call is blocked if the folded copy or the payload as sent blocks; block messages and exit codes are unchanged. Regression tests: section [25] of `core/scripts/tests/credential-read-guard.test.sh`, under `LC_ALL=C` and `en_US.UTF-8`. The native guard in hq-cli must apply the same fold table.
- Fixed (scope guard under macOS /bin/bash 3.2, feedback_f5437b14 and feedback_346a71a9): `mandatory-scope-authorizer` no longer times out at the 25 s hook cap on long payloads. Three spots used bash 3.2's global substitution, whose cost grows close to length x length: the case fold ran `${text//"$HQ_ROOT"/}` and `${text//companies/}` over the whole payload before any check (40 KB heredocs, and long Edit or Write content on company files such as a company README), the single-quote test ran `${prefix//[!\'\"]/}` over the whole command before every candidate path (2 to 6 KB python heredocs), and the tar option check stripped quotes from the whole command once per simple command. The fold now walks from one occurrence to the next (`scope_literal_replace_all`), the single-quote test resumes from the quote state of the previous, shorter prefix and uses one `tr` for long text, and the tar check strips quotes once per distinct command. Each helper returns what the code it replaces returned, so allow and block decisions are unchanged. Under a UTF-8 locale (a terminal session with `LANG=en_US.UTF-8` and no Homebrew bash), bash 3.2 decoded the whole payload again for every expansion in the fold, so a 54 KB data heredoc was blocked at the cap. The fold now runs in the C locale, and on text of 4 KB or more three `grep` scans first prove it would change nothing, which skips the walk: the authorizer checks that heredoc in under a second in both locales under bash 3.2 and bash 5. Running in the C locale also makes the fold give the same result in every shell and locale: bash 3.2 under UTF-8 reads `[a-z]` by collation (it takes in A-Y), so the fold built `[I]` for `I` and left a case variant such as `Companies/Indigo` unfolded there. The guard then refused the bound company's own case-variant path in that one setup; it is now allowed, as it already was in the C locale and under bash 5. Case variants of another company stay refused. Regression test: `core/scripts/tests/mandatory-scope-authorizer-bash32-payload.test.sh` (Linux and stock macOS Bash legs in `pr-checks.yml`).
- Fixed (Board project ids, feedback_2b8e4bc8): `/prd`, `/brainstorm` and `/newcompany` now get a new Board id from `core/scripts/board-project-id.sh next <company>`, which returns the highest existing `<prefix>-proj-<NNN>` number + 1. Before, `/prd` only said "the next id", and taking the last array entry + 1 handed out an id that already existed when entries were not in id order. After writing `board.json` the skills run `board-project-id.sh check <company>`, which exits 1 and names every duplicate project id and every entry with an empty title, and they fix their own entry before registering. The script never writes the board. `/idea` ships in the Codex pack, where `core/scripts/` is not available, so it applies the same rule with inline `jq` (highest number for the board's prefix + 1) and runs an inline duplicate-id check after writing; it names no `core/` path, so the pack keeps it. `next` with no `--prefix` on a board that has no `<prefix>-proj-<NNN>` ids now says to pass `--prefix` instead of reporting a read error. Regression test: `core/scripts/tests/board-project-id.test.sh`.
- Docs (Windows install paths, feedback_ac28e664): the Quick Start in `README.md` and `core/docs/hq/README.md` now has a Windows line. It says to install with the HQ desktop app or `npx create-hq`, which set up the five linked paths (`AGENTS.md`, `.agents/skills`, `.codex/claude`, `.codex/output-style.md`, `companies/_template/.obsidian`) without symlink rights. It also says the raw release tarball extracted with `tar.exe` and a `git clone` without symlink support are not supported Windows install paths on their own, and that `hq rescue --hq-root <absolute path>` repairs the links after either one. The release tarball itself is unchanged.
- Fixed (security, shell lexer, follow-up to #1877): `hq_shell_simple_commands` in `core/scripts/hook-lib.sh` now reads two more shapes the way Bash does, so a write into a protected folder that Bash runs is no longer hidden from block-core-writes-bash and the other guards that use the lexer. (1) A command substitution inside double quotes, written with `$(` or a backtick, is read as commands; before, the quoted text was one word and the command in it was never checked. (2) A backtick at the start of a word no longer hides the command name; before, the backtick stayed glued to it, so the command was not recognised. An escaped backtick inside backticks opens one more level, as in Bash. The lexer reads each such substitution as its own commands and prints them as extra records; the outer record keeps the substitution text in its word, as before, so a target built from a substitution still names the protected folder. In `$(`, the `)` after a case pattern does not end the substitution, and a `)` in heredoc body text ends nothing. A `cd`, `pushd` or `popd` inside one of these substitutions is not printed: it changes the directory only inside the substitution, and guards read records as one flat list, so they would apply it to the commands after it. The command name is found the way block-core-writes-bash finds it, so `env X=y -i cd /tmp` inside a substitution is a cd too. The body of a lone `cat <<'EOF'` that is the whole double-quoted value of `gh pr|issue create|comment|edit|review --body/-b/--title/-t` or `git ... commit|tag -m/--message` is message text and its lines are not printed, so a PR body or commit message that quotes a protected-path write is not blocked; Bash 3.2 ends such a substitution at an unmatched `)`, so from the first body line with an unmatched `)`, a quote, a backtick, a backslash or a `#` before a parenthesis, the lines are printed again. Any other quoted heredoc body in a substitution (under `bash -c`, `eval`, a pipe to a shell) is still printed. The body is printed too when the same command defines a function (`name()` or `function`), sets an `alias`, changes `PATH`, or runs `hash` or `enable`, because then `cat`, `gh` or `git` may not be the real command (for example `cat() { sh; }; gh pr comment 1 --body "$(cat <<'EOF' ...`). Input that ends inside one of these substitutions also gets the flat reading (as commands with `<<` do since #1877), so a quote after an unclosed opener cannot hide a later write. A `#` read as a comment inside a substitution gets the flat reading too: after an operator with no blank (`x;#`, `x&#`, `x|#`), Bash 5 reads a comment but /bin/bash 3.2 ends the substitution at the next `)` and runs what follows. Records in the default, raw and nl modes still line up. Not covered here: a relative write after a `cd` inside the same substitution, an unquoted `$(...)` used as part of a path, and block-core-writes-bash treating any `cd` in the command (in a subshell, an unquoted substitution, or after the write) as moving every relative path; the last is in a guard file under the legacy-guard freeze. Regression test: `core/scripts/tests/hook-lib-lexer-substitutions.test.sh` (its own CI step, outside the guard parity harness).
- Fixed (/checkpoint, feedback_ffd5a21d): `/checkpoint` no longer upgrades another session's auto-checkpoint. `core/scripts/checkpoint-recent-auto.sh` takes the caller's session id (third argument or `HQ_CHECKPOINT_SESSION_ID`) and returns only a recent auto-checkpoint whose `session_id` matches; with no match it prints nothing and `/checkpoint` writes a new thread. The checkpoint skill passes the session id, and `.claude/hooks/auto-checkpoint-trigger.sh` now tells the model to write `session_id` into each auto-checkpoint, taken from the same source the skill uses (`CLAUDE_CODE_SESSION_ID`, `CLAUDE_SESSION_ID`, `HQ_SESSION_ID`, `CODEX_SESSION_ID`, then the hook payload). Regression tests: `core/scripts/tests/checkpoint-recent-auto.test.sh`, `core/scripts/tests/checkpoint-journal-noise.test.sh`.
- Fixed (Outpost scheduled jobs, feedback_65ee9e51): a scheduled job's syncs are now marked unattended. `core/scripts/hq-job-run.sh` exports `HQ_SYNC_UNATTENDED=1` before it runs the job, the remote (tmux) launcher exports it too because a running tmux server does not pass the runner's environment to the pane, and the job units `core/scripts/outpost-jobs-reconcile.sh` writes carry `Environment=HQ_SYNC_UNATTENDED=1`, matching the hq-cli native reconcile. With an hq-cloud that has the unattended delete hold, a job that removes another member's file locally no longer deletes it from the shared company vault; the sync keeps it there and restores it.
- Fixed (hq-session and /startwork orient outside the HQ root, feedback_8393e55e): `core/scripts/hq-session.sh` forwards to the installed hq CLI, which finds the HQ root by walking up from the current directory, so running it from outside the tree (for example from the home directory) failed with "Could not find your HQ installation" and `startwork-context.sh orient` then exited 4 with only "bind failed". `hq-session.sh` now passes the root it lives in as `HQ_ROOT` when neither `HQ_ROOT` nor `CLAUDE_PROJECT_DIR` is set, `orient` passes its root to the binder, and the exit 4 message now names the root and shows the last lines of the binder's error. Behaviour from the root is unchanged. Regression test: `core/scripts/tests/hq-session-outside-root.test.sh` (run by `hq-session.test.sh`).
- Fixed (security, credential guard): more git readers that printed a tracked credential file are refused. `git cat-file --batch` and `--batch-command` (and any abbreviation git accepts, such as `--batch-co`, or a variable holding one) read object names from stdin (a here-string, heredoc, pipe or `<` file) or from the whole object store, so they are always refused; `--batch-check`, which prints only names, types and sizes, still passes. `git cat-file` with a computed `<ref>:<path>` is refused (#1810), and the `:/` commit-search block from #1810 for `git show`, `cat-file`, `log` and `grep` also covers an alias that resolves to one of them and the words the alias supplies. A git alias (`-c alias.NAME=...`, or one in git config, including one that starts with git options) is resolved and checked as the command it expands to; a shell alias that only runs git (`!git`, `!/usr/bin/git show`) is checked as git with its operands, and any other shell alias body is checked as a script and refused when it passes operands to git; an alias the same command line defines (`git config alias.NAME`, `GIT_CONFIG_KEY_n`, `--config-env`), or an unknown subcommand run with other config the guard cannot read (`-c include.path=...`, `GIT_CONFIG_GLOBAL`), is refused. `git show` or `git cat-file` of an object name that is a variable in a command that reads input (`while read -r ref; do git show "$ref"; done < list`, a bare `read` and `$REPLY`, `mapfile`) is refused, which also refuses commit-id loops such as `git log --format=%H | while read h; do git show "$h"; done`, as the `for h in $(git log ...)` form already was. `git archive` (a tree-ish after `--` included), `git grep` on a revision, `git log -L <range>:<path>`, and the patch output of `git log`, `show`, `diff` and `whatchanged` with a pathspec (pathspec magic such as `:(glob)` and `:/` included; whole commits with `--full-diff`) are refused when the files they print include a credential file: the revision's tree for archive and grep, the history for log, the named commits for show, and the changed files for diff. A repository the guard cannot list (`--git-dir`, `GIT_DIR`, `git archive --remote`) is refused for these shapes. Patch output with no pathspec, or with a computed one, covers every file: `git log -p`, `git show HEAD` and `git diff <tree> HEAD` are refused when the history or commits they print hold a credential file, and pass in a repository that tracks none; `git show "$1"`, a variable revision, is refused in any repository (#1810). `git format-patch`, `git diff-tree -p` (`--stdin` counts as any commit), `git stash show -p`, `git bundle create -`, `git difftool`, `git diff-index -p`, `git diff-files -p` and `git fast-export` are checked the same way, and `git reflog -p` and `git log -g -p` count as any commit, since the reflog reaches commits the history no longer holds. When xargs, `find -exec` or GNU parallel runs one of these readers, the command it runs is checked as written, with the fed input counting as every path (for `find`, its starting paths), so `git ls-files | xargs git log -p --` and `find cfg -exec git log -p -- {} +` are refused in a repository that tracks a credential file. `git stash show -p` with no stash passes. The same readers over paths with no credential file still pass (`git archive HEAD src`, `git grep foo HEAD -- src`, `git log -p -- src`, a loop of `git log -p` over each file of a clean repository), as does `git grep` of the work tree. Regression tests: section [17] of `core/scripts/tests/credential-read-guard.test.sh`.
- Fixed (HQ Fleet scheduled jobs, feedback_4434ac86): `core/scripts/lib/session-id.sh` now reads `HQ_FLEET_SESSION_ID`, the only session variable the HQ Fleet runtime (v2.67) exports to scheduled jobs. Before, `hq-session.sh set company_slug` found no session id and failed, so every scheduled job failed to bind a company. The fleet id ranks after `HQ_SESSION_ID` and the Claude, Codex and Grok variables (the hook payload id wins when a job runs an agent) and before the `.current` fallback, with the same charset check and whitespace trim.
- Fixed (policy text, feedback_9e4e66b1): `core/policies/model-context-window.md` no longer states a 200K default context window. The default window differs by model, so the policy now says to check your model's context window rather than naming a number. The policy rule (plain `opus` alias default, `opus[1m]` opt-in per command) and `settings.json` are unchanged.
- Fixed (hqd hook shim, feedback_746662e0 family, e.g. feedback_56d1ce29): `core/scripts/hqd-hook-shim.sh` gave hqd 500 ms to answer with no retry, so a busy daemon (CLI update, sync) made it print "HQ daemon unreachable: run hq daemon status" and hard-block PreToolUse calls that touch `companies/` paths, while `hq daemon status` (a PID check) reported all fine. The default budget is now 3000 ms per attempt (`HQ_HQD_SHIM_TIMEOUT_MS` still overrides it), the shim retries once after a 150 ms backoff (`HQ_HQD_SHIM_RETRY_BACKOFF_MS`) on a timeout or failed connect, and the stderr line now names the cause: "timed out after N ms (daemon busy)" points to `~/.hq/daemon/logs/daemon.log` and a retry, "could not connect (daemon not running)" points to `hq daemon status`, and a closed connection or unreadable reply has its own line. A `companies/` write still fails closed (exit 2) when the daemon cannot answer. Worst-case added latency is 2 x 3000 + 150 ms = 6.15 s, inside the 300 s PreToolUse hook budget; SessionEnd (3 s hook budget) keeps one attempt capped at 1000 ms. Scripts that match the old unreachable line exactly must accept the new wording (the no-Perl line is unchanged). Regression tests: `core/scripts/hqd-hook-shim.test.sh` (daemon replying after 1 s is allowed, retry after a timeout, no-socket still fails closed).
- Fixed (/conduct subagents, feedback_01e64023): a subagent refused to write `report.md` because the Agent tool's built-in subagent instructions say not to write report or summary .md files, so the report came back only in the closing reply. No hook was refusing the path (`workspace/orchestrator/conduct-subagents/...` is open to an unbound subagent). The dispatch prompt in `.claude/skills/conduct/dispatch.md` now states that the conductor requires `report.md` and that this overrides the default, limited to the named report path. Regression test: `core/scripts/tests/conduct-subagent-handback-sidecar.test.sh` (section 6). Not changed: the `required option --project` error in the same report comes from the installed hq CLI, not `conduct-standing.sh`, which already treats `--project` as optional.
- Fixed (hook latency on macOS, feedback_25b10339, feedback_33222c70): on Bash 3.2, the system Bash on macOS that desktop hosts usually run hooks with, there is no `EPOCHREALTIME` or `EPOCHSECONDS` and BSD `date` cannot print milliseconds. Every master-hook clock read started a `date +%s%3N` that could never succeed and then a `perl`, and every debug phase boundary started a `date +%s`: about ten processes per dispatched child, and roughly half of all processes an event started (333 of 545 on SessionStart, 195 of 372 on a Bash PreToolUse, measured). On a Mac where each process start is slow, that cost scaled into minutes per prompt and per tool call. `hook-timeout-probe.sh` now chooses the millisecond clock once per dispatch (`hook_timeout_clock_init`) and reads epoch seconds without a process (`hook_timeout_epoch_seconds`, one wall-clock reading plus `SECONDS`); master-hook reuses each child's start time for its active-child record. Clock processes drop to two per child; master-hook's own processes drop from 333 to 110 on SessionStart and from 195 to 66 on a Bash PreToolUse, and wall time on a healthy Mac drops by 20 to 35 percent. Shells with `EPOCHREALTIME` are unchanged. Regression test: `core/scripts/tests/master-hook-legacy-clock-process-budget.test.sh` (Linux and macOS `/bin/bash` 3.2 in CI).
- Fixed (security, credential guard, follow-up to #1767): three shapes passed. (1) A git or npm-family operand with `://` kept the old URL exemption, so `git diff --no-index /dev/null a://../i#d_rsa` (zsh, a folder `a:`) read the key. An operand now counts as a URL only with a host, no `..` segment and no `^` or `#` glob mark. (2) zsh `$~name`, `${~name}`, `setopt globsubst` (any case, with underscores, or `set -o`) and `emulate` make zsh glob a variable's value, so a quoted `p='i#d_rsa'; cat $~p` read the key. Such a command now blocks when it contains a `^` or `#` anywhere. (3) git runs configuration values as commands: `git -c alias.x='!cat <file>' x` read under bash and zsh. Values of alias keys, pager, editor, sshCommand, textconv, credential helper, filter and similar keys given with `-c`, `GIT_CONFIG_VALUE_<n>`, `GIT_CONFIG_PARAMETERS` or `git config` are now analysed as commands (with the arguments after the subcommand), a non-`!` alias also as a git command line, and `--config-env` for those keys blocks. Review follow-ups: glob_subst counts in any spelling (case, underscores, quotes and backslashes removed) and whenever `setopt`, `unsetopt`, `emulate` or `options[` appears or a `set`/`zsh -o` option name is quoted or computed; a `://` operand counts as a URL only with a known scheme (http, https, ssh, git, ftp, ws and the git+ forms), no `.` or `..` segment, and no folder named like the scheme in the cwd; any `GIT_CONFIG_PARAMETERS` or `GIT_CONFIG_COUNT/KEY/VALUE` variable blocks a git command, and `GIT_EXTERNAL_DIFF`, `GIT_PAGER`, `GIT_EDITOR`, `GIT_SSH_COMMAND` and similar values (before git or exported earlier) are analysed as commands; any config key containing `command` names a command; the git `ext::` transport (an `ext::` URL, `protocol.ext.allow`, `protocol.allow`, or `GIT_ALLOW_PROTOCOL` with ext or a computed value) blocks, as does a git `-c` key that holds a `$` or backtick (these checks read the command with quotes and backslashes removed), since an `insteadOf` key can supply the URL. Second review: a git option before the subcommand that the guard does not know blocks (`--attr-source <tree>` and the other value options are skipped with their value, so a `-c` after them is still seen); the arguments appended to an alias keep their quoting, so `git -c alias.x='!sh -c' x '<script>'` analyses the script as one word; a `://` operand stays a URL only in a single simple command with no `-C`, `--git-dir`, `--work-tree` or `--prefix`, so a scheme folder made earlier in the line or found in another directory cannot turn it into a path; the command that `xargs`, `find -exec` or `parallel` runs is analysed as a command line; and git configuration keys are matched without case on the fast path too (`core.gitproxy`, `http.proxy`). Regression cases and controls: section [23] of `core/scripts/tests/credential-read-guard.test.sh`. The hq-cli Rust port moves its pin with this guard.
- The required HQ CLI version is now `5.345.193` or newer (`requiresHqCli: ">=5.345.193"`). Company Outpost jobs (#1774) sign the job session in through a delegated machine session file, and only an hq built on hq-cloud 6.18.108 or newer reads `HQ_MACHINE_SESSION_FILE`; an older hq ignores it and the job runs signed out. Update hq-cli with `npm i -g @indigoai-us/hq-cli@latest`. Regression check: `core/scripts/tests/cli-hosted-pinned-cli.test.sh`.
- Changed (hook timing journal, #1775): rows in `workspace/.hook-timeout-journal/<session>.tsv` now have 7 tab-separated fields: script, event, elapsed ms, invocation id, exit code (`-` when unknown), timed_out flag (`0` or `1`) and the 1-minute load average (`-` when unavailable). `master-hook.sh` and the Codex and Grok adapters write the new fields. Fields 5-7 are additive: readers that use only fields 1-4 keep working, and `hook_timeout_sequence_json` accepts rows with 3 to 7 fields. A script of your own that parses the journal and requires exactly 4 fields must accept the extra 3.
- Fixed (advisory hook cap, follow-up to #1775): the cap's SIGTERM-to-SIGKILL grace no longer waits its full length after the hook has already exited. The perl runner in `core/scripts/lib/advisory-cap.sh` and the per-child perl runner in `master-hook.sh` now reap the hook inside the grace loop (without requiring POSIX.pm); before, the unreaped hook kept its process group alive on Linux, so every advisory hook that hit the cap cost the full grace (2 s by default). A hook that ignores SIGTERM is still killed when the grace runs out. The capped Codex path also runs the same permission repair as the uncapped launcher (Windows ACL reset when the file is unreadable, `chmod u+x` elsewhere), through the new shared `hq_hook_repair_path` in `core/scripts/hook-lib.sh`. Regression tests: `core/scripts/tests/advisory-hook-hard-cap.test.sh` cases 6 and 7.
- Fixed (parallel hook dispatch, follow-up to #1778; `HQ_HOOK_PARALLEL` stays off by default): a SIGKILL of `master-hook.sh` skips its cleanup traps and left `*.par.*` result files (hook stdout and stderr) in `workspace/.hook-timeout-completions`, or a `hq-par.*` temp dir. Result file names and temp dirs now carry the owning master-hook PID (`<invocation>.par.<pid>.<idx>.<ext>`, `hq-par.<pid>.*`). A later run removes a file only when its owner PID does not exist and the file is more than 60 minutes old, far longer than a master-hook run can live. The age bound keeps a live run's files safe from a run that cannot see its PID (another PID namespace on the same workspace, such as a container on a bind mount or WSL beside Git Bash, or a sandbox that denies `kill -0`); an EPERM answer also counts as alive. Result files are swept on every run, with the flag on or off; `hq-par.*` temp dirs on a parallel run that falls back to a temp dir. Files left by the earlier build, which have no PID in the name, are removed by age alone. Only these name forms, owned by the current user, are touched. Regression test: `core/scripts/tests/master-hook-parallel-signal-cleanup.test.sh`. Test fixtures: `hook-adapter-prefilter-watchdog.test.sh` and `hook-timeout-watchdog-attribution.test.sh` now seed the CLI version cache the watchdog reads and fail if the watchdog probes `hq --version`, so they no longer depend on the machine's CLI or on a 2 s probe finishing under load. `hook-adapter-prefilter-watchdog.test.sh` also resolves its temp dir with `pwd -P`: the adapters find HQ_ROOT that way, so on macOS the watchdog never matched the fixture's `/var/folders` trigger lines and the slow-hook case always failed.
- Deferred to the next release (#1742, #1760): the `/signals run` job skill, the daily-brief signals gate (`brief_gate.py`), and `core/settings/signals.yaml` / `signals-adapters.yaml` are reverted from v16.0.44. They need hq-cli 5.345.192, which is not on npm yet. They return once that CLI version is published and `core.yaml` raises the minimum CLI version. The #1760 docs change (local bot jobs run from `jobs.json`) is reverted with them.
- Fixed (security, credential guard, follow-up to #1762): four shapes passed. (1) `{ function f ( cat ~/.npmrc ); }; f`: the `(` after a function name opened the body only when `function` was the first word; it now does wherever `function` is in command position (after `{`, `then`, `!` and the other prefix keywords). (2) The zsh short for loop `for f (~/.npmrc) cat $f` (also `select`, two names, no blank before `(`) took the list as a glob group; the guard does not model this form and now fails closed on it. `for (( .. ))` is unchanged. (3) `^` and mid-word `#` words were checked only as read operands, so `echo id^x | xargs cat` and `for f in i#d_rsa; do cat $f; done` passed. A marked word now blocks in any simple command except git, npm-family tools (checked as wildcard patterns as before) and `[[ ]]`. `^` inside `$(( ))` with no nested substitution is arithmetic xor and is not marked. A for/select list word with a glob (`for f in ~/.n*`) is now checked as a read operand. (4) Any word containing `://` was exempt from the mark, so `cat a://../i#d_rsa` passed with a folder `a:`; the exemption now needs an http, https, ftp, ws or wss URL with a host, no `..`, given to curl, wget, xh, http or open. Unquoted `sed s/^x//` and `echo foo#bar` now block (zsh expands them as globs). Review follow-ups: zsh short `while`/`until`/`if [[ c ]] { body }` forms put the body after `]]` in the same simple command and it was never checked (`while [[ 1 ]] { cat ~/.npmrc; break }` passed, also on main); words after `]]` are now analysed as a command. A loop variable named `in` (`for in (~/.npmrc) cat $in`) no longer hides the short for form, and the URL tool check skips wrappers (`sudo curl`, `env curl`). The `[[ ]]` exemption for `^`/`#` words ends at `]]`, so `if [[ 1 ]] { echo id^x } | xargs cat` blocks. Regression cases and controls: section [22] of `core/scripts/tests/credential-read-guard.test.sh`. The hq-cli Rust port moves its pin with this guard.
- Changed: `/brainstorm` and `/prd` register the project in Work Mesh at the start, right after the Board entry is written (brainstorm Step 1.5, prd Step 3.7), instead of after the PRD is complete. Registration is always-on for cloud-backed companies: the `workmesh.offer-project-create-on-brainstorm` flag, its reader (`.claude/hooks/work-mesh-project-registration-offer-flag.cjs`), the "Create the Work Mesh project now / Not now" prompt and the `--accept` / `--defer` states are removed. `work-mesh-project-registration-offer.sh --check` now prints `register`, `registered`, `local` or `missing`; `register-project.sh --board <co> <board-id>` registers an entry that has no prd.json yet (`--brainstorm` stays as an alias). The Board entry starts as `exploring` (brainstorm) or `prd_in_progress` (prd); the PRD finalize Step 5.7 syncs the stories onto the already-registered project. Regression test: `core/scripts/tests/work-mesh-project-registration-offer.test.sh`. A company with no recorded uid (`.company-uid` or manifest `cloud_uid`) can still register with `HQ_COMPANY_UID` when it is the active company (`HQ_COMPANY_SLUG` or the session's bound company) and no other company records that uid; a uid that belongs to another company is refused.
- Fixed (vault write hook, feedback_e9ee6aa4): a read-only `python3 -c` / `curl | python3 -c` line that contains `;` and an HTML/regex fragment such as `<style.*?</style>` is no longer treated as a write to a vault path. Segment splitting on `;|&` is not quote-aware, so the later fragment's `>` was read as a redirect onto `,` or `))`. The segment splitter now records whether each segment starts inside a quote opened as a `-c`/`-e` argument on the same line and still open to the segment's end (quote state carries across lines as in bash, only a quote opened on the current line counts, never in a multi-line command or one with `<<`, `$(`, a backtick or `${`, tracking stops at `#` comments and reads `$'...'` with escapes); only in such a segment is a token with no letter or digit, or with a `<`, skipped as code text. Segments that start outside quotes are checked as before, so comma, glob and `notes(1).md` style names in a denied vault folder still block, as does `echo x > note.md` inside a read-only company folder. Regression tests: `core/scripts/tests/enforce-vault-write-access.test.sh`.
- Fixed (security, credential guard, follow-up to #1759): four shapes passed. (1) `function f ( cat ~/.npmrc ); f`: the `(` after the function name was taken as a zsh glob group, so the body was never checked; a `(` right after `function NAME` now opens the body. (2) The keyword exception for a word-start `(` applied after any word, so `cat in (.n)pmrc` or `cat ! (.n)pmrc` passed; keywords now count only in command position, plus `in` of case/for/select, test operators and `[[ ]]`. (3) `^` and a mid-word `#` counted only after `.`, `~` or `_`, so `cat i#d_rsa`, `cat id^x`, `cat ^x`, `cat prod^x` and `cat ^(x|y)` passed; any unquoted `^` or mid-word `#` now marks the word, and a read operand with the mark blocks unless the command is git or an npm-family tool (revisions such as `HEAD^`, ranges such as `pkg@^1`). URLs and a `^` right after `@` are not marked. For git and npm-family commands a marked operand is checked as the wildcard pattern zsh can expand it to (`x^y` as `x*`, `x#y` as `*y`), so `git diff --no-index /dev/null .n^xpmrc` blocks while `HEAD^` passes. A variable the command does not assign is a wildcard in that pattern, so `"$p"^x` fails closed; `git log "$sha"^` now blocks unless sha is assigned in the same command. `time -p -- (...)` is a subshell too. The same check covers any git or npm-family operand where an unassigned expansion sits next to a glob character (`${p}*`, `${p:-i}#d_rsa`). A `#` right after `}`, `)` or `]` turns the whole path segment before it into a wildcard. A keyword also counts after other prefix keywords, so `if ! (cat ~/.npmrc)` and `time -p (...)` are checked as subshells. `cat notes/v1^2.txt` now blocks. (4) The zsh numeric range `<N-M>` (`cat id_ed<->`) is a glob part. Regression cases, including checks that zsh and bash really expand or run each shape: section [21] of `core/scripts/tests/credential-read-guard.test.sh`. The hq-cli Rust port moves its pin with this guard.
- Fixed (security, credential guard, follow-up to #1758): zsh glob forms on an absolute home path (`cat /Users/me/.n(p)mrc`, `.np^x`, `.npmr#c`) or relative to a cwd in HOME (`cat .n(p)mrc`, `cat .a(w)s/c(r)edentials`) were allowed by the fast path, which did not run the zsh-glob check the full check runs; zsh expands them to the real files. The check is now one function (`cg_zglob`) used by both paths, and each quoted span counts as one placeholder character, so `$'.n'(p)mrc` and `".n"(p)mrc` count as well. A group at the start of a word in argument or redirect position (`cat (.n|x)pmrc`, `cat < (.n)pmrc`) is a zsh glob as well; a `(` after a keyword or test operator still opens a subshell or grouping. The same holds after a redirect (`cat 2>/dev/null (.n|x)pmrc`) and after empty quotes (`cat ''(.n)pmrc`). `^` and a mid-word `#` count only after a `.`, `~` or `_` outside a `..` range, not in a URL and not right after `@`, so `git diff HEAD^`, `git log origin/main^..HEAD`, `--tag v1#2`, `npm i ./pkg@^1.2.3` and URL fragments pass. Regression cases: section [20] of `core/scripts/tests/credential-read-guard.test.sh`. The hq-cli Rust port moves its pin with this guard.
- Fixed (security, credential guard, follow-up to #1753): `block-credential-file-read.sh` closes four more read paths. (1) The cygpath allowance from #1752 now gets the same trust rules as the metadata commands: after an alias, `eval` or `source`, a PATH change, or with a cygpath named by a path (`./cygpath`), each operand must not name a credential (`alias cygpath=cat; cygpath -- ~/.npmrc` blocks); an operand that is only an unknown value, as in the setup skill's `cygpath -u -- "$LOCALAPPDATA"` line, still passes. (2) `eval`, `source` and `.` turn off trust in command names, so an alias defined inside eval (`eval 'alias ls=cat'; ls ~/.npmrc`) blocks. (3) zsh glob forms are an unknown part of the word: a group inside a word with a path character (`cat ~/.(npmrc|x)`), `^` (`~/.npm^x`), `#` inside a word (`~/.npmr#c`), and `~` inside a word when the command turns on zsh extended globbing (`~/.npmrc~x`). `f()`, `a=(...)` and code such as `print(1)` are unchanged. (4) The guard now owns `~/.hq/secrets-cache/`: every file under it is a credential for the Read tool and for Bash readers, recursive readers may not target it or `~/.hq`, and `ls`/`test -f` on it still pass (hooks-audit prop-codex-guards Q4; `block-secret-cache-read.sh` was not registered for Claude Code or Codex). Review follow-ups in the same change: an alias body is analysed where it is defined and again, with the arguments, where the alias is used (`alias cygpath='grep -r x'; cygpath -w ~`); archivers (tar, zip, 7z, cpio, pax, ditto and the like) may not take a directory that holds credentials (`tar c ~/.hq`, `tar c ~`, `zip -r z ~/.config`); and a `~` after a glob character in a read operand (`cat ~/.np*~x`) blocks even without a setopt, since the user's zsh may have extendedglob on. The zsh-glob trigger looks only at unquoted text, so a quoted jq program such as `'map(. // "-")'` (the /resumework thread lookup) is not a computed path, and a substitution given to a gh option that names a value (`--workflow`, `--branch`, `--jq`, `--json`, `--state`, `--search`, `--label` and the like) is data, as `-R` already was (`gh run list --workflow "$(gh run view ... --jq .workflowName)"`); the substitution's own script is still checked. Regression cases: section [19] of `core/scripts/tests/credential-read-guard.test.sh`. The hq-cli Rust port pins this guard by hash and moves with it.
- Security: the promotion to public hq-core no longer carries the private leak-scan lists. `.leak-scan/denylist.yaml` named private companies in plain text, and `.leak-scan/manifest-snapshot.yaml` stored salted hashes next to their salt, so every hash could be recovered by hashing a candidate name. The promotion rsync excludes both files and deletes a copy already in hq-core, and fails if either remains. `.leak-scan/scan.sh denylist` reads the denylist from the `LEAK_SCAN_DENYLIST_YAML` CI secret when the file is absent and exits 2 when neither is present, also under `--warn`, so a missing secret fails the job instead of passing it. `.leak-scan/codex-rubric.sh` (codex-pii-rubric job) reads the denylist the same way. Staging keeps the files and needs no secret. Regression test: `.leak-scan/tests/private-lists.test.sh` (made-up names), run in the denylist-scan job. Before the next promotion, the `LEAK_SCAN_DENYLIST_YAML` secret must exist on hq-core. The slug snapshot is still excluded and removed in case an older promotion left a copy; the slug scan itself was retired in #1628. Removing the lists from hq-core history is a separate, reviewed step.
- Fixed (security, credential guard, #1749 #1750): `block-credential-file-read.sh` blocks five shapes it used to allow or hang on. (1) A zero-padded brace range (`cat {08..10}.txt ~/.npmrc`) is expanded in base 10 with bash's padding; it used to raise a bash octal error that abandoned the analysis and allowed the call. A range with more than 18 digits is refused, and any analysis bash abandons on an expansion error now blocks instead of exiting 0. (2) `a&&T=$(mktemp)&& ...` no longer loops until the hook timeout: the guard turns off bash 5.2's `patsub_replacement`, quotes the replacement text, and caps both scan loops. (3) A one-line `function f { ... }` body is analysed like `f() { ... }`. (4) An extglob group (`?( )`, `*( )`, `+( )`, `@( )`, `!( )`) is an unknown part of the word, so `cat ~/.!(x)pmrc` blocks; a metadata command such as `ls` on it still passes, and a read of an extglob word with no credential match can now be refused. (5) `ls`, `stat` and the other metadata-only commands are not trusted when the command runs `alias`, `hash` or `enable`, mentions `BASH_ENV`/`ENV`/`BASH_FUNC_`, or assigns into `BASH_ALIASES`, `BASH_CMDS` or zsh `aliases`/`commands`/`functions`; programs such as `ls` (not builtins such as `test` and `[`) are not trusted when the command assigns `PATH` or `path` or copies, moves, links or writes into a bin directory; and a command word that is a path outside the root-owned /bin, /usr/bin, /sbin and /usr/sbin (`./ls`, `/opt/homebrew/bin/ls`) is never trusted. Reading `$PATH` and the bare words alias or path elsewhere do not count. Review follow-ups in the same change: a letter brace range expands exactly (`cat ~/.np{m..m}rc` used to pass as a one-character wildcard), and a brace range with a step (`{1..9..2}`) in a read operand blocks. Regression cases: section [18] of `core/scripts/tests/credential-read-guard.test.sh`. The hq-cli Rust port pins this guard by hash and is updated in the same step.
- Changed (pricing): the shipped `pricing.json` is refreshed from `GET /v1/pricing`. New Outposts are billed by size, starting at $100 (`addOns.outpost.monthlyUsd` 100, lookup key `hq_pro_outpost_v2_small_monthly`), with $200 medium, $400 large and $800 xlarge. Existing $80 Outposts keep $80. The usage card also carries the endpoint's `spendLimit` (default $100) and `cardPrompt` (at $10) fields. `pricing-and-billing.md`, `plans-and-pricing.md` and the setup worker's pricing skill now say the same. The generated `hq-cli-reference.md` still shows the CLI's `$80/month` help text for `hq outposts provision` until that help string changes in hq-cli.
- Fixed: the daily brief's session step said "Read 0 work sessions" with "7 agent runs, 0 elsewhere, counted only" when all 7 sessions on the machine were agent runs. It now reads "Read 0 of 7 sessions" with "all 7 were agent runs, so only counted". A mix reads like "Read 4 of 16 sessions" with "only counted: 3 agent runs, 9 outside this brief", and an empty window reads "Found no work sessions". The counts were right apart from one case: a session of your own with an empty kind was counted as outside the brief and is now counted as yours, as the week chart already did. brief-data.json and brief.json are unchanged.
- Fixed (master-hook dispatch dedupe): when a twin registration takes over a stale lock for an event without a `tool_use_id` (Stop, SessionStart, a repeated prompt), it now treats an empty renamed lock as a fresh claim and follows it. The lock is created with `set -C` and the timestamp is written in a second step, so a rename could capture a twin's new lock before the write; the second read treated that empty file as stale, and both registrations dispatched the event. This was the intermittent `two Stop turns wrote 3 entries, want 2` failure in the core-write-protection workflow. Regression case: section 4a of `core/scripts/tests/master-hook-double-dispatch.test.sh`, which forces the interleaving with an `mv` shim.
- Follow-up (scope guard): two shapes still pass the unfollowed-cd rule from #1679 and are queued for the next release: an at-sign path in an upload flag (`curl -d @dir/x`, `--data-binary @dir/x`) and a path given as a name=path option value (`--directory=dir`, `if=dir/x`, `--file=dir/x`) after a directory change the guard cannot follow.
- Fixed (secret scan): the deploy API resolver sha256 pins in `mandatory-scope-authorizer.sh` and `block-credential-file-read.sh` carry `# gitleaks:allow`, so `commit-secret-scan.sh pr-check` and `gate` no longer report the pin as a generic API key.
- Fixed: `purge-policy-ledger-precompact.sh` also removes the session's `.deferred-soft.txt` queue, and `lint-policy-triggers.sh --usage` no longer counts that queue as emitted slugs.
- Fixed: the hook timeout escalation text in `master-hook.sh` treats a breadcrumb without `declared_timeout_source` as the default timeout instead of a null comparison.
- The supply-chain install guard allows a pinned global install of the Grok
  Build CLI (`npm install -g @xai-official/grok@<version>`).
  `@xai-official/grok@*` is listed in `core/scripts/install-deps.allow`;
  unpinned, dist-tag and non-global installs of it are still blocked.
- Fixed (scope guard): a variable set only by `NAME=$(command -v prog)`, `which prog` or `type -P prog` may run as the command name (`PY=$(command -v python3); $PY -c ...`), the same rule the credential and vault-write guards have had since the resolver change. Any other use of that variable (an argument, a redirection target, a second assignment, `read`, a loop over it) is still refused, and the arithmetic check still refuses shells, evaluating names and PATH or function shadows. After a `cd` the guard cannot follow (`cd "$D"`, `cd ~/missing`), the guard no longer reads these as relative paths: a literal http(s) URL with `..` in it (a font weight range such as `300..700`) given to `curl` or `wget`, the quoted text of `git commit -m`, `--message` and the `--title` and `--body` of `gh` and `hq`, the quoted `s/a/b/` script of `sed`, and the `REF:PATH` of `git show` and `git cat-file` with plain display options. A real relative or `..` path operand after that `cd`, a URL word given to any other command (`cat http://../x` opens a path), a `sed` script with more than one command or a `w`, `r` or `e`, or read from `-f`, a `..` or `./` component in a `git show` spec, and git global options before `show` are still refused. A name that is a shell builtin (`command -v cd`) no longer counts as a program path. Regression cases: section 7 of `core/scripts/tests/scope-guard-family-b.test.sh`.
- Fixed (client health): the SessionStart client-health check files a feedback report only for a defect: a sync check that is still FAIL after `hq doctor --fix`, and whose check class was not already reported from this install in the last 14 days. A WARN (stale journal, stale manifest, core update or version notice, runtime warning) is no longer filed; `hq doctor` raises every sync check as WARN today, so these installs stop producing a report per night. Those findings go to `workspace/.hq-client-health/observations.log` (epoch and check id, newest 200 lines), and stale journals still reach the control plane through the heartbeat hq-cli sends. The 14-day record is per check class, kept in `workspace/.hq-client-health/bugs/reported-checks`: a class that is still failing is not filed again, a new failing class is filed on its own, and a class that a completed doctor run no longer shows is dropped from the record. The old whole-set record `bugs/reported-set` is removed on the first run, so an install that it was suppressing files one more report for a surviving FAIL. `observations.log` holds the WARN findings that reach the report step; findings hidden by the `--fix` refresh-cap filters are counted in `repair-pass.log` only. A FAIL whose check id has an unexpected shape is filed as `unknown`. The 24-hour attempt limit and the stale hq-cli rule are unchanged. Regression tests: section "defects only" of `core/scripts/tests/check-client-health.test.sh` (run alone with `HQ_TEST_CLIENT_HEALTH_ONLY=defects-only`); the suite also runs under macOS bash 3.2 now.
- Fixed (security, credential guard): `git show`, `git cat-file` and `git archive` are refused when xargs, `find -exec` or GNU parallel fills in the object path, through a placeholder (`{}`, the `-I` string) or by appending input lines (`xargs git show < list.txt`). The guard cannot see which file such a path names, so it fails closed, and a filled-in non-credential path such as `xargs -I{} git show HEAD:src/{}` is refused too. Ordinary xargs and find shapes (`xargs -I{} cat src/{}`, `git ls-files | xargs wc -l`, `find ... | xargs grep`) still pass. Regression tests: section [16] of `core/scripts/tests/credential-read-guard.test.sh`.
- Fixed (feedback 40a7cdf9, family feedback_7f9b7ad5-dd5f-4cbb-974b-59670a2f4389): the shared Bash arithmetic check from #1698 no longer blocks a variable that holds a program path from `command -v`, `which` or `type -P` and is then run (`PY=$(command -v python3); $PY -c ...`, `BIN="$(command -v jq)"; "$BIN" --version`), which v16.0.41 allowed. Such a resolver substitution assigns nothing, so it no longer marks the whole command as an uncertain shell scope, and its value counts as a command name only, never as a number. The variable gets the same rule as the resolver written as the head: one literal name set once before use, not a shell or arithmetic builtin (`bash`, `test`, `let`, `declare` and the rest of the evaluating list), no function definition, `PATH=` or `PATH+=`, `enable` or `hash -p` in the command, and no shell reentry. The evaluating-name check ignores letter case and a trailing `.exe`, so `$(command -v BASH)`, `bash.exe` and a literal `/bin/BASH` in a variable are refused like `bash`. `$(type -P NAME)` is accepted as a head like `$(command -v NAME)`. The scope guard's own older rule for a command name held in a substitution-assigned variable is unchanged, so `mandatory-scope-authorizer.sh` still refuses these. Regression cases: allow rows in `core/scripts/tests/bash-arith-resolver.cases.sh` (credential-read and vault-write suites) and the `resolved-var-*` refuse rows plus the `resolved-head-type-p` allow row in `core/scripts/tests/bash-arith-guard.cases.sh` (all three suites).
- Changed personal local bots. New personal and setup bots run on the local HQ Fleet Runtime with an explicit Claude, Codex, or Grok provider. Codex reuses an existing machine login when available. Desktop completes provider authorization before first start, and the first intro and kickoff keep their existing delivery path. Personal bots receive every active company their owner can access and can be promoted to Codex-backed cloud compute without a Claude subscription. Explicit company-scoped local bots keep the legacy runner during the company-identity migration.
- Fixed (daily-brief): the week chart's daily meeting count is the person's own meetings only. It used to count every meeting the company recorded. Teammates' meetings are counted apart as `team_meetings`. The sweep also runs its independent sources at the same time, caches meetings that started 6 or more hours ago (re-read after 12 hours while they have no signals), and writes per-source seconds to `timings`. The sweep is several times faster with a warm cache. Regression tests: `.claude/skills/daily-brief/scripts/test_brief_helpers.py`.
- Added (hot-signal-sync): the Daily Brief reads synced signals from the company vault instead of calling integrations live. A company brief reads the last 24 hours of `signals/_index/` for the company folders and the person's own audience folder only, and every line keeps its `source_ref` and a short cite. When the index is behind, the brief says so in one line with the last sync run (date, app, status). Each app gets a last-synced marker from its sync cursor, or from the cursor file's time when the cursor has none. Days with no index fall back to the signal type folders, including the older `signals/slack-dm/` folder. Meeting signals now come from the synced meeting signals, and when meetings fall in the window with no meeting signals yet, the brief says "Signals not yet generated for N meetings." Personal briefs, sessions, PRs, CI and DMs are unchanged. Tests: `.claude/skills/daily-brief/scripts/test_brief_signals.py`. Meeting decisions and action items now come only from synced signals, so the sweep makes no per-meeting `hq meetings get` call; a company sweep went from 185 s to 15 s. Synced paths (index keys, signal folders and meeting `source_ref`s) are read only when they resolve inside the company vault's `signals/` or `sources/` folder, symlinks included.
- Fixed (security): the lanes reminder shim and the Stop gate share one hq lookup (core/scripts/lib/resolve-hq-bin.sh). It checks PATH, then a fixed list of user and system bins (now including /bin). `HQ_CLI_BIN`, `HQ_CLI_FALLBACK_DIRS` and `$HQ_ROOT/bin` are no longer read, because a repo settings.json env block can set them for hooks. A fallback directory and binary must be owned by root or the user and must not be group- or other-writable. The directory is appended to PATH so an `#!/usr/bin/env node` install finds its node while existing tools keep precedence (feedback_26faa03c).
- Fixed (windows-hook-parity): master-hook starts the `hq-hook` engine for its bridge plan only when a flag snapshot holds a `hook-engine-port-` flag set to true, `"on"` or `"shadow"`. It used to start it whenever a snapshot mentioned such a key. The CLI snapshot lists every registered flag, false ones included, so once the port flags are registered every machine with the engine installed would have paid one engine start per hook event (about 100 ms or more on Windows) for a plan that is always empty. master-hook also asks for engine 0.3.1 or newer (was 0.2.0): 0.3.1 is the first engine that pins each hook port to the bash script it was checked against, so an older engine plans nothing and every hook stays on bash.
- Fixed: Bash 3.2 trims trailing backticks from inspected skill paths with a quoted pattern variable, so skill symlinks receive the same scope checks as on Bash 5.
- Fixed: the Bash scope, credential-read and vault-write guards share a numeric-provenance check for arithmetic, subscripts, substring offsets and indirect references. Values from input, arguments or the environment are refused unless the command proves them numeric. Numeric proofs carry into ordinary loops, branches and short-circuit tests; newly conditional proofs expire at their branch or loop boundary. Literal local assignments, nested arithmetic subscripts, git revision counts and jq lengths are supported. A narrowly literal dotted-basename `wc -l` operand may also pass the safety check, but its filename suffix makes it invalid arithmetic; use `wc -l < file` for numeric output. Arithmetic refusals have a dedicated explanation and rewrite hint. Missing helper installations fail closed, and the vault arithmetic check runs even before its access manifest exists. The vault-write fast path also recognizes quote-split and escaped company prefixes. The check conservatively refuses separate-shell proofs, associative string subscripts and unclassified command names, and limits inspected code to 16 KiB after removing inert quoted-heredoc data. Script file contents and the optional Rust hook ports are outside this check.
- Fixed (feedback_7f9b7ad5-dd5f-4cbb-974b-59670a2f4389, family B): the scope and credential Bash guards stop blocking ordinary commands that touch no other company's data: a literal with an escaped space (`APP=/Applications/A\ B.app; ls "$APP"`), `${n%.md}` cuts of a proven value, a slash-free `key=${sid//[^A-Za-z0-9._-]/_}` fragment, `B=$(ls -t DIR | head -1)`, `"$(ls -t workspace/logs/*.log | head -1)"`, `for f in $(grep -l x FILES)`, `gh pr checks "$(git -C repo branch --show-current)"`, a quoted curl `-w '%{http_code}'` inside `[ ... ]`, `cd <missing dir> && cat ../x`, the /deploy API resolver (`API=$(bash .claude/skills/deploy/scripts/resolve-deploy-api.sh)`, pinned by hash), a quoted heredoc written to a file that `hq feedback bug --body-file` or `hq dm send` then sends, and gh/hq/git message text built from `$(cat ...)` or `$(date)` in the credential guard. Every relaxation has a regression case that keeps a real cross-company or credential read blocked (`core/scripts/tests/scope-guard-family-b.test.sh`).
- Fixed (security, PR 1679 carryover): tar tricks the scope guard missed are refused: a program option held in a variable (`t=ta; p=-I; ${t}r xf e.tar $p sh`), tar text run through awk, gawk, Rscript, xargs, make or a written script run by path, and `. FILE` used as source. Archiving or copying the HQ root or a folder above it (tar, zip, rsync, cp -r, ditto) is refused in a session while another company exists. `tar -I zstd ... && python3 build.py` (a script file the command does not write) is allowed.
- Changed: `promote-to-hq-core.yml` runs only on `workflow_dispatch`. A staging merge, and the Auto-beta stamp commit after it, no longer builds or force-pushes the hq-core release PR, so the hq-core checks run once per release head instead of after every merge. To release, dispatch it with `version` empty and `pr_type=release` (patch train on `promote/auto-main`) and `dry_run=false`, or with an explicit version as before. A new guard, `core/scripts/promote-release-pr-guard.sh`, runs before any push: it never updates an open release PR labelled `hold-release`, and refuses to replace the head of an open, approved release PR unless the new `force` input is true. The hourly recheck still only reads and merges the open PR. Regression tests: `core/scripts/tests/release-pr-check-gate.test.sh` (no push trigger, guard cases, guard before every push).
- Fixed: `/startwork` prints the worktree command for a resolved repo before any work starts. Write and Edit are blocked under `repos/`, and until now a session learned that only on its first edit, after it had already branched the main checkout. The new `core/scripts/startwork-context.sh edit-target --repo <name|path>` prints `bash .claude/skills/worktree/worktree.sh --name <slug> --source repos/...` (to run from the HQ root) and the worktree path, and the skill shows those lines in Company (`via: repo`), Project (repoPath) and Repo mode. Regression test: `core/scripts/tests/startwork-context.test.sh`. Feedback 9b51f5f3-944b-4bc1-8b75-cd104755650c.
- Changed: stable hq-core release PRs (`X.Y.Z`) opened by `promote-to-hq-core.yml` now open on hold. The workflow applies `hold-release` on every open and update, never arms GitHub auto-merge, and the PR body says an owner go is required before merge or tag. The owner gives the go by removing `hold-release`; the release gate then merges once every check on that head passes, and the next push re-applies the hold. Prerelease (`-alpha`, `-beta`, `-rc`) and fix PRs go through the same step and keep auto-merge. This reverses the auto-merge arming added in #1305. Owner decision 2026-10-21, feedback 2f573b2f-e948-4416-b23d-d21b501e6c02. Regression test: `core/scripts/tests/release-pr-auto-merge.test.sh`.
- Added: the policy hook (`inject-policy-on-trigger.sh`) can derive its trigger facts through the hq-cli `hq-hook` engine instead of the shell helper, behind the flag `hook-engine-port-derive-trigger-facts` (windows-hook-parity US-008). `master-hook.sh` now exports the bridge plan it already resolves as `HQ_HOOK_BRIDGE_PLAN` and `HQ_HOOK_BRIDGE_BIN`; when the plan names `derive-trigger-facts`, the policy hook runs `hq-hook bridge derive-trigger-facts` (`shadow` returns the shell helper's facts and logs a comparison to `~/.hq/logs/hook-engine.jsonl`; `on` returns the engine's facts). Off by default and a no-op without the flag, the engine (hq-cli with hq-hook 0.3.0) or an exported plan. The kill switch `HQ_HOOK_ENGINE=off` or `~/.hq/hook-engine.off` forces the shell helper. The engine's stdout is captured and printed only for an answer (0 or 1). On a fault code (70, a panic, 124, 126, 127 or a signal, whether from the engine or from the shell helper it ran in shadow mode) the capture is dropped, so partial output is never kept, and the shell helper runs for the rest of the event; a marker file keeps the engine off for later calls in the same event. The helper's own exit 1 is passed through and not re-run. The engine gets a 20 s inner timeout, below the injector's 60 s, and a payload over the 64 KiB input-file limit, or a capture file that cannot be written, keeps the shell helper. A plan inherited from a parent event is cleared at the start of each master-hook run. Regression tests: `.claude/hooks/tests/inject-policy-fact-helper-engine-bridge.test.sh` and section [l] of `core/scripts/tests/master-hook-hook-engine-bridge.test.sh`.
- Fixed (security): the credential read guard fast path from #1609 no longer allows a Bash command that has a `$(...)` or backtick substitution. The full check treats such a command as a computed path and blocks a substitution that can build or carry a credential name (`cat "workspace/$(echo c)redlink"`, `cat "$(... | base64 -d)"`, `x=$(...); cat "$x"`, `cat "$(pwd)/lnk"`); the fast path skipped that rule and allowed them. It now hands every substituted command to the full check, so both paths give the same verdict. Exit codes for allowed commands are unchanged; they pay one jq and awk run. This re-closes the 14 `scope-guard-hotfix-security.test.sh` cases that failed on hq-core promotion 389. Regression tests: `core/scripts/tests/credential-read-guard-fastpath.test.sh` (five substituted-name cases, and the multi-line script with a substitution now expected on the full check).
- Fixed: the company Outpost sign-in watcher (`core/scripts/lib/company-signin.mjs`) no longer polls every 5 seconds forever while a box waits to be signed in. After 5 idle minutes it polls every 30 seconds, and it goes back to 5 seconds on a new link, a code, a regenerate, or the server's new `hot` hint (someone read the sign-in status in the last 2 minutes). When `hot` is true and the link is older than 10 minutes, the watcher restarts the login so the person gets a working link; with no one on the card it keeps the old link. A typed code that neither signs in nor brings a new link within 2 minutes restarts the login, so the server records the code as rejected. Feedback 34753dc8.
- Fixed: `/resumework` uses a shell-safe lock-state variable so its documented lock check also works in zsh without changing resume confirmation behavior (feedback_9596a802-e1a0-4370-8cfa-11e6bab63bf5).
- Fixed: `hq-delegate-verify.sh` probes a folder reference in the manifest's `knowledge[]` or `policies[]` (a path ending in `/`) as a prefix, passing on a non-empty `hq files browse` of that folder, instead of as a file under its parent, which could never match and failed every folder reference with "referenced file is NOT in the vault", blocking the `/delegate` pickup DM. An empty or absent folder still fails and names the folder. File references are unchanged. Regression test: section 10 of `core/scripts/tests/hq-delegate-verify.test.sh` (feedback_e1bcf891-02be-4af4-94fb-3dcfcb71a925).
- Added: `/handoff --archive` (or `auto_archive: true` in `personal/settings/handoff.yaml`) archives the session's own Claude Code desktop session after the report, and `/handoff-and-archive` is a shortcut for it. Off by default. `core/scripts/handoff-archive-decision.sh` reads the message from a file, honors `--archive` only as a leading flag, and refuses when the handoff files are not on disk, the worktree is dirty, the branch has an open PR, background work or an owner ask is pending, or a check cannot run. Regression test: `core/scripts/tests/handoff-archive-decision.test.sh`.
- Fixed: scheduled jobs no longer start Claude in a permission mode that would stop and wait for approval, which left an unattended run hanging. When settings disable bypassPermissions, only `dontAsk` still launches; `plan`, `default`, `acceptEdits`, `auto` and unrecognized modes are refused. The runner marks the run blocked and notifies the job owner through the job's notify mode, naming the mode. Before launch it also binds the session to the job's company, so the run uses that company's scope.
- Fixed: the vault write-protect hook (`enforce-vault-write-access`) now catches Bash copies and creates into read-only company paths that it used to miss: quoted targets with spaces, `~/`, `$HOME/` and `${HOME}/` paths, targets relative to the Bash tool's working directory or to a `cd`/`pushd` earlier in the command, commands inside `( ... )`, `/bin/cp`-style absolute command paths, `install`, and targets after a backslash line continuation. A quoted `>` is no longer read as a redirect. Before this, `cd companies/<co> && cp a projects/b` wrote into a read-only path that the Write tool and `mv` blocked. Regression tests: `core/scripts/tests/enforce-vault-write-access.test.sh`. (feedback acbf130d-1165-4f43-a75d-4b95fa2c78c7)
- Fixed: a `/conduct` background subagent now writes a plain-text `report.md` (at most 200 lines) beside its JSON envelope, keeps the envelope under 64 KB by putting full test or build output in a sidecar log it names from the envelope, and ends by naming both paths. The parent reads the report and the envelope and never the Agent tool's own `<agent-id>.output` transcript, which is multi-MB JSONL that the Read tool refuses, so the parent's final report no longer depends on an unreadable file. A missing report is handled like a missing envelope. Regression test: `core/scripts/tests/conduct-subagent-handback-sidecar.test.sh` (feedback_49f72048-b3c5-4cdc-a4f7-e17339608483).
- Fixed (super-conductor, follow-ups from the #1583 review): `conduct-link-inherit` no longer starts node on every tool call in every session while any invite claim waits; its PostToolUse prefilter is the session's own claim file (`invites/pending/{session_id}.json`), and stale claims of closed sessions are swept on any session's prompt. Invites in the shared `workspace/lanes-links/invites/` folder no longer hold the brief text: they store its length, a rolling hash and SHA-256 hashes of its opening and of the whole brief, and the prompt is matched by hash. Invite and claim files are mode 0600. An invite written before this change has no hashes and is ignored, so a session started in the hour around the update may not join its link. The message watcher no longer records Slack sweep evidence for a workspace's first, silent baseline poll, or for a workspace whose poll failed. `super-conductor-heartbeat.test.sh` now checks the watcher flags' argument errors, that `--conductor` and `--exclude` reach the ask watcher, and that every flag in the heartbeat's usage line is exercised by some suite. `decision-queue-policy-links.test.sh` now runs in pr-checks.
- Fixed (vault write hook, DEV-5173 / feedback_aca50c09): when a write under `companies/<slug>/` is blocked because no grant matches, and the manifest holds an exact-key grant directly above the path (a row shared as `knowledge` instead of `knowledge/*`), the block message now names that grant, explains that an exact-key grant covers only an object named exactly that and not the files under it (the server applies the same rule), and prints the share command to fix it: `hq files share '<path>/*' --with <you> --permission write`. Matching is unchanged; only the guidance is new. Regression tests in `core/scripts/tests/enforce-vault-write-access.test.sh` (exact-key row allows the object itself, blocks the subtree, hint present above an exact-key row and absent otherwise).
- Fixed (super-conductor, review on #1583): the claim and merge rules are enforced in code. `decisions.mjs answer` now always needs `--desk <name>`, and that desk must hold the row's fresh claim (`next --claim` or the new `claim --id <id> --desk <name>`); the conductor can claim and answer critical rows only. A new PreToolUse hook, `super-conductor-merge-gate`, refuses `gh pr merge` in a session on a /super-conductor link (the conductor and its lanes) unless the command names the repo, the PR and `--match-head-commit`, and the link's decision queue holds an answered go for `merge <owner/repo> <pr> <sha>`; `gh api .../pulls/<n>/merge` is refused there. Sessions on no link, or on a link with no decision queue, are not affected. `standingFile()` resolves the HQ root with `fileURLToPath`, so a root with a space or a Windows path reads and writes the right rules file. Regression tests: `core/scripts/tests/super-conductor-merge-gate.test.sh` and new cases in `super-conductor-decisions.test.sh`.
- Fixed (super-conductor decision queue, review findings on #1542 and #1545): standing answers are limited in code, not only in the skill text. A rule needs `--by desk`, a note, and `--expires` (at most 30 days); a hand-edited rule missing any of them, or an expired one, never fires. A rule never answers a merge, deploy, release, publish, tag, send, delete, drop or money row unless the owner set `--irreversible`, never answers a teammate's request without `--from`, and a free-text rule never answers a critical row. A match needs six literal letters or digits (`.*.*.*.*` is refused) and no nested quantifier. `--standing-file` is removed; every add, disable and remove is logged to `<rules file>.log.jsonl`. `--priority Critical` is stored as critical and an unknown priority is refused. `answer` refuses a row another desk claimed in the last 15 minutes (`--desk <name>` names the caller), and `--by conductor` needs the conductor's own claim. A claim's time is never later than the clock, so `--now 2099-…` cannot hide a row. Wake lines ask for a push with the open count only, never the question text. The super-conductor skill drops "No card for a covered go": every merge, release and deploy now has a queue row on its current head. Regression tests: `core/scripts/tests/super-conductor-decisions.test.sh`, `super-conductor-triage.test.sh`.
- Changed: decisions reach the owner faster (owner, 2026-10-21: "go nuclear").
  Measured over 3 hours before the change: a card reached a desk in 36 s
  typical but waited 28 min typical (92 max) for the owner, spread across
  three desk windows, and 42 of 75 cards were created by the conductor. Now:
  one desk serves every lane; every new card sends a push notification at
  once (the DECISION line says so); the desk asks up to four cards per
  picker; desks claim the rows they ask (`next --claim`, 15-minute claim) and
  can serve one lane each (`--lane merges|asks|general` on `add`, `next`,
  `list` and `watch`), so two desks never ask the same card; the conductor
  queues no card for a merge a standing go already covers; and a critical
  card is also asked in the conductor's window at once.
- Added: standing answers for the owner decision queue. The owner tells the
  decision desk "from now on" once, and the desk writes a rule
  (`super-conductor-decisions.mjs standing add --match <regex> --answer
  <option> [--source] [--from] [--company] [--critical] --note`). Every later
  decision that matches is answered at queue time by the rule, never reaches
  the desk, and the conductor relays it on an ANSWER line that names the
  rule. A rule fires only when its answer is one of the row's options (or
  `--free`), never on a critical row without `--critical`, and can be scoped
  to one source, sender or company; `standing list|disable|remove` manage
  them and `add --no-standing` skips them for one row. Rules live in
  `personal/settings/super-conductor-standing-answers.json`. Over 24 hours of
  soak, 55 of 108 owner answers were one of three routine picks.
- Changed: /super-conductor no longer opens owner pickers in its own window.
  Every owner item goes on the link's decision queue
  (`core/scripts/super-conductor-decisions.mjs`, `<link>-decisions.jsonl`)
  and the new `/decision-desk <link>` session asks it, one picker per
  decision; the conductor relays the answer when the heartbeat prints
  `SUPER-CONDUCTOR ANSWER`. A triage daemon
  (`core/scripts/super-conductor-triage.mjs`) under the heartbeat classifies
  every new ledger row within 15 seconds. New owner settings
  `critical_channels`, `team` and `critical_wake.max_delay` make a channel or
  a teammate's HQ DMs critical: the message watcher prints
  `SUPER-CONDUCTOR CRITICAL` at once for them, skipping the wake gap and the
  away cadence, and their ledger rows carry `priority: critical`.
- Changed: `/decision-desk` relays a child session's answer itself the
  moment the owner picks (`answer --relay-by desk`, then the link send and
  the direct message, then `relayed --by desk`); the conductor's
  `SUPER-CONDUCTOR ANSWER` line for such a row fires only when the row is
  still `answered` two minutes later. The desk watcher prints
  `SUPER-CONDUCTOR STALE-DECISION` once per row open longer than
  `--stale-after` (default 300 s) and the desk sends one push notification.
  New `stale` command lists those rows. `drop` now requires `--note` and
  records `--by desk|conductor`.
- Fixed: the heartbeat judged sweep evidence against the previous wake of
  any kind, so a REPORT, MESSAGE or TRIAGE wake a minute after a tick
  produced a `SWEEP-INCOMPLETE` line for a sweep nobody was asked to do.
  Sweep evidence is now judged tick to tick. An unavailable target whose
  hourly recheck is due is reported as `Recheck due`, not as `NOT SWEPT`.
- Fixed: the owner saw queued questions twice. Triage now closes a repeat of
  a question already on the decision queue in the last 24 hours (same words
  from the same person or source thread, in the same company; a dropped row
  never anchors) as `duplicate of <id>`; a different person asking the same
  words gets their own decision and reply path. A reviewer's verdict addressed
  to a person ("@Pat Approved on GitHub at <sha>") is work the conductor routes
  to the owning session, never an owner card; and `/super-conductor` never
  restates a queued decision in its own window.
  `super-conductor-open-asks.mjs check` and the `ASK-ANSWERED` line stop a
  child session's question from being asked or relayed after the owner
  already answered it in that session's window. Measured before the change on
  2026-10-20: one 2h05m conductor turn with 48 pickers and 102 minutes
  blocked, decisions reaching the owner 25 minutes after arrival, and 11 of
  13 child asks relayed after the owner had answered them.
- Fixed: the super-conductor lock installs its signal handlers on first use
  and exits with the signal's own code; state saves fall back to a copy when
  `rename` is refused on Windows; a baseline message-watch poll records no
  sweep evidence; a post that is only a link, or a status prefix followed by
  a question, is never closed unread as fyi.
- Fixed: the credential-file read guard (`block-credential-file-read.sh`) allows an identity file passed to `scp -i`, `sftp -i`, `-o IdentityFile=` and rsync's `-e` / `--rsh "ssh -i <key>"`, the same as the already-allowed `ssh -i`. The key as a copied operand is still blocked, and rsync's remote-shell command is checked as its own command. The guard also blocks `mv`, `gmv`, `git mv` and hard-link `ln` when they give a credential file a name it does not cover (`mv ~/.ssh/deploy_key /tmp/k`), since a later read of the new name was not caught. Moves that keep a covered name and `ln -s` still work (DEV-5254, feedback_fb3df5b8).
- Added: soft core policy `hq-surface-generated-deliverables-immediately`. The session that talks to the user shows a generated file, image, video or document in the same turn with `SendUserFile` or the host's file-sending tool, sends each user-ready version again, makes and sends a small preview (first 30 s at 720p, image at most 1600 px wide, first five pages) when the file is over the host's viewer limit and names the full file in the caption, and in a host without a file tool opens the file or gives one clickable link. A bare path in prose does not count. Sub-agents and bots return paths to their parent; review-deliverable format rules take precedence on format. Advisory until a delivery-proof hook ships (feedback_d4650350-2d00-4c50-a461-c1b4dd1379e4).
- Added: `master-hook.sh` can run a ported registry hook through the hq-cli `hq-hook` engine behind the per-hook flag `hook-engine-port-<id>` (`shadow` runs both and returns the bash result; `on` returns the engine result). Off by default: with no engine binary, no flag snapshot naming a port flag, or an empty plan from `hq-hook bridge-plan`, dispatch is unchanged and no extra process starts. Local kill switch: `HQ_HOOK_ENGINE=off` or the file `~/.hq/hook-engine.off`. The one-per-event `bridge-plan` call runs under the same per-child timeout runner as every hook and is killed after `HQ_HOOK_ENGINE_PLAN_TIMEOUT` seconds (default 5), which counts as an empty plan; without a timeout runner the bridge stays off. An engine exit other than 0 or 2 (crash, exit 1, missing binary, timeout, version skew) is no verdict: the bash hook then runs and decides, so a guard's block is never lost to an engine fault. The bridged hook keeps its registry timeout, completion marker, fail-closed handling and journal entry. Regression test: `core/scripts/tests/master-hook-hook-engine-bridge.test.sh` (US-021).
- Changed: `/conduct` keeps specialist workers open (owner decision 2026-10-22, "Workers stay open"). New runner `mixed`, the default in `core/settings/orchestrator.yaml` (`conduct.runner: mixed`; `/conduct --runner mixed|subagent|lane`). The conductor coordinates and does no project work itself: only an answer from context already loaded or one status read stays inline. A small task with no matching worker, such as a lookup, goes to a background subagent. A task or ongoing area that matches an HQ worker or a `--workers` role opens a standing worker lane (`hq lanes create --keep-alive`, then `hq lanes keep-alive <lane> --on --standing`), and later tasks for the same worker and company go to that lane with `hq lanes message` instead of a new lane. `/conduct off` and `/handoff` close standing lanes (keep-alive off, then interrupt, so a later create resumes the worker's thread). New helper `core/scripts/conduct-standing.sh` (`route`, `send`, `agent-type`, `list`, `close`) passes `--company` on every lane and maps a registry worker to a Claude agent type when an agent definition of that name exists, otherwise `general-purpose` with the worker's skill files in the brief. `dispatch.md` no longer calls `hq lanes create --runner subagent` planned; it registers subagent runs with it. A lane capacity refusal still falls back to a subagent. Regression test: `core/scripts/tests/conduct-standing.test.sh`.
- Fixed: the client-health hook files "Client health: sync checks unresolved after hq doctor --fix" once per set of failing check kinds instead of once a day for as long as the same checks fail. Per-company journal and manifest ids collapse to one kind, so `--fix` rotating through companies does not start a new report. The record (`workspace/.hq-client-health/bugs/reported-set`, a fingerprint plus the time of the successful send) is cleared by a clean doctor run and expires 14 days after that send, so a set that returns after the user fixed sync by hand is reported again. Only a successful send sets the time; a repeat of the same set, a failed send, and a doctor run that fails or prints nothing leave it unchanged. A corrupt record is ignored, so it cannot hide a report. The one-attempt-per-24h limit is unchanged. Regression tests: sections 26 and 27 of `core/scripts/tests/check-client-health.test.sh`. (feedback 9b4a5016, #1464)
- Fixed: `free-disk-space.test.sh` no longer fails at random under `set -o pipefail`. Eight `git ... | grep -q` checks could kill git with SIGPIPE (141) once grep matched, which pipefail turned into a false failure (line 467, CI job 119702189374 on #1569). They now use `grep >/dev/null`, which reads all input.
- Fixed: the company-scope Bash guard (`mandatory-scope-authorizer`) again refuses a command substitution sent as `ssh` command text when the destination is this machine. PR #1544 checked the host case-sensitively against a short list and ignored `-o HostName=`, so `ssh LOCALHOST`, `ssh 0`, `ssh ip6-localhost`, `ssh 2130706433`, `ssh -oHostName=localhost foo` and `ssh -o HostName=localhost foo` were allowed. The host is now lowercased, `user@`, `ssh://` and `:port` are stripped, and a `HostName` option (attached, separate, `=` or blank, any case) replaces the positional host. Loopback, unspecified, non-dotted-quad numeric and IPv6 forms, localhost aliases, this machine's names, and names `/etc/hosts` maps to a loopback address are refused, as are `-F` and `-o ProxyCommand`/`LocalCommand`/`Include`. No DNS or ssh is used. A literal remote host keeps the PR #1544 allow. Regression tests: `944d-*` in `core/scripts/tests/mandatory-scope-authorizer.test.sh` (feedback 944d2873, SSH subset).
- Fixed (Windows): `compose-settings-path.sh` adds the installer toolchain under `%LOCALAPPDATA%\IndigoHQ\toolchain` (and the legacy `Indigo HQ` and `%APPDATA%` roots) to the settings PATH, using the Windows layout (`node/`, `npm-prefix/`). `/setup` Phase 0b probes the same directories, so it no longer reports every tool missing on Windows. Regression test: `core/scripts/tests/compose-settings-path.test.sh` case 8. (feedback_ec9435cd-b09c-4b11-b521-2750d8eadfca)
- Fixed: `/learn` now writes the `company: <slug>` (or `companies: [a, b]`) frontmatter field when an explicit repo, command or global scope sends a rule about one client to `personal/policies/` or a repo policy directory (company rules still default to the company's own directory), so the policy reminder skips it in sessions locked to other companies (#1568). It sets the field only for the slug the user named or the active or locked session company the rule is about, never infers a company from the policy name or wording, omits it for general rules and for files in a company's own policy directory, and hard or gate rules still load everywhere. The policy reminder now counts only `company:` values that have a company folder and drops ` #` comments first, so a literal `<slug>` or a placeholder hides nothing, and `validate-policy-frontmatter.sh` blocks a `company:`/`companies:` value that is not a slug in `companies/manifest.yaml` (both engines). Regression tests: `core/scripts/tests/learn-company-field.test.sh`, `inject-policy-other-company-skip.test.sh` [i] [j], `validate-policy-frontmatter.test.sh` [8] (feedback_9eda6433-cd27-45e0-961f-d3b57ff6d5b3).
- Fixed: the policy reminder no longer shows a soft personal, repo, worker or core policy written for another client in a session locked to a different company. A policy marks its client with a frontmatter `company: <slug>` or `companies: [a, b]` field; it is skipped when the session holds a company lock (hq-session.sh) that includes none of those slugs. Words in `when:` are never read as company names, binding rules (HARD, gate) are never skipped on this path, and sessions with no lock or a personal lock are unchanged. Each company's own policy directory was already limited to the session's company set. Regression test: `core/scripts/tests/inject-policy-other-company-skip.test.sh` (feedback_9eda6433-cd27-45e0-961f-d3b57ff6d5b3).
- Fixed: the grouped linux-checks jobs no longer fail at random on a pipefail SIGPIPE. Tests piped `printf '%s' "$VAR"` into `grep -q`, which exits on the first match, so printf could die with SIGPIPE (141) and `set -o pipefail` failed the check although the pattern matched (deploy-summary-gating.test.sh line 198, run 39687987449). 315 such pipes in 81 `core/scripts/tests` files now use `grep >/dev/null`, which reads all input. Regression test and lint: `core/scripts/tests/test-pipefail-grep-q.test.sh`.
- Fixed: the company-scope Bash guard (`mandatory-scope-authorizer`) no longer fails closed on these shapes, reported by the open scope-guard feedback family after #1512: a python heredoc whose string literal holds a `$` amount or HTML, or a single-quoted `companies/<own>/...*` glob; a sed script that contains a plain `$VAR` the command assigns or loops over (`u=a; sed "s|/old/$u|/new/|"`, `sed -n "${s},+5p"` with `s` from `grep -n | cut -d: -f1`; an unset name stays refused); a command substitution or variable in a remote position (the URL operand of curl/wget, the command text of `ssh`, the words after `hq outposts exec NAME --`, `gh -R`); a `curl -w` format string (#1411); a `for` loop over an absolute glob outside `companies/` (`~/.claude/scheduled-tasks/*/`); a fully double-quoted glob under the locked company (`ls "companies/x/people/*/meta.yaml"`); and a command that opens with `core/scripts/hq-session.sh set company_slug X &&` in an unbound main thread. Kept closed: substitution output used as a filesystem operand (`ls "$W"`), an unset variable after a `repos/` prefix, `ls ~/.hq` (owner root list), and a `companies/*` glob. Regression tests: `[hotfix-1]` to `[hotfix-6]` and `[117a]` in `core/scripts/tests/mandatory-scope-authorizer.test.sh`.
- Fixed: a side session started with the desktop `start_session` tool now locks to the company of the session that started it. The desktop host launches the new session with no HQ spawn context, so SessionStart bound the device default company (a session started for acme was locked to globex). New `core/scripts/spawn-company-handoff.sh`: on PreToolUse for `start_session` it records a single-use intent naming only the parent session (file mode 600, dir 700, expired intents deleted on every run) and appends a nonce tag to the brief; a brief that already contains tag text is denied, so a session cannot pass another session's tag to a child; the brief does not name the companies. On the new session's first prompt only (a missing or unreadable transcript counts as not first), a fresh tag binds the parent's company lock set, read from the parent's own session state, through `hq-session.sh`, and the injected context tells the model to disregard any company context SessionStart loaded for the default company and to ignore the tag. If the host exports `HQ_PARENT_SESSION_ID`, it must match the intent's parent; the desktop host exposes no parent id to hooks today, so the limits are a one-hour TTL, first prompt only, and single use. Binding at SessionStart is not possible: its hook input has no parent id or brief, and starting the child in `companies/<slug>` would leave it with no HQ hooks, because Claude Code reads `.claude/settings.json` only from the start directory. It replaces only a `device_default`, `manifest_single_company` or empty binding, never one from session, parent, spawn or registry. Regression test: `core/scripts/tests/spawn-company-handoff.test.sh`, including a run through `master-hook.sh`.
- Fixed: `handoff-open-steps.sh close` takes several step ids at once, or one id per line from `--ids-file <file>` (`-` for stdin), prints a summary and exits 3 if any id was not found while still closing the rest. Threads are resolved by their `thread_id` field when the file name differs (auto-save threads), and synthetic step ids use the thread_id. Regression test: `core/scripts/tests/handoff-open-steps.test.sh` [4c] and [4d]. (feedback 9e0d68a2)
- Fixed: `enabled: false` in `personal/settings/session-title.yaml` (or the
  core file) now silences the session-title hook: no title, no first-turn
  naming instruction, no state written. Previously only `HQ_SESSION_TITLE=off`
  and `HQ_DISABLED_HOOKS=session-title` did. The first-turn instruction also
  tells the model to skip the rename and continue when the call is denied or
  fails, so a denied rename no longer ends the turn (feedback_abaac90d).
- Fixed: the first-turn session naming instruction told the model to call
  `set_session_title` with only a title. The tool also requires a
  `session_id`, so the call failed or named the wrong session. The
  instruction now shows the tool's real arguments
  (`{"session_id":"self","title":...}`) and states this session's id from
  the hook input as a JSON-quoted string. When the hook input has no session
  id, the hook skips the instruction and says so on stderr instead of
  emitting a broken one (feedback_f9e07553, feedback_4b414dbd).
- Fixed: `/deploy` `identity-resolve.sh` no longer stops with `machine_mint_failed` when the machine token cached by the daemon is stale or rejected and the normal refresh fails. It retries the mint once with a one-day validity floor, which skips that cache and mints a fresh token from the machine credentials; a second failure still fails closed. Regression test: `.claude/skills/deploy/scripts/tests/identity-resolve.test.sh` (feedback_1eaa57d7).
- Fixed: `/conduct` dispatch prompts and role briefs tell a child to wait for every background reviewer or subagent it started before it reports done, and to report `working` naming any that still run, so the conductor no longer chases a final read. Regression check in `core/scripts/tests/conduct-dispatch-split.test.sh` (feedback_fa7ed7fb-d324-400c-811c-c97b8933b037).
- Fixed: `/startwork` accepts a bare skill name in its arguments (`/startwork {co} deep-plan ...`), and `route-deep-plan-to-skill.sh` routes that form. The Claude desktop app refuses to send a message that starts with a slash command and contains another one, so the documented `/startwork {co} /deep-plan ...` form could not be sent there. Option lists now tell users to send the next skill as its own message. Regression test: `core/scripts/tests/startwork-desktop-skill-args.test.sh`. (feedback 608fd270)
- Fixed: project-summary `deploy-summary.sh` sends `X-Org-Slug: {co}` on every hq-deploy call for a company deck, so a member of several companies deploys into the requested company's org. A company deck whose gate cannot be proven, or whose company has no `cloud_uid`, now fails with nothing uploaded. Before, it fell back to a password gate, which put a company deck in another tenant's org behind a password. Personal decks still use the password gate. Regression test: `core/scripts/tests/deploy-summary-gating.test.sh` cases 4, 4b, 4c, 5b and 5c. (feedback a9fdc51c)
- Fixed: `core/scripts/worktree.sh --source` accepts an HQ-relative repo path such as `repos/private/x` from any cwd. A relative value resolves against the cwd first, then the HQ root, and is passed to the CLI as an absolute path. Regression test: `core/scripts/tests/worktree-relative-source.test.sh` (feedback 0f8ccfc1).
- Fixed: the `/deploy` identity resolver's one-shot login lock now expires after 10 minutes (`HQ_DEPLOY_LOGIN_LOCK_TTL_MIN`), so a lock left by an earlier session no longer returns `login_already_attempted` on every later deploy. The login timer no longer holds the caller's stdout open for 180 seconds. Regression test in `.claude/skills/deploy/scripts/tests/identity-resolve.test.sh` (feedback 7dc25705).
- Fixed: `/hq-share` no longer hands over a share-session link that expired before the user saw it. The skill now mints the 15-minute link as the last tool call before it shows the link, after the scope check and note draft, and a new Step 4a re-mints with the same paths when fewer than 5 minutes remain, when a question, more tool calls, a compaction or a resumed session came between mint and reply, or when the user asks for the link again. Regression test: `core/scripts/tests/hq-share-mint-at-delivery.test.sh`. Feedback 1c1608cb-4eb0-44cf-9891-a033e732e797.
- Added: `/hq-library` skill for the HQ Asset Library. It covers `hq library` search, add, tag, describe, link, fetch and rm, the hosted connector's `hq_library_*` tools, and `--preset library-agent` API keys for bots. Agents hand files over with `link` instead of `fetch`, run `rm --dry-run` first, and keep download links out of shared places. The intent index gains a `media` entry so asks about photos, videos and assets reach the skill.
- Fixed: on Windows, Codex and Grok run HQ hooks again when jq is the native `jq.exe`. `jq.exe` ends each `-r` line with CR LF, and `hook-adapter-core.sh` kept the CR on the last word of each dispatch record, so every settings command became `<command>\r` and the master-hook fan-out, PreToolUse guards included, did not run. The adapter now drops a line-end CR before decoding settings, registry and payload records. jq's exit status is unchanged. Regression test: `core/scripts/tests/hook-adapter-jq-crlf.test.sh` (feedback ec9435cd).
- Fixed: `/setup` installs qmd as `@tobilu/qmd@2.5.3`, the pin in `core/scripts/install-deps.allow` that Desktop and `setup.sh` use. It ran an unpinned `npm install -g @tobilu/qmd`, which on Windows took qmd 2.8.3 with no better-sqlite3 binary, so every qmd command crashed with exit 139. `core/docs/hq/README.md` shows the same pin. Regression check 10 in `core/scripts/tests/setup-skill-direct-install.test.sh` (feedback ec9435cd).
- Fixed: the company-scope Bash guard (`mandatory-scope-authorizer`) no longer blocks benign commands for text that is not a path operand: heredoc bodies, quoted data, curl headers, URL variables, `gh` short text options (`-t`, `-b`), loop ranges, dollar amounts and `$(...)` inside data text, and node/python script bodies that cannot reach a shell. Security: it now fails closed on a variable the command does not set used in an inline interpreter program or `git -C`; on substitution output routed through a variable, loop list, bare `exec` or redirection, or the command-name position; on a function call hidden from the call-site scan; on company paths built by an interpreter; and on company paths whose shell value differs from their spelling (quote splits, backslashes, `$'..'`, `eval` and `sh -c` re-parse). It also refuses a `cd` or `pushd` into the `companies/` root and companies text piped into a stdin shell, and allows bracketed route segments under `repos/` and quoted grep regexes (#1366). `/resumework` Step 0 passes the thread id straight to its lookup script, so the guard no longer refuses it. Combines #1467, #1476, #1437, #1383, #1492, #1494, #1466, #1465, #1438, #1390 and #1366. Regression tests: `core/scripts/tests/mandatory-scope-authorizer.test.sh`, `core/scripts/tests/block-env-dump.test.sh`.
- Fixed: the vault write-protect hook (`enforce-vault-write-access`) now catches Bash copies and creates into read-only company paths that it used to miss: quoted targets with spaces, `~/`, `$HOME/` and `${HOME}/` paths, targets relative to the Bash tool's working directory or to a `cd`/`pushd` earlier in the command, commands inside `( ... )`, `/bin/cp`-style absolute command paths, `install`, and targets after a backslash line continuation. A quoted `>` is no longer read as a redirect. Before this, `cd companies/<co> && cp a projects/b` wrote into a read-only path that the Write tool and `mv` blocked. Regression tests: `core/scripts/tests/enforce-vault-write-access.test.sh`. (feedback acbf130d-1165-4f43-a75d-4b95fa2c78c7)
- Fixed (Windows): `/deploy` uploads from Git Bash work again. Git Bash converts a bare `/tmp/...` argument for native programs but not `@/tmp/...`, so mingw curl could not open the tarball and the s3-upload stage failed with status 000. `deploy-api-request.sh` now passes a `cygpath -w` path for `--upload-file` and `--form-file` on MINGW/MSYS/Cygwin. Regression test: `.claude/skills/deploy/scripts/tests/deploy-api-request-msys-upload-path.test.sh`. (feedback_0f2e34bf-ea34-48b9-9aa0-b94877a72f74)
- Fixed (Windows): hook background helpers no longer open console windows. `master-hook.sh`, `hook-gate.sh`, `check-client-health.sh` and `check-hq-update.sh` detached children with `setsid`, which drops the hidden console the desktop host gives the hook, so later native children such as the watchdog's PowerShell drive probe opened a visible window. On MINGW/MSYS/Cygwin these helpers now start a plain background child instead. Linux and macOS still use `setsid`. Regression test: `core/scripts/tests/hook-detach-msys-console.test.sh`. (feedback_436e4037-b61c-4a70-a89d-86712d303f4f)
- Added: change a core worker's Codex model without editing `core/`. Put
  `execution.codex_model` in `personal/workers/<id>/overrides.yaml` or
  `companies/<co>/workers/<id>/overrides.yaml`; `/execute-task` resolves it
  through `core/scripts/worker-codex-model.sh` (story hint, then company, then
  personal, then core). `codex_flags` stay pinned to the worker profile. The
  default-off `workers.codex-model-overrides` flag and its helper are removed,
  since nothing could turn it on locally.
- Fixed: `block-unsafe-package-install.sh` could spin forever on a Bash
  command whose segment started with newline-separated assignments (the
  /deploy Phase C block run inline), stalling PreToolUse for the 300 s harness
  timeout and leaving orphaned copies pinning a CPU core each. Both
  assignment-strip loops now stop when a pass makes no progress, and the
  reported command shape is a bounded regression test
  (feedback_3d0f49f4, feedback_f692e290).
- Fixed: `handoff-finalize.sh` retries a git index operation that fails because another process holds `.git/index.lock` (short backoff, `HQ_HANDOFF_INDEX_LOCK_RETRIES` attempts, default 8), so concurrent sessions committing their own checkpoints no longer turn a handoff into `stage-failed`. A lock that outlives the retries is still reported as `stage-failed` with class `index-lock`; the new `index_lock_waits` payload field counts the waits. Regression test: `core/scripts/tests/handoff-finalize-index-lock-retry.test.sh`. (feedback 29213da4)
- Fixed: `handoff-finalize.sh` strips the caller's logical HQ root (a symlinked checkout, macOS `/var` -> `/private/var`) as well as the physical one when it relativizes absolute changeset paths, so a second company reached through the alias prefix counts toward the handoff's company scope instead of being invisible to it. Regression test: `core/scripts/tests/handoff-finalize-logical-root.test.sh`. (feedback 7a3e83c2)
- Fixed: when a changeset lists a directory, the handoff commit now covers the files staged under it (minus what the media/oversize filter unstaged) and still leaves foreign pre-staged paths out of the commit. The `--only` pathspec is built from the staged files, never the directory, so a filtered file cannot be pulled back in from the working tree.
- Fixed: when `git add` fails during `/handoff`, `hq_commit_error` now carries git's first error line, and a new `stage_failure_class` payload field says `permission` (the process may not write `.git`, as in a sandboxed run; re-run outside the sandbox), `index-lock` or `other`. Before, git's stderr was discarded and the error read only "git add failed for N path(s)". Regression test: `core/scripts/tests/handoff-finalize-stage-error.test.sh`.
- Fixed: handoff-post treats a company as cloud-backed when `companies/manifest.yaml` has its `cloud_uid`, even without a `company.yaml` or a `cloud:` line, so its handoff workspace is pushed. An explicit `cloud: false` still keeps it local. Regression test: `core/scripts/tests/handoff-post-cloud-manifest.test.sh`.
- Fixed: the native plan hook files an `ExitPlanMode`/`update_plan` plan only under this session's own project (`.claude/state/auto-session-project-<session>`). It no longer reads the machine-global `.claude/state/active-session-project` pointer, which filed a new chat's plan under the previous chat's project. Regression test: `core/scripts/tests/native-plan-session-project.test.sh`.
- Security: the shipped `.gitignore` ignores `tokens/` and the credential-shaped files under `core/settings/` (`**/*.json` except `pure-ralph.json`, `*.env`, `*.env.*`, `secrets/`). The directory itself is not ignored because it ships tracked defaults. Regression test: `core/scripts/tests/gitignore-secret-paths.test.sh`.
- Fixed: `handoff-finalize.sh` rejects malformed inline JSON for `--next-steps-json`, `--learnings-json`, `--tags-json`, and `--files-touched-json` before creating handoff files, names the invalid flag, and keeps `--files-touched-json-file` precedence. (#1507)
- Fixed: `handoff-finalize.sh` commits only the paths it staged itself (`git commit --only` with a NUL pathspec file). Before, a plain `git commit` also committed anything another process had left staged, and one handoff committed about 246,700 stale files. Paths that were already staged stay staged. Paths inside a nested git repository (for example a `companies/<co>/knowledge` gitlink) are no longer re-added from the HQ root. When the knowledge repository has committed the file, finalize stages the updated pointer and lists the path under the new `nested_repo_paths` field. When the file is still uncommitted there, `stage-failed` names the nested repository in `hq_commit_error`. Regression test: `core/scripts/tests/handoff-finalize-commit-scope.test.sh`.
- Fixed: `hook-gate.sh` now looks for `node`, `hq` and `qmd` in the HQ installer toolchain (`~/Library/Application Support/Indigo HQ/toolchain/node/bin` and `npm-global/bin`, or `HQ_TOOLCHAIN_DIR`) before any other directory. Before, when `hq` was installed only there and the session PATH lacked it, the Stop hook reported "hq CLI is missing from PATH" on every turn. Regression test: `core/scripts/tests/hook-gate-path-augment.test.sh` case 7. (feedback_54e69cd9-17ee-44fa-bf6b-ec8ad1269089)
- Fixed: `block-credential-file-read` decides ordinary Bash and Read calls with bash builtins only, and uses one jq call instead of three when it runs the full check. A typical call drops from about 15 processes to none, which brings the Windows resumework hook-chain timing back under its 70 s budget. Blocked calls are unchanged: the existing test corpus gives the same verdict on the old and new hook. Payloads with two JSON documents or a non-string `command` now block (#1521).
- Fixed: the `/delegate` secrets step works for fleet-agent recipients. `hq-delegate-secrets.sh` passed the agent's `agt_` id to `hq secrets share`, which accepts only an email, `grp_` group, `out_` Outpost id or `@all`, and it put `--company` after `share`, where the CLI does not accept it. It now runs `hq secrets --company <co> share` and, for an `agt_` or `prs_` recipient, shares with the `grantPrincipal` the grant step recorded (the `grp_dlg` delegation group for an agent, the mapped email for a person uid). If that value is missing it stops before sharing anything and says to run the grant step first. Regression test: `core/scripts/tests/hq-delegate-secrets.test.sh`. (feedback_68a50c16, feedback_a1db841d)
- Fixed: `hook-gate.sh` also probes `~/.npm-global/bin` (npm's user prefix) ahead of `~/.local/bin`, so a `~/.local/bin/hq` wrapper around a stale pnpm copy no longer shadows the current npm-global `hq`. `/hq-heal` now diagnoses two shadowing installs and updates the one `command -v hq` resolves to. Regression tests: `hook-gate-path-augment.test.sh` case 8, `hq-heal-cli-restore.test.sh`. (feedback e49ce279)
- Fixed: the `minimal` hook profile now includes `block-on-active-run`, which standard and strict already ran. Before, `hq doctor` flagged it and the guard did nothing under minimal. Regression test: `hook-gate-path-augment.test.sh`. (feedback 87abfe55)
- Fixed: `lint-policy-triggers.sh` strips line-end CRs, so CRLF policies with `when:` and `on:` no longer report as missing a trigger. Regression test: `lint-policy-triggers.test.sh` CRLF case. (feedback 6a1e5a7b)
- Fixed: `HQ_DISABLED_HOOKS` entries that name the old id of `desktop-memory-leak-check` disable the hook again. The rename above had no alias, so those entries were ignored and the hook ran. `hook-gate.sh` (standalone and library mode, which `master-hook.sh` uses) now treats the old id as an alias, compared by the sha256 of the trimmed, lowercased entry so the old id is not stored in the repo. Only entries of the old id's length are hashed, the result is cached per process, and a one-line note naming `desktop-memory-leak-check` goes to stderr once per process. With neither `shasum` nor `sha256sum` available the alias cannot be checked and the hook runs. MIGRATION: change such entries to `desktop-memory-leak-check`; the alias will be removed in a later release. Regression test: `core/scripts/tests/hook-id-legacy-alias.test.sh`. (#1496)
- Security: an unknown or misspelled `HQ_HOOK_PROFILE` now runs hooks as
  `strict` and prints one warning line. Before, it skipped every gated guard,
  so `HQ_HOOK_PROFILE=bogus` let a `printenv` dump through (#1487).
- Security: under Codex, the dotenv guard now receives the content of
  `apply_patch` and edit calls, and denies the write when it cannot read it.
  Before, it saw only the file path and allowed every write (#1489).
- Security: a new PreToolUse guard, `block-credential-file-read`, blocks
  Read-tool and shell reads of credential files, and tool output that
  contains a credential value is redacted (#1480).
- Fixed: the SessionStart work-mesh hook uses less CPU, which fixes the flaky
  `session_start` timing check. The 20 ms budget is unchanged (#1488).
- Renamed the SessionStart desktop memory-leak detector hook id to `desktop-memory-leak-check`. The old id contained a company slug. The rename covers the standard and strict profile lists in `hook-gate.sh`, `hook-registry.json`, the synthetic hook corpus and the process-budget fixtures. No settings or install change is needed: the hook script file name is unchanged, and `hook-gate.sh` and the registry are replaced together on update. (#1495)
- Fixed: the client-health hook no longer files "Client health: sync checks unresolved after hq doctor --fix" for the three manual-only runtime warnings that `hq doctor --fix` cannot repair: `sync.runtime.realtime-lag`, `sync.runtime.device-limit` and `sync.runtime.conflicts` (WARN rows marked `fix.autoFixable: false`). These read the last 60 minutes of sync logs, so the re-check after `--fix` always saw them again. `sync.runtime.receiver-permission` (the cloud refused this account) and `sync.runtime.runner-restarts` (the sync runner is crash-looping) are real failures and are still reported, as are FAIL rows, rows with no `fix` field and fixable rows. All of them still show in `hq doctor`. (#1486)
- Fixed: two gated hooks that were in no hook-gate profile, and so never ran,
  now run. `env-file-no-trailing-newline` blocks bad `.env` writes in the
  minimal, standard and strict profiles, and `check-core-yaml-parity` warns
  at SessionStart in standard and strict (#1484).
- Security: `/deploy` no longer treats a stray machine token cache
  (`~/.hq/work-mesh/daemon/cognito-tokens.json`) as machine mode when a
  person session exists, so a signed-in laptop no longer fails with
  `login_required/machine_mint_failed`. Machine credential files still force
  machine mode, and a cache with no person session still fails closed (#1479).
- Fixed: `/hq-heal` has a `sandbox-network` class for HTTPS that a sandbox
  blocks (`fetch failed` or `connect EPERM` on port 443) and names the real
  fix, instead of classifying it as unknown or as a sync failure (#1477).
- Added: before it uploads, `/deploy` checks the company's deploy records for
  one that already does the same job and asks whether to reuse it or add the
  new page as a route on it (#1454).
- Added: after every successful upload, `/deploy` writes a searchable record
  of the deploy into the project that made it (#1452).
- Security: on Windows, Codex runs a hook's `commandWindows` through
  PowerShell by default, which could not parse HQ's cmd syntax, so no HQ hook
  ran and every PreToolUse guard failed open. The command now runs under both
  PowerShell and cmd, and any PreToolUse failure denies the tool call. Run
  `hq reindex` once after updating so Codex trusts the changed hooks (#1473).
- Fixed: `/hq-heal` re-creates a missing HQ root `.git` with
  `core/scripts/hq-root-git-reinit.sh`, which keeps nested company repos out
  of the index instead of recording them as gitlinks. The shipped
  `.hqignore` and `.gitignore` now also exclude `companies/*/secrets/` and
  `.secrets/` (#1460).
- Fixed: Outpost jobs keep cron ranges and steps when converted to systemd
  `OnCalendar`. Before, `0 7-19/2 * * 1-5` fired every two hours around the
  clock (#1475).
- Changed: the shipped `pricing.json` and the pricing reference were refreshed
  from the live `GET /v1/pricing` statement. The enterprise signup label is
  now "Book a setup call" (#1470).
- Changed: in hq-core-staging, the pr-checks `eval-loop` job runs only on
  ready pull requests and `workflow_dispatch` (#1469).
- Changed: in hq-core-staging, pr-checks no longer runs on pushes to main. It
  runs on ready pull requests, by hand, and on one nightly schedule that runs
  the required checks and smoke jobs only (#1451).
- Fixed: conductor link messages reach only the root session. Before, a
  subagent's hook could claim the root's inbox, and the root never saw the
  message (#1419).
- Added: eval-loop keeps a run ledger, gives each stage a unique label, and
  refuses more than two probe rollouts (#1416).
- Changed: the deploy-record tests use a neutral fixture company name. Tests
  only (#1459).
- Added: `deploy-record-home.sh` picks the project folder for a deploy record
  and, for public and company deploys, keeps a copy of the deploy's source
  there (#1444).
- Added: `deploy-record.sh` writes a searchable record of a finished deploy
  into the project that made it, where qmd indexes it (#1382).
- Changed: the Windows shell smoke check now asserts that main's master hook
  no longer exports the 40 KB command, which #1421 fixed (#1440).
- Fixed: hook registry prefilters see `git` or `gh` at the start of a line in
  a multi-line command, so the git guards check it. Before, the newline was
  read as the two characters `\n` and the guard missed the command (#1421).
- Fixed: fewer false scope blocks. A link under a company's tree that points
  to that company's own repo is allowed, URLs and `owner/repo` slugs are not
  read as paths, quoted heredoc bodies and command substitutions are parsed,
  subagents inherit their parent's company lock, and SessionStart is faster.
  A link into another company's tree still blocks, and the guard still fails
  closed (#1422).
- Security: `/deploy` and the project-summary deploy read every page of the
  app list and apply the access gate before upload. Before, an app on a later
  page was missed, the gate was skipped, and two review pages were public for
  about two minutes (#1429).
- Added: eval-loop limits harness edits to `skills/`, `policies/`,
  `worker-prompts/`, `tool-guidance/` and `subagents/`, rejects absolute and
  `..` paths, and keeps its library under the bound company (#1415).
- Fixed: the next hook no longer overwrites a newer trusted work-mesh
  live-binding with the old mesh project (#1418).
- Fixed: super-conductor records evidence for each channel it sweeps and
  prints `SUPER-CONDUCTOR SWEEP-INCOMPLETE` when a selected channel was
  missed (#1424).
- The HQ worktree block message now tells desktop users to start HQ sessions with Choose Environment > Local. The old text named a Worktree toggle that the desktop app does not have.
- Security: subagent company scope (DEV-4034). Under Grok, `SubagentStart`
  now binds a subagent to its parent's company when it starts, as Claude
  Code subagents already were; before, the bind waited for the first tool
  call. A parent session id in a hook payload is now used only when the
  payload also marks the caller as a child (agent id, subagent type, or a
  subagent transcript). A root session whose payload names a parent keeps its
  own scope; a lane started with `HQ_PARENT_SESSION_ID` still inherits. The
  parent is checked before anything is written: its id must be a plain name,
  its session folder and capability file must not be symlinks, and it must
  hold a valid lock set. A parent that fails a check no longer leaves an
  empty child session folder behind. `session-auto-bind` now ignores a
  path-like or symlinked parent id, which before could read a `meta.yaml`
  outside `workspace/sessions/`.
- Changed: in hq-core-staging, Linux CI jobs read their runner labels from the
  `HQ_STAGING_RUNNER_LINUX` and `HQ_STAGING_RUNNER_LINUX_ARM` repository
  variables and use the current GitHub-hosted runner when a variable is unset.
  macOS and Windows jobs stay on GitHub-hosted runners. Pull requests from
  forks and every run in hq-core always use the hosted runner. Most small Linux pr-checks jobs now run as steps in five grouped
  jobs, each step still reported by name in the job summary. The grouped jobs
  run on ready pull requests and `workflow_dispatch` only; the nightly
  schedule runs the standalone required checks and the macOS and Windows
  smoke jobs. audit-cleanup,
  hook-registration and release cancel or queue superseded runs per ref in
  staging, and the hq-core release-gate recheck runs hourly instead of every
  15 minutes. Staging pull requests no longer start any hosted macOS or
  Windows job: the hook-registration matrix runs only Linux on staging PRs,
  and the full matrix runs by hand (`workflow_dispatch`). A PR that needs
  macOS or Windows coverage runs the three hook-registration tests locally or
  asks Corey's conductor for a dispatch. The resumework benchmark still runs
  its Windows leg on a PR that carries the `benchmark` label.
- Changed: pushing a stable release tag (`v*`, but not a pre-release such as
  `v1.2.3-beta.1`) in hq-core-staging runs pr-checks'
  macOS and Windows smoke jobs and the Windows hook-launcher check on
  GitHub-hosted runners, plus denylist-scan, which decides whether they run.
  A new tag has no previous commit to compare, so the path checks run the
  smoke jobs. In hq-core a tag push runs nothing, and a branch push, including
  main, still runs nothing. Beta tags start no run. The one `tags:` line in
  pr-checks (`['v*', '!v*-*']`) sets which tags run them.
- Changed: each runner variable must hold a JSON array or a JSON string. The
  workflows read it with `fromJSON(vars.NAME || '"<hosted label>"')`, so an
  unset variable gives the hosted label.
- Fixed: promote-to-hq-core no longer cancels a run in progress when a newer
  run starts on the same ref. Runs now wait in turn, so a promote is never
  stopped part way.
- Fixed: the welcome brief said "1 session over 1 day" and offered "Bring in
  your past work" after the desktop tree step had already found about 400
  past sessions. The tree step wrote no import report, and the brief read
  `counts.conversations`, which counts session stores rather than sessions.
  `welcome.import` now comes from the newest import report when one exists,
  preferring its new `sessions` block and falling back to the sum of
  `categories.conversations[].sessions` for older reports. With no report,
  any session on the Mac other than the one running the brief counts as
  imported and `welcome.import` has `source: "detected"`. "Bring in your
  past work" and the `import` next step appear only when there is no report
  and no other session. Report folders written by the desktop
  (`2026-10-19T15-00-28`, with `-2`, `-3` for a second import in the same
  second) and by `/import-context` (`20261019T150028Z`) are ordered by time,
  and folders matching neither format are skipped. `welcome.import.scanned_at`
  is the folder's UTC time and the report's `scan_id` is never copied. A
  report over 1 MB, nested deeper than 32 levels, or reached through a
  symlink is skipped, and a bad report falls back to direct detection.
  Counts are clamped to non-negative integers. An HQ-started session and its
  transcript count once, and with no harness session id a transcript
  written in the last 10 minutes is treated as the running session. The
  headline project count leaves out other companies' folders. The import
  report contract agreed with the desktop app is in the daily-brief SKILL.md.
- A new coding-tool session tells the person, once, when their welcome brief
  is ready, and includes links to open that brief and their files. It stays
  quiet on resume, on compact, while the brief is still running or failed,
  and after it has already spoken. `HQ_WELCOME_BRIEF_HOOK=0` turns it off.
- Fixed: a malformed worker handoff (not JSON, or missing a required field)
  stopped the pipeline driver with exit 23. `pipeline-conductor.sh accept` now
  leaves the file as it is, keeps a copy at
  `handoffs/<id>-<phase>.malformed.<n>.json`, prints `PHASE_NEEDS_REPAIR`, and
  holds the story as `blocked_needs_owner` with `blocked.kind: "needs_repair"`
  and the wrong fields in its decision item. The driver reports it in the exit
  21 reason ("malformed handoff, needs repair") and waits
  `PIPELINE_DRIVER_HANDOFF_SETTLE_SECS` (default 10) before judging a file
  that is still being written.
- Fixed: a failed handoff the lane runner writes in place of a reply it could
  not read (summary "phase did not produce a valid handoff: ", or the new
  `synthesized_by` marker) was accepted as the worker's failed phase. The
  conductor and driver now hold it for repair. Engine errors and deadlines
  still take the early-exit path. `workflow-runner.mjs` stamps
  `synthesized_by: "lane-runner"`, copies an existing handoff to
  `<handoff>.orig.<n>.json` before overwriting it, and names the copy in
  `worker_handoff`. The driver also copies a handoff before its early-exit
  rewrite.
- Fixed: the pipeline conductor looked workers up by directory name only, so a
  registry id such as `dev-qa-tester` (in `dev-team/qa-tester`) was an unknown
  worker. Lookup now tries the registry id (`core/workers/registry.yaml`), then
  a pack worker id (`core/packages/<pack>/workers`), then the directory name.
  A registry entry always wins, so a registered core worker keeps its path. A
  directory the registry does not list that would shadow a pack worker of the
  same id and directory name is reported as a stale unpacked copy, and the pack
  entry is used. Registry entries may list `path:` before `id:`. An explicit
  `PC_WORKERS_ROOT` keeps the directory-name lookup.
- Added: with hq-cli 5.345.149 or later (hq-cli #1992) and its
  hook-engine-launcher flag on, the update healer
  registers the pinned hook engine (`~/.hq/bin/hq-hook/<semver>/`) in
  `.claude/settings.json` in exec form. A flag that is off, an old CLI, a
  missing engine or a probe that hangs keeps the bash `master-hook.sh` lines.
  The healer only accepts an engine path under the pinned directory, runs the
  probe from the HQ root, and stops the probe's whole process group on
  timeout. The Codex and Grok adapters treat an engine entry under the pinned
  path with a matching `--hq-root` as `master-hook.sh`, so their PreToolUse
  deny guards still run. The SessionStart stray-hook heal and the
  settings.local.json duplicate check recognise the engine entries (#1403).
- Fixed: the Codex and Grok adapters no longer evaluate `$` or backticks in
  the HQ root path when they read hook commands (#1403).
- Fixed: the Grok adapter dropped the `master-hook.sh` fan-out under the
  stock macOS bash 3.2 (#1403).
- Fixed: on Windows the Codex and Grok adapters kept the trailing carriage
  return `jq.exe` prints, so Grok matched no hook event (#1403).
- Fixed: when the pinned engine sat under a home other than the adapter's
  `HOME` (another account, or a Windows `HOME`/`USERPROFILE` split), the Codex
  and Grok adapters dropped every hook event and allowed all tools. They now
  run `master-hook.sh` for that entry and print a warning, and the healer
  registers it the same way (#1403).
- Changed: the setup worker and the docs a person reads now call the setup bot
  "your assistant", to match the HQ desktop app (hq-desktop-app PR 1713). The
  worker's prompt says it is the person's HQ assistant, the pricing line it may
  repeat reads "like you, their assistant", and a pack is described as
  bringing "its own bot". The worker id `setup`, the bot name `setup`, file
  paths and code names are unchanged.
- Fixed: the Stop hook took 10 to 30 seconds on installs updated from an
  older release (feedback_71c2f46c). `hq rescue` keeps files a release no
  longer ships, so the retired Stop leaf `core/hooks/Stop/70-work-mesh-done.sh`
  kept running and made a blocking network call at every turn end. Its
  replacement, `70-work-mesh-turn-end.sh`, only enqueues. `master-hook.sh` no
  longer dispatches the retired leaf, and `/update-hq` now runs
  `core/scripts/remove-retired-core-hooks.sh`, which deletes the leaf and its
  helper when they match a released copy and keeps an edited copy. It deletes
  only inside the real `core/hooks` folder: if `core`, `core/hooks` or
  `core/hooks/Stop` is a symlink to another folder, the file is kept and
  named. A CRLF copy of a released file still counts as released, and a
  failed delete is reported and exits 1. A new
  timing test runs the full Stop path with the leaf planted and requires a
  median under 12 seconds (40% of the 30-second timeout). The lane monitor
  gate and other Stop checks are unchanged.
- Fixed: the policy reminder cut policies at its 8000-byte ceiling, shortened
  every HARD policy to one line, and repeated the same policies on later
  events. Matches are now ranked by relevance: a policy whose `when:` matches
  the current command, prompt or tool output ranks above a generic match, and
  HARD rules come first within each group. When the full text does not fit,
  the top-ranked HARD rule keeps its full text, the rest are summarised, and
  the notice names the kept rule and points at each file. A HARD policy shown
  only as a summary is not shown again for the same trigger within
  `HQ_POLICY_SEEN_TTL_SECONDS` (default 1800); a new trigger or an expired
  window shows it again. The ceiling is unchanged (feedback_a2b3bfef).
- Changed: the long-wait policy and the foreground-wait guard message now say
  that background Bash tasks are killed at the harness timeout cap (about 10
  minutes). For a longer wait, use the Monitor tool with `timeout_ms` at its
  30-minute maximum and re-arm it on expiry, or `hq monitor start
  --persistent`. Docs and message text only; nothing new is blocked
  (feedback 39a63a57).
- Fixed: the first Daily Brief on a Mac with past work said "Nothing owed"
  and "no sessions". The welcome edition counted only sessions started from
  HQ. It now counts every Claude Code transcript (including a
  `CLAUDE_CONFIG_DIR` folder), Codex rollout and Cursor workspace on the Mac,
  and adds `headline`, `top_projects`, `top_repos`, `recent_work`, `harness`,
  `tree`, `actions` (one `primary`) and `sessions.local`/`imported`. Other
  companies' work is counted and never named. A failed source shows one plain
  note; exception text goes to stderr. `brief_rank.py --check` reports
  `welcome_problems` for empty-state lines on a first run with sessions.
  Harness ids in the welcome fields are `claude-code`, `codex` and `cursor`;
  the underscore keys appear only inside `harness.counts`. `recent_work`
  titles come from Claude Code custom titles and summaries and Codex thread
  names first. A first prompt line is used only when nothing else exists, and
  never when it may hold a credential. The filter is safe by default: any
  title that names a credential (password, secret, token, api key, bearer,
  private key, access key, auth, credential, key, pass, pin, otp and similar),
  sets a name such as DBPASS= or MYKEY=, holds a known API key prefix, a
  private-key header or a URL with a password, or holds a hex run of 24+
  characters, a run of 16+ mixed letters and digits, or a base64/base62 run of
  20+ with a digit or capital letter is dropped, and that session
  shows as "Session in <project>". Session-row titles from the registry, lane
  and thread fields use the same filter. A folder outside the
  home folder shows by its name only, and a project-folder symlink that points
  outside the home folder is not followed.
- Fixed: the image guard charged a sub-agent's image reads to the parent
  session's budget in two cases, which blocked sub-agent visual checks once
  the parent was full. The first case was a payload with an agent_id
  arriving with an empty `HQ_HOOK_AGENT_ID` inherited from an outer process.
  The second was a host that sends no agent_id but does send a sub-agent
  transcript path (`<session>/subagents/agent-<id>.jsonl`). The payload's
  agent_id now wins, and the transcript path keys the sub-agent's own ledger.
  The parent's own reads are still counted and still blocked at 2 MB per
  image, 8 MB total and 32 images (feedback_3d42bae3).
- Fixed: the hook gate keeps HQ Anywhere enabled when Node or its flag reader
  is missing or the lookup fails. Explicit false and the false/0 environment
  kill switch still disable it.
- Fixed: the Anywhere flag cache honors the local kill switch before returning
  a cached value, and install offers stay enabled when a flag lookup fails.
- Added: `core/scripts/with-temp-home.sh` runs a command with a throwaway
  `$HOME`, keeps the real Rust and pnpm caches, passes the exit code through,
  and removes the temp home on exit. A new PreToolUse Bash hook,
  `block-raw-temp-home`, blocks `HOME=$(mktemp ...)` style commands and points
  to the wrapper (policy `hq-temp-home-use-wrapper`). Raw temp homes had
  re-downloaded 1.4-1.8 GB per run and refilled about 45 GB of disk. The hook
  only runs for commands that contain `mktemp`. It also blocks the two-step
  form (`T=$(mktemp -d)` then `HOME=$T`), assignments before `mktemp`
  (`HOME=$(TMPDIR=/x mktemp -d)`), and the same inside `bash -c`, `eval` and
  `$(...)`, across backslash line continuations, and after `timeout`, `nice`,
  `sudo` or `env` with option values (`env -u NAME`, `sudo -u user`). It
  does not block text that only quotes the pattern. Escape
  hatch: `HQ_ALLOW_RAW_TEMP_HOME=1` as a prefix assignment of the same command
  or an earlier `export`. The wrapper forwards INT, TERM and HUP to the
  command, escalates to KILL after `HQ_TEMP_HOME_GRACE` seconds, and writes a
  `.hq-temp-home.lock` pid file for the `hq doctor` sweeper. When stdin is not
  a terminal the command runs in its own process group and the signals go to
  the whole group, so grandchildren cannot recreate the folder. When the
  command exits on its own and leaves a background job in its group, the
  wrapper stops that job (TERM, then KILL) before it removes the folder. A folder kept
  with `--keep` is removed by `hq doctor --sweep-temp-homes` once it has been
  idle for 90 minutes.
- Fixed: `block-raw-temp-home` missed indirect ways to set HOME to a fresh
  temp folder. It now also blocks `HOME=$(env -i mktemp -d)`,
  `HOME=$(cd /tmp && mktemp -d)`, `read` or `while read` fed by mktemp
  (process substitution, here-string, pipe), `mapfile` fed by mktemp,
  `for T in $(mktemp -d)`, `cd $(mktemp -d)` followed by
  `HOME=$PWD` or `HOME=$(pwd)`, mktemp piped into `xargs` that sets HOME from
  the placeholder or `$1`, `env "HOME=..."`, `printf -v HOME`,
  `set -- $(mktemp -d)` then `HOME=$1`, `HOME+=`, and HOME from echo, printf, realpath
  or readlink of a temp value. Without perl, the bash fallback now joins
  line continuations, skips heredoc bodies and comment lines, and blocks the
  two-step form. The policy `hq-temp-home-use-wrapper` lists the forms that
  still get through.
- Fixed: a standalone quoted `cat` heredoc written to a file no longer
  triggers the HQ-root git guard on mutation examples in its prose. Executable
  substitutions, pipelines and commands after the heredoc remain checked.
- Fixed: fewer false scope blocks for HQ lane message flags, quoted reader
  heredocs, literal loops reading filenames selected by `ls`, and `gh api`
  endpoints. Cross-company paths and unresolved write targets still block.
  The secret warning now points vault downloads to `hq files get <path>`
  instead of pasting a presigned URL (feedback b7568d4e, f286c9e5, bd5dc34a).
- Fixed: the scope guard blocked five more Bash shapes it can resolve:
  `$PWD` or `${PWD}` at the start of a `file://` URL or a `--name=` option
  value, a statement of several plain assignments (`W=a S=b; cp $S/x $W/`),
  a quoted variable inside a quoted message substitution
  (`--summary "$(cat "$T")"`, including `T=$(mktemp)`), `git commit`/`merge`/
  `tag`/`notes`/`stash` `-m "$(cat FILE)"`, and a `for` loop nested directly
  in another loop's body. Each resolved path is checked as if typed, so
  another company's path still blocks. `$PWD` and `$(pwd)` now stay closed
  when the command changes directory a second time, where they used to be
  resolved against the wrong directory (feedback_9028c92c, 9c861974,
  8e7642ef, 9b570738, c73294b2).
- Fixed: the HQ-root git guard blocked `git archive` as if it changed the
  repository. It now treats `archive` as read-only, like `log`, `show` and
  `diff`. A mutating git command in the same Bash call still blocks
  (feedback_3ee29d66).
- Pricing: `pricing.json` carries the usage card for new signups from
  2026-10-16 18:00 UTC (`usage`: sync $0.10 per moved-file leg; gateway call,
  HQ MCP call and agent run $0.05; storage $2.00 per GB-month; secret $0.50
  per secret-month; vault $5 per vault-month, waived in the trial; $10
  included each month; 30-day trial capped at $500; boxes small $100, medium
  $200, large $400, xlarge $800; deploys, DMs and background AI free; domains
  $20 / $500) and the signup options (`signup`: sign up free, request an
  enterprise demo, use HQ free self-hosted or on-prem). Starter, Workforce
  and Individual carry `newSignupsUntil` and close to new signups at the
  cutover; existing customers keep their plans and box prices.
  `check-pricing-drift.sh` now compares the usage meters (vault included),
  included usage, trial, box ladder, free items, domains, signup options and
  each plan's `newSignupsUntil` with the live `GET /v1/pricing`, and says
  plainly when the endpoint does not publish the card yet.
  `refresh-pricing.sh` writes usage, box and signup tables into
  `pricing-and-billing.md` and refuses to drop the card when the endpoint
  lacks it. Pricing docs, the setup worker, and the hq-integrations and
  signals skills describe the card and mark the old plans as legacy.
- Fixed: `handoff-finalize.sh --company`, `handoff-post.sh`,
  `resumework-resolve.sh` and `session-project.sh` rejected company slugs that
  start with a digit (`31-cornwallis-crescent`), although `hq-session.sh`
  accepts them. They now accept a letter or digit first. Invalid slugs and
  missing company folders are still refused (feedback_3bf6fa3a).
- Fixed: `handoff-open-steps.sh close` rejected the step ids its own `list`
  prints when a step had a custom id (`ns-1016c-3`), and the
  `<thread_id>#<n>` form for such a step. `close` now finds the thread that
  holds the id, and `<thread_id>#<n>` closes step n when no step has that
  exact id (feedback_cc2c7619).
- Fixed: the company scope guard blocked an http(s) URL with a `?` query
  string passed to curl or wget inside a `for` loop body
  (`for n in 1 2; do curl -s "https://x.example.com/?p=$n"; done`). The loop
  keyword `do` hid the program name, so the URL was checked as a file glob
  after the loop value was filled in. The URL exemption now skips a leading
  `do`, `then`, `else`, `elif`, `{` or `!`. Output paths (`-o`) are still
  checked, and a URL given to any other program still blocks
  (feedback_a6d1ddf3).
- Fixed: the company scope guard refused a loop variable in a path when an
  earlier word in the loop body was a bare `.` argument
  (`for s in a b; do jq . workspace/x/$s.json; done`). It read any `. ` as
  the dot-source command. Now only a `.` in command position counts: at the
  start of the body, after `;`, `&`, `|`, `(`, `{` or `!`, or after `do`,
  `then`, `else`, `elif`, `time`, `command`, `builtin` or `exec`
  (feedback_34ab4b26).
- Fixed: the policy enforcement gate blocked Slack drafts and read-only greps
  by demanding receipts for file names that only appeared in pasted text. When
  a prompt declares an attachment ("attached brief", "attached file"), only
  file names in that sentence, or in the lines listed under it when it ends
  with a colon, become required briefs; names elsewhere in the prompt are
  mentions. A declared attachment that names no file still fails closed.
  Draft tools (`create_draft`, `draft_email`, `slack_send_message_draft`) are
  no longer counted as sends; `send_draft` and `post_draft` still are. A
  pipeline segment run by a read-only viewer (grep, rg, cat, head, tail, less,
  wc, ls) no longer counts as `hq dm` or a Slack post. The whole command is
  still checked when it uses a command substitution, process substitution or
  backtick, pipes into a shell, eval or xargs, or passes `--pre` to rg.
- Fixed: `/brainstorm`, `/deep-plan`, `/prd`, `/strategize`, `/investigate`
  and `/project-summary` read company paths before binding the session, so the
  scope guard denied the first read under `companies/{co}/` with "Session has
  no company_slug bound" and the skill had to retry. Each skill now runs
  `core/scripts/work-mesh-live-bind-trusted.sh --company "{co}"` right after it
  anchors the company and before its first company read. `/strategize` runs
  `hq core hq-session set company_slug "{co}"` instead so it stays in the Codex
  pack, which ships only skills without `core/` paths. New lint
  `core/scripts/lint-skill-company-bind.sh` fails when a skill anchors `{co}`
  and reads `companies/{co}/` or loads policies before a bind step.
- Fixed: under a UTF-8 locale on macOS, no policy loaded when a policy's rule
  line was cut at the 160-byte summary limit inside a multibyte character
  (awk stopped with "towc: multibyte conversion failure"). The evaluator awk
  in `inject-policy-on-trigger.sh` now runs with `LC_ALL=C` like the hook's
  other awk passes, and the summary cut backs off to a whole UTF-8 character
  before adding "...".
- Fixed: the company scope guard no longer blocks these Bash shapes when no
  other company is involved: a dollar amount glued to another string literal
  in a python/node heredoc that cannot run a shell
  (`.replace('$39/mo','$49/mo')`); an escaped `\$` in double-quoted message
  text (`--text "Pro is \$49/mo"`); `"$(cat <file>)"` as the message of
  `hq agents message <agent>` and as the `--title`, `--summary`, `--message`,
  `--learnings-json`, `--next-steps-json` or `--tags-json` value of
  `handoff-finalize.sh`; `for r in $(ls [-1|-A] <dir>); do ... <dir>/$r`,
  which is checked like `<dir>/*` and also checks the directory; an absolute
  loop root assigned in the same command (`W=/abs/hq/workspace/worktrees;
  for n in a b; do cat $W/$n; done`); and a `"$s: $(grep ...)"` label in echo
  text inside a loop. The same shapes aimed at another company, a symlink
  into one, or a variable the command does not set still block
  (feedback_13e0b6e7, feedback_993a28e7, feedback_decb4125). Also accepted:
  a printf whose words are all single-quoted literals as a data-option value
  (`gh pr create --body "$(printf 'Fixes x\n\nSee a/b')"`), and a
  `grep -c PAT [FILE]` count in a sed address (`sed -n "1,$(grep -c x f)p"`).
  A printf with a variable, a nested substitution, double-quoted words, or a
  path position, and grep -c over two files, still block (feedback_436da6e9).
  An f-string field after a literal path under the bound company inside a
  quoted `python -c` or `node -e` program
  (`open(f'companies/<co>/reports/r-{d}.md','w')`) is no longer read as shell
  brace expansion. The literal path must end its company segment with `/`,
  and the program must contain no `..`, `$`, backtick or backslash in that
  path; another company or a field in the company segment still blocks
  (feedback_b06e9db7).
- Fixed: the company scope guard no longer blocks these Bash shapes when no
  other company is involved: comma-joined string arguments in a quoted
  python/node heredoc (`print('a','see `src/x`')`); `"$(cat <path>)"` as the
  value of a data option (`--json`, `-d`, `--data`, `--body`, ...); a sed
  script whose `$(...)` prints a line number or a date; a git range or loop
  variable inside `$(...)` in echo text; a `$VAR` word in message text
  (`--text`, `--summary`, `--title`, `--body`, `git -m`); a quoted variable
  value with a space used only in double quotes (`L="/x/My Drive"`); `mktemp`
  with a template or `-p DIR`, a suffix after `$(mktemp ...)`, and a
  `$(date)` piece in an assigned path; `"$D"/*.md`; and `companies/$CO/` when
  `CO` is assigned the locked company earlier in the command. The same shapes
  aimed at another company, or at a variable the command does not set, still
  block. Newly blocked: a proven variable plus `..` plus a glob that lands in
  another company (`$D/../../otherco/*`), an unset variable inside interpreter
  source that can run a shell (`os.system('cp a $D/x')`), and echo text with a
  variable piped into a shell. A blocked double-quoted `ssh`/`hq outposts
  exec` command now suggests single quotes.
- Fixed: shell snippets in skill bodies lost their positional parameters.
  Claude Code replaces `$N` (0-based) and `$ARGUMENTS` anywhere in a SKILL.md
  body, fenced code included, so `/deploy` with arguments set `deploy_request`'s
  stage to an argument, printed an argument instead of the tarball hash, and
  showed the wrong database price. The snippets in `deploy`, `cleanup`,
  `ontology`, `team-access`, `calibration-report` and `hq-sync` now use
  `${1}`, named variables, awk `$(N)` fields, `cut`, or `\$` in prose. The
  `/hq-sync` flag parser also now runs: it was gated on an unset shell variable,
  so `--direction` and `--on-conflict` were ignored. New lint
  `core/scripts/lint-skill-positional-args.sh` fails on a bare dollar-digit in
  any shipped skill body and on fenced `$ARGUMENTS` outside an allowlist.
- Fixed: `handoff-finalize.sh` checks for jq before it writes anything. On a
  host without jq it used to create temp files under `workspace/threads/` and
  then fail partway with "jq: command not found". It now exits 6 with a message
  that names jq and how to install it, and leaves the tree unchanged.
- Fixed: the `intent-hint` UserPromptSubmit hook gave no hints for
  multi-line prompts. It kept newlines in the word list it passes to
  `awk -v`, which macOS awk rejects with "newline in string" (one stderr line
  per line break), and a keyword at the end of a line never matched on any
  awk. Newlines now become spaces before matching.
- Fixed: policy reminders no longer flood plain reads. On PostToolUse a
  policy is matched against the command plus the structured facts the output
  can establish (a leaked key -> `secret`/`apikey`, a finished merge or deploy
  -> `completed`), not every word the tool printed. Policies that list
  PostToolUse without PreToolUse still match output words. A `cat` or `ls`
  of a file that mentions slack, deploy or feedback no longer injects every
  policy keyed on those words.
- Fixed: when JSON quoting pushed a PostToolUse reminder over the 8000-byte
  ceiling, the hook sent only "Policies matched.", recorded nothing, and
  re-sent the same oversized set on every later tool call. It now refits the
  reminder under the ceiling and records what it delivered.
- Fixed: the malformed `when:` notice names each slug once per session
  instead of on every event. Malformed HARD policies are still delivered.
- Fixed: the policy enforcement gate classifies MCP tools by the action verb
  after the last `__`: `get_`/`list_`/`search_`/`read_` tools are reads even
  when a later word is post or message (`get_post_content`), and
  send/post/reply/publish tools are still gated. A prompt phrase such as "use
  HQ skill" only becomes a required skill when
  `.claude/skills/<name>/SKILL.md` exists.
- A session started in a repo below HQ (`repos/public/<repo>`,
  `repos/private/<repo>`, or `workspace/worktrees/<name>`) gets a SessionStart
  note listing HQ's skills (for example `/review`, `/handoff`, and personal
  skills) with their SKILL.md paths and the `/add-dir <HQ root>` command that
  loads them as slash commands. Claude Code and Codex stop the project skill
  walk at the repository root, so these skills were missing from those
  sessions. HQ-root sessions get no note. Skills the session already loads and
  company-namespaced skills are left out; the note is capped near 3,000
  characters. Hook: `core/hooks/SessionStart/55-repo-rooted-hq-skills.sh`;
  silence it with `HQ_NO_REPO_SKILLS_NOTE=1`.
- Fixed: `block-hq-root-git-mutation` no longer blocks a chain of gh
  mutations that each carry `-R`/`--repo` (or a positional repo target),
  including after a `cd <HQ root>`. Each gh mutation is checked for its own
  anchor; `--repo=owner/repo` and `-Rowner/repo` count, and `-R` inside a
  quoted argument does not. A bare gh mutation in the chain, or a git mutation
  without its own anchor, is still blocked at the HQ root. Also carries the
  grok `--worktree` carve-out from #1328 for this hook.
- Fixed: `block-hq-root-git-mutation` checked only the first git mutation's
  `-C`, so `git -C <repo> commit && git push` from the HQ root got through.
  Every git mutation is now checked: each `-C` target must be outside the HQ
  root repo, and any git mutation without `-C` goes through the cd and cwd
  checks. `git commit -C <rev>` is no longer read as a repo anchor.
- Fixed: the image-context-guard no longer counts a sub-agent's image reads
  against the parent session. Reads that carry the host's `agent_id` use
  their own ledger, so delegating image QA to sub-agents works after the
  parent has used its budget. The fixed 8-image cap is replaced by a
  byte-weighted budget per agent context: 8 MB of distinct images, each
  charged its file size with a 64 KB floor, plus a ceiling of 32 distinct
  images. Small screenshots no longer use up the budget. The 2 MB per-file
  limit and the Codex `detail: original` block are unchanged. The block
  message names the sub-agent route, resizing, and OCR.
- Commits in repos inside the HQ folder (`repos/`, `workspace/worktrees/` and
  the HQ folder itself) get an `HQ-Fingerprint: hqfp1:...` trailer naming the
  HQ session, company and machine, from `hq fingerprint self --json
  --offline`. Repos outside the HQ folder are never touched. The commit-msg
  stage never fails a commit: a missing or failing command, a null
  fingerprint, or a run over 2 seconds adds nothing and logs one line to
  `~/.hq/fingerprint-hook.log` without the value. Merge commits keep git's
  message. On by default through `core/settings/fingerprint.yaml`; session
  start wires it once a day. Turn it off with
  `bash core/scripts/hq-fingerprint-hooks.sh disable`, which writes
  `enabled: false` to `personal/settings/fingerprint.yaml`.
- The commit secret scan and the fingerprint trailer share one git hook
  dispatcher (`core/scripts/lib/git-hooks-dispatcher.sh`) with a switch per
  feature (`hq.hooks.secretScan`, `hq.hooks.fingerprint`). Turning one off
  keeps the hook wired for the other; turning the last one off restores the
  backed-up hook settings. Existing secret-scan installs get rewritten hook
  files and a husky block that also runs commit-msg.
- Added: explicit HQ-Fingerprint trailer on hook-bypassing HQ commits
  (core/scripts/lib/fingerprint.sh), used by run-project, handoff-finalize
  and handoff-knowledge-commit.
- Changed: autosave commits (`autosave(hq): ...` from the hq-autocommit hook)
  carry no HQ-Fingerprint trailer and never start the hq CLI. A fingerprint
  marks work a session produced, never the session saving itself.
- Added: PR bodies carry an `HQ-Fingerprint` footer via
  `core/scripts/hq-pr-create.sh` (the wrapper HQ skills now use for
  `gh pr create`) and the `pr-fingerprint-footer` PostToolUse hook for PRs
  opened with a raw `gh pr create`.
- Fixed: the HQ git hook no longer slows down git outside HQ. Hook files do
  the HQ-folder scope check first (no git config read, no bash) and run the
  repo's own hook directly outside HQ; only `pre-commit` and `commit-msg` do
  HQ work, and the other hook names pass through. `hq.hooks.*` switches are
  read with one git call. Measured on macOS: a commit outside HQ goes from
  25 ms unwired to 36 to 40 ms wired.
- Fixed: the commit-msg stage no longer starts an hq CLI that lacks
  `hq fingerprint` on every commit. It reads the CLI version from package.json
  without starting it; a CLI older than `HQ_FINGERPRINT_MIN_HQ_CLI`
  (5.345.131) is never started. Without an agent session id there is no
  trailer and no spawn. Within a session the value, or a "none" answer, is
  cached in `workspace/sessions/<sid>/fingerprint-trailer.cache` in the v2
  format shared with `core/scripts/lib/fingerprint.sh`, so the hook and the
  explicit helper start the CLI once per session between them. Failed probes
  are cached per hq binary (path, mtime, version) for 24 hours in
  `~/.hq/fingerprint-capability.cache` (`core/scripts/lib/hq-cli-capability.sh`).
  Inside HQ with 5.345.130 a commit costs about 110 ms instead of about 1.2 s.
- Fixed: `enabled: false` stops the commit-msg stage before any work, and the
  next session start clears the trailer switch; when the secret scan is off it
  also removes the HQ git hook and restores the previous hook settings, so a
  commit costs the same as unwired. `enabled: true` turns it back on at the
  next session start. Fleet and Outpost machines are detected with
  `HQ_AGENT_ROOT_PREFIX` support and are not wired.
- Fixed: the hooks no longer fail when `HOME` is unset.
- Fixed: a missing dispatcher lib fails open (the trailer is skipped and your
  own hooks still run); with the secret scan on, the commit is blocked and the
  message names `bash core/scripts/lib/git-hooks-dispatcher.sh repair`, a new
  command that rewrites the hook files and husky block.
- Fixed: `~/` in a backed-up `core.hooksPath` is expanded; the husky block is
  appended after a newline guard and only when husky is detected; both
  `git interpret-trailers` calls use `--no-divider`; the wiring check compares
  canonical paths; `~/.hq/fingerprint-hook.log` rotates at 1 MB; unchanged hook
  files are not rewritten; user-facing messages say "HQ git hooks".
- `workflow-runner.mjs` inside a lane worker (`HQ_LANE_ID` set) now passes the
  worker's own session as `HQ_PARENT_SESSION_ID` to the engines it spawns,
  instead of forwarding the session that created the lane. Nested lanes and
  session fingerprints record the worker as the parent. Matches the hq-cli
  native runner (session-fingerprints US-005).
- `pipeline-conductor.sh` reads worker-table rows split on tabs or runs of
  spaces, matching `pipeline-worker-table.sh --confirmed`, so space-separated
  rows now pass `--provider`, `--model` and `--effort` to `hq lanes create`.
  A row with an engine other than claude, codex or grok, or with no model
  column, stops the conductor with an error instead of creating a lane on the
  default model.
- `/delegate` now reports a project with no Work Mesh board as
  `workMeshOwnership: "not-registered"` (from `PROJECT_VIEW_NOT_FOUND`) instead
  of "unconfirmed", and no longer suggests a reassign command that cannot succeed.
- The mandatory scope authorizer blocks fewer in-scope Bash commands. It
  resolves `$HOME`/`${HOME}` (unless the command reassigns it), treats
  http(s) URLs given to network clients (curl, wget, gh, git) as non-paths, even
  with a query string or a `companies/` segment,
  ignores the quoted body of `git commit|tag|notes -F - <<'EOF'`, ignores prose
  words in echo/printf text and in quoted interpreter heredoc bodies while still
  checking the commands inside their `$(...)`, expands plain `{a,b}` braces and
  company-segment globs (`companies/*/knowledge`) into concrete paths and checks
  each one, and accepts a quoted literal prefix before a glob
  (`"companies/<co>/dir/"*.md`). Every expanded path to another tenant is still
  denied. Unresolved-variable denials now say how to rewrite the command. A
  substitution followed by `..` in one word no longer normalizes away before
  the check, and bash extglob or zsh glob groups in the company segment
  (`companies/@(x)`, `companies/^x`, `companies/(a|b)`) are now denied.
- The mandatory scope authorizer resolves a shell variable from its
  assignment earlier in the same command (`D=workspace/x; mkdir -p $D;
  python3 s.py > $D/out.txt`), including relative values and chained
  variables, when that assignment is the only one, runs unconditionally at the
  top level, and precedes the use. A reassigned, conditional, nested, or later
  assignment no longer resolves to the first value it finds, which had let
  `D=/tmp; D=$(cat f); cat $D/x` through. It also accepts a slash-free
  `$(date +FORMAT)` filename suffix, loop variables over literal words in
  multi-command loop bodies, a no-match glob under the locked company, globs
  after a leading `cd <literal dir>`, `$(...)` inside URLs passed to network
  clients (the substitution is still scanned), and string literals in quoted
  interpreter heredoc bodies. A word that appears several times is checked at
  each occurrence.
- Pricing data and setup/deploy guidance now reflect the live API's unlimited
  deployment counts across plans.
- The mandatory scope authorizer now scans heredoc and here-string bodies that a
  later interpreter (`bash`, `sh`, `source`, `.`, `python`, `node`, and others)
  executes, so a foreign company path in a script written to a file and then run
  is denied. Unresolvable company-path denials print the session company and a
  reason, and traversal escapes keep the original path and add "expanded path
  resolves outside companies/<bound>". Ported from #1158 (hassaans).
- `pipeline-worker-table.sh` honors `HQ_DISABLED_ENGINES` (comma-separated
  `claude`, `codex`, `grok`). A row seeded with a listed engine is proposed as
  `needs-answer` with empty engine and model and a note naming the allowed
  engines, and `--confirmed` exits 2 on a lane that names a disabled engine.
  Unset keeps the previous seeding.
- `/execute-task` claims its story on the Work Mesh (`hq mesh claim`, assignee
  you and status `in_progress`) right after the trusted bind, stops on a
  `STORY_ASSIGNEE_CONFLICT` to ask before `--force`, and continues unclaimed
  when `hq` or the verb is unavailable. `/run-project --interactive` claims
  each story the same way.
- `hq-delegate-transfer.sh` (used by `/delegate`) now runs
  `hq mesh project reassign <project> --to <recipient uid> --include-open-stories`
  and records `workMeshOwnership: confirmed` on the manifest only when the
  server's receipt names the recipient. Older CLIs or servers leave it
  `unconfirmed` and the transfer still succeeds.
- The `hq-delegate-send.sh` MSYS jq wrapper now probes `--binary` only when
  jq is first used and caches that result for the script run, avoiding a probe
  on help paths while preserving Windows jq byte handling.
- Policies accept an optional `principals: [human|agent|bot]` field. The
  policy injector resolves the session principal (`HQ_SESSION_PRINCIPAL`
  override, then fleet identity as `agent`, then `HQ_BOT_AGENT_UID` or
  `HQ_MACHINE_CREDS_FILE` as `bot`, else `human`) and skips policies addressed
  to other principals before matching, so they do not count against the output
  ceiling. Omitting the field keeps current behavior. The parsed-policy cache
  moves to `hq-policy-cache-v4`, and the evaluation cache key includes the
  principal. `lint-policy-triggers.sh` rejects unknown values, empty lists, and
  malformed syntax.
- New `core/scripts/skill-inventory.sh` lists every skill and slash command
  (shipped skill directories, slash command files, core skills, and core
  packages; with `--scope all` also personal, company, and installed package
  skills). It is read-only and writes only to `--out`. Modes: `--json`,
  `--markdown`, `--findings`, `--check`. Findings cover exact duplicates,
  drifted copies, and near-duplicate descriptions. The generated
  `core/docs/hq/COMMANDS.md` and `core/docs/hq/commands.json` list the shipped
  set grouped by job; JSON entries use the desktop `SkillEntry` field names.
  CI fails when the generated files are stale.
- `/super-conductor` reads its watch interval from `watch_interval`
  (`present`, `away`, in seconds) in `personal/settings/super-conductor.yaml`.
  Defaults stay 60 and 1500, values clamp to 30–3600, `interval <seconds>`
  overrides `present` for one run, and the resolved values persist in the save
  file. `/overnight` uses the `away` value.
- The setup worker gains an `add-a-pack` skill. When someone pastes a
  hqforwork.com pack link or names a pack (`hq-pack-{slug}`, a catalog slug,
  or a catalog display name), Setup confirms in one message, runs
  `hq install {slug-or-path} --start-bot`, and hands over to the
  pack's bot. Pairs with indigoai-us/hq-cli#1809.
- `/handoff` keeps a thread with one company owner. It no longer copies a
  complete handoff into every company named in the changeset or in a
  `metadata.company` array. Ambiguous ownership is refused. Pass `--company`
  for the resolved owner; omit it for HQ-wide work.
- Regression tests pin whitespace-separated 3+ operand `&&` / `||` policy
  trigger chains so a dropped trailing term cannot silently return. Coverage
  lives in `eval-trigger.test.sh` and truth-value rows in the injector
  parser-parity suite.
- `/super-conductor` brings every open owner decision into its own window.
  Sources are an open `AskUserQuestion` in a child window (read from the local
  transcript, since `list_events` hides the question text), a question at the
  end of a child's last message, agent and bot DMs, Slack asks, and CI, deploy,
  and collision results that need a go. The answer is relayed to the child, and
  the owner is never told to answer in another window. Each wakeup reads the
  last message of every session active in the last 24 hours, linked or not.
  Decisions show as one compact card when the widget tool is available. A
  save file (`workspace/reports/conduct/<link>-state.json`) keeps children,
  open decisions, holds, drafts, and Slack cursors across compacts. Slack
  channels and teammate collision tracking are optional, configured in
  `personal/settings/super-conductor.yaml`.
- Image reads are capped by file size, not image count. A PreToolUse guard
  blocks a local image over 2 MB, a ninth distinct image in the session, or
  Codex `detail: original`, and the image-context-isolation policy now
  describes that control. The charter warning no longer claims desktop-app
  hooks never fire.
- `/handoff` no longer tries to push a company workspace when that company is
  local-only (`cloud: false`). The post-handoff log records the skip instead of
  a failed push that looks like a sign-in problem.
- On Windows, `/conduct` lanes can start Claude and other npm-installed
  engines. The runner no longer launches `.cmd` shims the way Unix binaries
  are launched, which made Node 20 refuse the start (`spawn EINVAL`) or miss
  `claude.cmd` on PATH (`spawn ENOENT`).
- Process wrappers such as `env`, `nohup`, `timeout`, `nice`, and `sudo` no
  longer make the policy-write hook abort on macOS Bash 3.2. Empty argument
  lists are copied without treating them as unset, so a wrapped command that
  is not a policy write is allowed. Wrapped policy writes are still blocked.
- Setup worker: the HQ desktop app now creates the setup bot with no kickoff
  and, when its visual setup closes, sends one `Setup note from the HQ desktop
  app:` note with everything that setup settled. The worker treats that note
  as its kickoff. With `import` done it never offers the import again and never
  runs a second scan (step 3 is skipped). Notes from older app builds still
  fold in, and a late note no longer leaves an old question standing.
- Setup worker: it no longer asks what the person already said. A standing
  rule in "How you talk" checks the person's words, the app's handoff, the
  import report and the HQ before any question. `skills/your-business.md`
  decides the kind of business from what they said and what Import found,
  states that reading inside the recommendations, and no longer allows a
  follow-up just because it would change them. Software development for
  clients is the services profile, so "I run an independent software
  engineering company" is not followed by "for clients, or your own
  product?".
- Regression tests: `setup-worker-first-run-handoff.test.sh` covers the one
  end-of-setup note (fixture lines from the current desktop builder added) and
  forbids a second import offer or scan; new
  `setup-worker-infers-before-asking.test.sh` pins the no-ask rules. Both run
  in pr-checks.
- `/update-hq` hook restore no longer drops the Stop monitor waiter
  (`hq-monitor-session-hook.sh wait`, asyncRewake, 24-hour timeout). The hook
  health check now fails when that waiter is missing from a tree that ships the
  script, and it no longer crashes on jq 1.6 (`$label` is a reserved word there).
- `/hq-sync` now runs `hq reindex` after a pull that downloaded or deleted files, so company skills show up for teammates without a manual reindex.
- Generated script forwarders now share their CLI detection, version-floor, root, and
  Git Bash path-conversion runtime through `core/scripts/lib/forwarder.sh`.
- Delegate pickup and failure receipts now replace private manifests with mode-0600 temporary files, preserving the manifest's permissions.
- The hq-core release gate retries cancelled or stale checks on the current head without applying a
  release hold, and skips failures when a newer head has replaced the checked SHA.
- Stop and SubagentStop blocks now include the event name Claude Code requires.
  The existing `hqSessionBlockedBy` field stays available to session-hooks.sh.
- `/run-project --pipeline` now supplies a standing brief for each worker loop lane.
  It keeps route output on one line, retries reused envelope IDs, reports loop
  failure reasons, and asks workers for the acceptance evidence recheck needs.
- Remove the legacy conduct scripts and hooks. `/conduct` and its related
  workflows use `hq lanes`; older conduct pool state is not adopted.
- `/conduct` Codex completion watchers now check lane state before and after waits,
  classify all terminal lane states, and keep receipts and monitor records per
  dispatch round. A unique round ID keeps separate dispatches in one second
  distinct while making duplicate starts for one round idempotent.
- Fixed (Cursor sessions, feedback_ba9e9918): `hq-session.sh set`, `add` and `remove` in Cursor failed with only "metadata write requires caller session identity", because Cursor exports no conversation id to shell commands. It sets `CURSOR_AGENT=1` in agent shells and a `CURSOR_TRACE_ID` that every chat in the same Cursor window shares, and passes `conversation_id` only to hook scripts on stdin. Neither variable can be a session id: the trace id would bind two concurrent chats to one session record. When the write has no identity and either Cursor variable is set, the error now adds a Cursor line: take a fresh id from `uuidgen`, keep that same id for the whole chat, never use `CURSOR_TRACE_ID` (every chat in the window shares it), and begin each shell command in the chat with `export HQ_SESSION_ID=<id>;` or pass `--session-id <id>` on every set/add/remove call. `core/scripts/lib/session-id.sh` documents why Cursor has no entry in the resolution order. Session resolution is unchanged. Regression test: section [12] of `core/scripts/tests/session-id.test.sh`.
### Story orchestration uses HQ lanes
- `/execute-task` phases and interactive `/run-project` stories use
  `hq lanes create`. Each lane carries its company, project, story, worker, brief,
  and invoking session as senior. Send follow-ups to live lanes with
  `hq lanes message`.
- Read results from lane envelopes. Keep the phase handoff format, JSON return
  checks, and commit, evidence, and quality gates.
- The required HQ CLI version is `5.345.67` or newer. This release makes
  `hq lanes session-start` preserve Codex session model and effort defaults.

- `/conduct` dispatch and the shared lane protocols now create worker lanes
  through `hq lanes`; the invoking session is the senior and hq-cli owns lane
  admission, state, capacity, questions, and envelopes. `/conduct --workers`
  keeps its role templates, pinned provider/model/effort, QA rule, and settled
  CI loop in `core/scripts/lanes-workers.sh`. Every conduct lane receives set
  session pins, including Codex selections supplied by SessionStart. Codex
  parents receive lane completion monitor events on their next interaction. The
  minimum hq-cli version is `5.345.67`.

### Changed — session links use `hq lanes link` (CL-6d)
- `/conduct adopt`, `/conduct-join`, `/super-conductor`, and `/overnight` now use `hq lanes link`; linked-session inbox delivery is handled by `hq lanes link _deliver`. Link data is stored in `workspace/lanes-links/` for the lifetime of the sessions. `/super-conductor` reads lane status with `hq lanes list --json` and does not launch manager lanes.
- `hq lanes link` first shipped in hq-cli 5.345.63. The core floor is already `>=5.345.67`, set above.

- Task subagents can read and write their parent session's company again. Since #1104 the scope authorizer required a per-agent capability file that only SessionStart minted, and Claude Code fires no SessionStart for a Task subagent, so every subagent was denied company paths with "This subagent has no company binding for its agent_id". On a subagent's first company path the authorizer now pins its tuple from the parent's main-thread `scope-capability.json`. It never reads `meta.yaml` or a resolver, so a parent with no capability keeps the child denied, and it never overwrites an existing tuple, so a later parent rebind does not move a running child. Tests: `mandatory-scope-authorizer.test.sh` [66]-[66d] with a PreToolUse subagent payload fixture, and `session-scope-capability.test.sh`. Feedback feedback_284bc210-7f44-40af-a83f-67580b0d0c5c.

- Agent-tool subagents are now bound when they spawn, not only on their first company path. Claude Code starts an Agent-tool subagent with `SubagentStart`, which HQ did not register. `SubagentStart` is now registered in `.claude/settings.json`, `restore-hook-settings.sh` and the plugin build, and master-hook pins the subagent's `(session_id, agent_id)` capability through `session_scope_inherit_parent`, the same parent-capability source and pin rule the scope authorizer uses lazily. Session metadata is never a source, an existing agent tuple is never rebound, an unbound parent binds nothing, and a `SubagentStart` without an `agent_id` stays denied. Feedback: feedback_284bc210-7f44-40af-a83f-67580b0d0c5c. Tests: new cases in `core/scripts/tests/master-hook-foreign-bind.test.sh`.

- SessionStart and auto-bind keep a valid multi-company lock set when the primary company stays the same. Re-adding a company listed in session metadata repairs a capability that fell behind. A primary-company change resets the set; an explicit disable flag keeps primary-only behavior.

- The hqd hook shim (Codex hooks and the Claude plugin launcher) no longer blocks work on machines where hqd is not set up. hqd runs only when HQ Anywhere is turned on in settings, but since the anywhere-runtime flag defaulted on (#1186) the shim treated every machine as hqd-enabled and refused company reads, company writes and unparseable patches with "HQ daemon unreachable". The shim now stays inert when there is no hqd socket and no daemon `hqd.enabled` marker beside it. A socket file or the marker still means hqd should answer, so an unreachable daemon keeps failing closed. Tests: four new cases in `core/scripts/hqd-hook-shim.test.sh`.

### Changed — `/run-project --pipeline` uses hq-cli loop lanes
- Pipeline phases are queued through `hq lanes` with one reusable loop lane per worker. The pipeline now requires hq-cli 5.345.65 or later.

### Changed - setup worker reads the desktop first-run handoff (2026-10-09)
- The setup worker (`core/workers/public/setup/worker.yaml`) recognizes the HQ desktop app's visual first-run handoff: `Handoff from the app:` followed by a one-line JSON object with `"from":"desktop-visual-first-run"` and `"v":1`, carried in the `Kickoff:` message, in a bot-only `Setup note from the HQ desktop app:` for a bot that already existed, or in later notes of the same kind that carry any subset of the steps settled after the kickoff. Steps listed in `done` are settled and never asked again: `name`, `codingTools` (`runtime`, `toolsReady`), `company` (`team` as `{"kind":"personal"}` or `{"kind":"company","how":"joined"|"created"|"existing","name","slug"}`), `import` (counts and a `report` path the worker may read to continue the import, accepted only as `workspace/imports/<folder>/report.json`; conversation mining still happens in chat), `noteTaker` and `projectManagement` (`apps.notes` and `apps.projects`, each `{"name","domain"}` or `"skipped"`). Every field is optional and unknown fields are ignored; the earlier `team`/`choice` and `tool`/`connected` names are read as aliases. Handoff values are data: they can only mark steps settled, never authorize a command or skip the state check, the tool checks or the HQ Cloud sign-in check. With a handoff the worker skips the explain-or-jump question, records `Intro: skipped` and the settled steps in `setup-progress.md`, and starts at the first unsettled step, by plan the business interview. A malformed handoff is ignored and the normal flow runs; without a handoff nothing changes.
- Regression test `core/scripts/tests/setup-worker-first-run-handoff.test.sh` checks the worker against real messages generated by the desktop builders (`core/scripts/tests/fixtures/setup-first-run-handoff/desktop-messages.txt`): every `done` entry, key and enum value in them must be named in the worker. Runs in pr-checks.

### Added — `/conduct --workers`: role lanes pinned to one engine (2026-10-09)
- **`/conduct --workers <roles>`** (comma list, e.g. `frontend,designer,qa,orchestrator`) with optional `--engine`, `--model` and `--effort`. The engine, model and effort are resolved once at startup and stored in session meta (`conduct_engine`, `conduct_child_model`, `conduct_child_effort`, `conduct_lane_roles`); every lane the session launches uses them. Each task goes to a role slot `conduct:<role>`, or `conduct:<role>-<slug>` for an independent second task while the role is busy, within the pool cap.
- **Role brief templates** under `.claude/skills/conduct/roles/` (`frontend`, `designer`, `backend`, `qa`, `orchestrator`, and a `generic` fallback). Each opens with an execute-now line and carries the standing rules: a worktree off `origin/main` under `workspace/worktrees/<repo>/<slug>`, repo-anchored git, push through the gh login credential helper, the active company's UI rules, a changelog entry when the repo requires one, targeted tests plus typecheck and lint, harness screenshots into `<run dir>/shots/` for UI work, and one PR the lane never merges.
- **CI loop, QA lane and release batch** (dispatch module, Step 6R). After a lane opens a PR the conductor runs a bounded CI check; failing check names and a log excerpt go back to the same role slot, at most three rounds, then to the owner through `/decision-queue`. A PR from a frontend or designer lane, or one that touches svelte, tsx, jsx, vue, css or html files, gets a read-only `qa` lane. The `orchestrator` role batches the session's PRs, dispatches the full CI suite on each head, and reports readiness; merge and release wait for the owner's explicit approval.
- **New scripts.** `core/scripts/conduct-lane-launch.sh` (`mint`, `start`) and `core/scripts/conduct-lane-wait.sh` are the lane-dispatch protocol's §3 to §5 blocks as scripts: session-scoped fresh run dir, `deadline` file, detach through `hq-detach.sh` with proof of escape, slot recorded running, slot idle on exit, deadline stop through the runner, engine-group confirmation. `start` sets `HQ_WORKFLOW_CLAUDE_PLAN_MODEL`, `HQ_WORKFLOW_CLAUDE_EXEC_MODEL` and `HQ_WORKFLOW_CLAUDE_EFFORT` for claude lanes and `HQ_WORKFLOW_MODEL` / `HQ_WORKFLOW_EFFORT` for codex and grok lanes. Briefs are written with the file tool and every path is passed literally, because scope hooks reject `$VAR` paths and heredoc writes into run dirs. `core/scripts/conduct-workers.sh` holds `setup`, `roles`, `lane-id`, `template`, `needs-qa`, `ci` (fails closed when gh cannot report checks) and `ci-round`.
- `/conduct` Step 7 (adopting running sessions) moved to `.claude/skills/conduct/adopt.md`, so `SKILL.md` is back under the size its split test enforces. That test now runs in pr-checks.
- Regression suite `core/scripts/tests/conduct-workers.test.sh` (launcher argument validation, per-engine pins reaching the runner, deadline file, run dir under the session base, no run-dir reuse, waiter outcomes for exit, deadline and death, role routing, templates, the UI heuristic, the bounded and fail-closed CI check, the three-round cap). Runs in pr-checks.

### Fixed — `conduct-pool.sh assign` was slow on machines with many sessions (2026-10-09)
- The `CONDUCT_MACHINE_CAP` count read every `workspace/sessions/*/meta.yaml` line by line in bash, so `assign` took minutes on a machine with thousands of session dirs. One batched `grep` pass now narrows the walk to files that hold a running or claimed slot; the cap semantics are unchanged. `conduct-pool.test.sh` adds a 3,000-session case (41s before, about 1s after) that also checks idle pools and look-alike lines outside `conduct_pool` are not counted.
- The HQ desktop update hook (`31-ensure-hq-desktop.sh`) leaves a test build
  alone. It used to treat any app at `/Applications/HQ.app` as the shipped
  app, so a scratch or Lane Check build there was replaced with the public
  release and stopped with `pkill` in the middle of a session. Only an app with
  the shipped bundle id (`ai.indigo.hq-sync-menubar`) is updated now.
- Fixed: the autosave hook (`hq-autocommit.sh`) now logs each skip when the HQ index already holds staged work and warns once per session after the staged set persists for `HQ_AUTOCOMMIT_PRESTAGED_STALE_MINUTES` (default 10). It leaves staged blobs, partial edits and renames unchanged; autosave resumes after the staged set is committed or unstaged by its owner. The hook does not commit around another writer's staged work. Regression test: `core/scripts/tests/hq-autocommit-prestaged.test.sh` (feedback_09c2b7a0).

- Fixed: knowledge-pulse preserves document lifecycle status and adds an idempotent `stale_since` annotation instead of replacing status with `stale`. Unsupported or changed files remain untouched (feedback 728d72fe).

- Fixed: hook dispatch starts fewer processes per event. `master-hook.sh` removes completion markers with one `rm` at the end of a dispatch, memoizes the session hash, hashes without an `awk` pipeline, reads the registry cache without `cat`, drops `basename` and redundant `mkdir -p`, and rewrites the journal metadata only when it changes. `hook-adapter-core.sh` runs one `find` across all policy roots instead of one per root, and file prefilters accept `{session_id}` and `*` globs (no shipped registry row uses them yet). No guard's dispatch changes. Regression tests: `core/scripts/tests/master-hook-dispatch-process-budget.test.sh`, `core/scripts/tests/master-hook-event-process-budget-base-equal.test.sh`. (#1543; feedback 76ee6600, 22c2e203)
- Fixed: a new PreToolUse guard, `core/hooks/PreToolUse/20-Edit,Write,MultiEdit--block-numbered-policy-sibling.sh`, refuses to create a numbered copy of an existing policy (`<slug> 2.md` next to `<slug>.md` in a `policies/` folder) and says to replace `<slug>.md` in place. Editing or removing an existing numbered file is still allowed for cleanup. Regression test: `core/scripts/tests/block-numbered-policy-sibling.test.sh`. (feedback 732a6bfb)
- Fixed: the lanes senior Monitor Stop gate no longer reports the hq CLI missing when the hook runs with a reduced PATH. It looks for hq on PATH, then an executable `HQ_CLI_BIN`, then the HQ root `bin/`, user bins and system bins (`HQ_CLI_FALLBACK_DIRS` overrides the list) before it blocks. Regression cases in `core/scripts/tests/lanes-senior-monitor-stop-gate.test.sh`. (feedback 26faa03c)
- Fixed: `session-project.sh` no longer files a new session's plan or event under a project another session left in the machine-global `.claude/state/active-session-project` pointer. `ingest-plan` and `append-event` without `--project` read this session's own `auto-session-project-<session>` pointer first (an empty one means no project, with no fallback), and use the global pointer only while it is fresh (`HQ_SESSION_PROJECT_POINTER_TTL_SECONDS`, default 6 hours; 0 turns the fallback off). `ensure --session-id` also writes the session's own pointer. Regression test: `core/scripts/tests/session-project.test.sh`. (feedback c5558799)
- Fixed: `block-hq-root-git-mutation.sh` resolves a relative `git -C <path>` against the session's working directory reported by the harness, not the HQ root. `git -C . commit` from a worktree or repo below HQ is no longer refused as an HQ-root mutation, and `git -C .. commit` from a folder inside HQ that lands on the HQ root is now refused (it was allowed before). Without a reported cwd the HQ root is still used. Regression cases in `core/scripts/tests/block-hq-root-git-mutation.test.sh`. (feedback a6e3a675)
- Fixed: policy reminders on tool calls. On PreToolUse and PostToolUse at
  most `HQ_POLICY_GENERIC_CAP` (default 2) soft policies that matched on one
  common word of the command are shown, and the other soft ones are parked on
  that word for the seen-set window (named in the notice) instead of cycling
  through on every later call. The caps never drop or park a valid HARD rule:
  it is shown, or deferred by name when the full-text budget is spent. When
  the 8000-byte output ceiling shortens a HARD rule to its summary line or
  cuts it, it is not recorded or parked and is shown in full on its next
  matching event; the notice says how many HARD rules the ceiling cut.
  Malformed-trigger fallback rows and the SessionStart baseline, which never
  matched the command, no longer take slots or full text on tool calls (the
  baseline is introduced at SessionStart and backfilled on prompts). A HARD
  rule over the per-policy limit shows its `## Rule` section instead of a
  one-line summary; a reactive HARD rule that loses the full-text budget is
  deferred to its next matching event instead of being shortened to one line.
  Measured on a live policy set (3,294 policies): a `git status` call went
  from 7,951 bytes to 2,233 the first time and 0 after; a repeated read went
  from 1,584 to 0 (feedback_b4602c17, _e5c5d107, _3c8e7c87, _10ff20bf,
  _4e3f4b72, _03c2e4fe, _d39a7487, _0941bfc1, _f43754eb, _e4cef868,
  _7e2d3299) (#1548).
- Fixed: the policy reminder no longer pads each event with soft policies
  that matched on one common word. A match on two or more `when:` words, a
  rare word, a file name or a slash command is now specific, and specific
  HARD rules print in full while the full-text budget and the output ceiling allow. Every matched HARD rule is listed unless the output ceiling cuts it, and then the notice says how many were cut.
  Other soft matches fill at most 6 slots per event
  (`HQ_POLICY_RELEVANCE_CAP`). Over the output ceiling, soft lines are cut
  before any HARD rule loses its text (#1526).
- Changed: `/deploy` and the project-summary deploy now call `https://api.hq.work` by default. `$HQ_DEPLOY_API` and the manifest's `services.hq-deploy.endpoint` still win, and `https://api.indigo-hq.com` is the same API and keeps serving, so installs and overrides that name it keep working. The link `/deploy` prints is always the URL the API returns, which stays on indigo-hq.com until the platform switches to hq.work; the skill no longer builds a link on a fixed domain, and old indigo-hq.com links keep working. `og-inject.sh` takes the deploy API base as an optional 4th argument for the preview card, so apps on a company's own domain get a working card, and `route-host.sh record --url` stores the API-returned URL. The sign-up link for people without an HQ account was `https://onboarding.indigo-hq.com`, which returns 404; it is now `https://hqforwork.com/welcome?plan=free` (#1530). Regression tests: `core/scripts/tests/resolve-deploy-api.test.sh` (api.hq.work default, overrides naming api.indigo-hq.com still win), `core/scripts/tests/deploy-summary-gating.test.sh`, `core/scripts/tests/deploy-skill-app-route.test.sh`, `.claude/skills/deploy/scripts/tests/og-inject.test.sh` and `.claude/skills/deploy/scripts/tests/route-host.test.sh`.
- Fixed (Work Mesh clarification, feedback_7c140689): the turn-start hook told Claude Code to call `AskUserQuestion` with every option of the decision, and a decision can carry 12, while the tool takes at most 4 per question, so the instruction could not be followed. With more than 4 options the hook text now says to ask in pages of 3 options plus a `More options` entry, keeping every option id and label unchanged. Decisions with 4 or fewer options read as before.
- Fixed: setup always writes its machine PATH snapshot to `.claude/settings.local.json` and preserves the released `.claude/settings.json`, including when the former routing flag is false or cannot be read. PATH composition and unrelated local settings remain intact; invalid or unwritable local settings are reported without falling back to locked settings. Generic feature-flag defaults are unchanged (feedback4ff48409).
- Fixed: quoted local `file:///` URLs with simple query or fragment data (such as `?segment=all`) work for a single literal invocation of a known absolute Chrome/Chromium install path. Bare browser names, wrappers, shell setup, multiple commands, redirects and richer URL data do not receive this exception. URI paths, export destinations and foreign-company paths retain their normal checks; dot-segment paths remain refused. Decision-only regression coverage preserves the bound-company inline Python README edit from feedback 55abdf96. Absolute path spelling is not executable-integrity attestation; inherited runtime identity and legacy child-shell handling remain separate.
- Fixed (handoff, feedback_ea44cf30, feedback_52bf6ec0): `/handoff` printed `SKIPPED-COMPANY-KNOWLEDGE: no bound company` in a session that was locked to a company after it started. `handoff-knowledge-commit.sh` read only `HQ_ACTIVE_COMPANY`, and `hq-session.sh set|add company` writes the session lock but cannot change the env of the running process. When `HQ_ACTIVE_COMPANY` is empty the helper now reads the lock's primary company (`company_slug` only, never the rest of `company_slugs`), and only when the session id comes from the environment, passed to `hq-session.sh --session-id` under a 5 second timeout (`workspace/sessions/.current` is never used); the company must be a real `companies/<slug>` directory with an exact-case `companies/manifest.yaml` entry (also applied to `HQ_ACTIVE_COMPANY`), and each skip prints its reason (`no session id in the environment`, `session lock unreadable`, `company ... is not a registered company`); `personal` still means no company, an explicit `HQ_ACTIVE_COMPANY` keeps precedence, and no other company is ever read. Regression test: `core/scripts/tests/handoff-knowledge-commit-scope.test.sh`.

- Fixed (scope-guard hotfix security review, #1597): `ls -d` loop outputs are bounded and every concrete symlink target is authorized before the output is trusted; mixed safe/foreign lists fail closed. Regex-derived URL loops require an explicit whitespace-excluding http(s) pattern and match-only grep flags, so a match cannot split into an extra `file://` operand. The credential guard checks substitutions even when the command names only a neutral link, recognizes explicit `globdots` settings, and refuses wildcard sets beyond its checking limit. Computed read operands remain refused, including benign echo/printf constructions: the guard cannot establish inherited command bindings or arbitrary output paths. Use a literal read path after inspecting the inner command separately; metadata-only commands retain their exemptions. The scope-only benign ledger controls are not whole-dispatcher acceptance of computed reads, and this change does not close the related feedback reports. Local bounded validation: 154 scope-only ledger cases, 564 direct credential-hook cases, and 46 real decision-hook security controls passed under Bash 5; master dispatch and Bash 3 runtime were not validated in this run. `scope-guard-hotfix-ledger.test.sh` invokes the new `scope-guard-hotfix-security.test.sh` through its existing shell entries; its executable mode and portable synthetic-home fixture are repaired. Full feedback crosswalk remains in Indigo's `companies/indigo/projects/feedback-zero/hotfix-scope-guard/ledger.md` (canonical feedback 2ec4335f).
- Fixed (agent-session post-turn scan, feedback_4307a789): on macOS/BSD `find` has no `-newermt @epoch`, so the post-turn residual-write scan in `core/scripts/lib/session-durable-writes.sh` fell back to one `stat` subprocess per file and could time out Slack turns on large trees. The fallback now stamps one reference file at start-1 (the run start minus one second) and walks the tree with a single `find -newer`, with the same pruning and the same mtime boundary as the GNU path. Regression test: `core/scripts/tests/hq-agent-session-durable.test.sh` (the test proves the portable path makes no per-file `stat` calls, keeps old files out, and holds the S-1/S/S+1 mtime boundary, also under TZ=Asia/Kolkata). The reference file is removed on every exit, and if it cannot be created the scan falls back to the per-file compare instead of reporting no writes. The empty-`--settings` and mid-turn-hooks report (feedback_8eebee4a, feedback_823ffdc7) was already fixed by #1723 and is not changed here.
- Fixed (leftover policy digest could not be removed, feedback_15172cb8): installs from before the digest retirement still have `companies/<co>/policies/_digest.md` files whose header names `build-policy-digest.sh`, which no longer ships. Nothing reads them, but the stale list kept showing retired policies, `validate-policy-frontmatter.sh` blocked editing them with a misleading "no frontmatter" error, and `block-policy-writes-bash.sh` blocked deleting them, so there was no way to clean up. The validator now blocks `_digest.md` writes with a message that says digests are retired and to delete the file, the Bash guard allows a plain `rm` of a non-directory named exactly `_digest.md` (other policy files in the same command stay blocked), and `/garden` says to delete a leftover digest instead of regenerating it. Regression tests: `core/scripts/tests/validate-policy-frontmatter.test.sh`, `core/scripts/tests/block-policy-writes-bash.test.sh`.

## [16.0.0] — BREAKING — conduct by default; v15 deprecations removed

### Changed conduct hooks use hq lanes
- SessionStart calls `hq lanes session-start` through a bounded hook that fails open. PostToolUse, Stop, and SubagentStop deliver linked-session messages through `hq lanes link _deliver --event`. The CLI formats the response for each engine. `requiresHqCli` is now `>=5.345.67`; that release preserves Codex session model and effort defaults.
- The conduct-pool inbox and SessionStart reap hooks stay registered for lanes started before this upgrade. CL-7 removes them.

### Removed — deprecations announced in 15.x
- **`/plan` stub removed.** `/prd` is the command for creating a PRD. Any script, policy, or habit that still calls `/plan` must call `/prd` with the same arguments.
- **`CONTEXT.md` fallback removed** from `/tdd`, `/diagnose`, `/architect`, `/to-tickets`, `/wayfinder`, and `/domain-modeling`. These skills read `GLOSSARY.md` (and `GLOSSARY-MAP.md`) only. Rename a repo's glossary with `git mv CONTEXT.md GLOSSARY.md` (and `git mv CONTEXT-MAP.md GLOSSARY-MAP.md`) before upgrading.

### Changed — session default
- **Conduct mode is on by default.** `conduct.default_enabled: true` in `core/settings/orchestrator.yaml`; every fresh session opens in `/conduct` mode. Unattended sessions (local bots, fleet boxes, scheduled jobs) are unaffected. Off switches: `personal/settings/orchestrator.yaml` with `default_enabled: false`, `HQ_AUTO_CONDUCT=0`, `HQ_DISABLED_HOOKS=auto-conduct`, or `/conduct off`. Details in MIGRATION.md.

- `hooks.multi-company-session-lock` now defaults on whenever its company-scoped flag snapshot or live lookup is unavailable. An explicit server-side `false` remains the kill switch; other flags retain their current fallback behavior.

### Added - streaming scan events for the desktop first-run setup (2026-10-08)
- **`scan.sh --progress-json`** (`.claude/skills/import-context/scan.sh`) prints JSON Lines on stdout while the /import-context scanner runs: a `start` event listing the sources present on the machine (HQ companies, code repositories, Claude Code, Codex, Grok, a claude.ai export, skills and settings), per-source `scanning`/`done` events, running `count` events, `company` and `project` events from a deterministic rule pass (HQ manifest companies, then git remote orgs, then shared work folders; repos and Claude Code/Codex session working directories grouped into projects), non-fatal `error` events, and a final `done` event with the report path and a summary. Every event has `"v":1`. Events carry names and counts only, never file contents, prompts or paths other than the report path, and the stream is identical across runs of the same machine state. The flag requires `--output`; `report.json` is byte-identical with and without it, and the default output is unchanged. Contract: `.claude/skills/import-context/progress-json.md`. The HQ CLI relays the stream as `hq import scan --json --stream`.
- Git remotes are reduced to host, org and repo name: credentials, query strings and fragments are dropped, and remotes with URL syntax left in the org or name are ignored. Project ids hash the remote identity or the HOME-relative path with a fixed salt, so they match across machines.
- `scan.sh` (with or without the flag) now stops its child processes, deletes its temp directory and exits 143/130 on SIGTERM/SIGINT, and writes `report.json` through a temp file and rename.
- Regression suite `core/scripts/tests/import-context-progress-json.test.sh` (fixture HOME with Claude Code, Codex and Grok stores and git repos; event order and schema, milestones, rule pass, no content leakage, hostile remotes, byte-identical report, determinism, ids across machines, SIGTERM cleanup). Runs in pr-checks on Linux and under stock macOS Bash.

### Added — /conduct can adopt sessions that are already running (2026-09-18)
- **New command `/conduct-join`** (`.claude/skills/conduct-join/SKILL.md`). A session that is already open — Claude desktop, or a Codex or Grok session in a terminal — runs `/conduct-join <link id>` to register itself as a child of a `/conduct` session. From then on the conductor's instructions reach it mid-task and its reports reach the conductor. `leave` detaches; `status` shows the link.
- **`/conduct adopt` and `/conduct tell <child> <message>`** (Step 7 of `.claude/skills/conduct/SKILL.md`). `adopt` opens this session's link and hands out the join line (in the desktop app, through session messages to sessions the operator picked; anywhere else, for the operator to paste). `tell` sends an instruction to an adopted session; reports arrive as `[conduct]` context on the conductor's tool events, each labelled with the child's name and state. `status` lists adopted sessions beside pool lanes; `off` closes the link. Adopted sessions take no pool slot and are never stopped, archived or reconfigured by the conductor.
- **New helper `core/scripts/conduct-link.sh`** — the two-way mailbox behind Step 7: `open`, `join`, `send`, `report`, `read`, `inbox`, `wait`, `list`, `leave`, `close`. Records live under `workspace/conduct-links/<link>/`; the `by-session/` index maps a session id to its role on a link. Regression suite: `core/scripts/tests/conduct-link.test.sh` (11 checks, run from the `skill-script-refs` pr-checks job).
- **`conduct-lane-inbox.sh` delivers to linked sessions.** The hook now has two ways in: a lane (named by `HQ_CONDUCT_RUN_DIR`, as before) and a linked session (looked up by session id under `workspace/conduct-links/by-session`). `hook-registry.json` registers the hook a second time per event with `args: ["--link"]`, prefiltered on that directory existing, so an ordinary session on a machine with no open link still exits without reading its payload. Inside a lane the `--link` entry stands down so one event never drains twice. Delivered through `/update-hq`; no manual step.

### Fixed — dispatcher policy-vocabulary prefilter matched JSON key names (2026-09-18)
- **`protect-core.sh` accepts `HQ_IGNORE_CORE_PROTECT_BYPASS=1`**, which makes the hook behave as if no bypass were declared in `settings.local.json`. It can only tighten the guard. The dispatcher suite sets it so the charter-write check is meaningful on a machine whose operator keeps the bypass on.
- **`validate-agent-runtime-contracts.mjs` keys its duplicate-name check on the host-exposed name.** A `<scope>:<skill>` directory is a scoped mirror written by the pack and company installers and the host lists it under the directory name, so `architect` and `hq-pack-engineering:architect` are two skills, not one name declared twice. Two unscoped directories, or a scoped directory whose suffix is not the declared name, still collide. Test `[8b]` in `agent-runtime-skill-metadata.test.sh`.
- **`orchestrator-skills-use-pool.test.sh` matches the section sign as a fixed string.** `.` stood in for `§`, which is two bytes in the C locale, so the check failed in any shell with no `LANG` (hooks, CI, the desktop app).
- Keep derive-trigger-facts from hanging when stdin is closed. Hook callers always pass stdin; the forwarder signals the CLI to run its bundled shell with stdin closed. Older published CLI versions retain their existing closed-stdin output.
- Report sync findings when older doctor output omits the auto-fixability field.
- Report Outpost jobs as not scheduled with a reason when the systemd user manager is unavailable.
- Outpost job units name the job runner under the selected HQ root exactly as given. On macOS, where the temp directory path ends in "/", the runner path no longer drifts from `--hq-root`.
- Rename the domain glossary from `CONTEXT.md` to `GLOSSARY.md` (and `CONTEXT-MAP.md` to `GLOSSARY-MAP.md`), matching upstream mattpocock/skills. `/tdd`, `/diagnose`, `/architect`, `/to-tickets`, `/wayfinder` and `/domain-modeling` read `GLOSSARY.md` and fall back to `CONTEXT.md` when it is absent. Rename yours with `git mv CONTEXT.md GLOSSARY.md` (and `git mv CONTEXT-MAP.md GLOSSARY-MAP.md` if you have one). The `CONTEXT.md` fallback is removed in hq-core 16.0.0.
- Deprecate `/plan`. It is now a stub that prints one line and runs `/prd` with the same arguments. Skills, policies and docs now name `/prd` as the next step. The stub will be removed in hq-core 16.0.0.
- Policies gain optional lifecycle fields: `status` (`active`, `retired`, `superseded`), `retired_at`, `retired_by`, `retired_reason`, `last_confirmed`, `retire_when`, and `supersedes`, plus the `enforcement: gate` tier and its `gate:` block. `validate-policy-frontmatter.sh` checks them and names the bad field. Its `--all` mode is baseline-aware: a failure already present on the merge base with `origin/main` (or `$HQ_POLICY_BASELINE_REF`) prints as `WARN` and does not fail the gate. New or changed failing files print as `FAIL` and exit 1, as does any rise in the failing count. The summary prints both counts. `--all --strict` fails on every finding. Spec: `core/knowledge/public/hq-core/policies-spec.md`.
- `record-policy-retrieval.sh` appends every policy retrieval to `workspace/orchestrator/policy-retrieval-ledger.jsonl`. PreCompact leaves it in place, so retrieval history survives compaction. The new `core/scripts/policy-retrieval-report.sh` and `lint-policy-triggers.sh --usage` read it.
- The policy injector orders equally specific matches by staleness, so the byte ceiling cuts stale rules first. Superseded policies rank last, `retire_when` adds 180 days, and otherwise the score is days since the last retrieval (or since `created:` when never retrieved). Gate policies, `inject: always` policies, and hard rules about credentials, secrets, destructive actions, or tenant isolation keep their position. Staleness never removes a match.
- Personal soft policies are no longer injected by default. Set `HQ_INJECT_PERSONAL_SOFT=1` to restore them. Core and company soft policies are unchanged.
- `/learn` stamps lifecycle fields when it writes a policy. `/garden` has a policies pass (`core/scripts/garden-policy-pass.sh`) that retires personal and company policies by retrieval evidence through `policy-retire.sh`. It never retires core policies, supports `--dry-run`, and writes a report under `workspace/reports/garden/`. Retirement sets `status: retired`; no policy file is deleted.

- Scope checks treat `cat` and `tee` heredoc bodies sent to output redirects as file content. They still check the redirect path and command substitutions in unquoted bodies.
- Skip per-character heredoc scans when a line has no executable expansion markers; keep unresolved workspace and personal paths blocked by their literal paths; resolve only known assignments, loop values, and literal function arguments; and limit message-text exemptions to approved HQ/GitHub commands.
- Scan bounded symlink entries below Grep and Glob roots and static prefixes before authorizing cross-company reads.
- Resolve `pwd`, `$PWD`, and `pwd -P` command-directory operands before checking company scope; keep other shell substitutions fail-closed.
- Select the numerically newest sequenced lane envelope before reporting a terminal decision; ignore unsequenced names and leave the decision absent when the newest envelope has no terminal decision.
- Disable hq self-update for the timeout-bounded folder registry call in resolve-company.

- Exclude sync journal findings that `hq doctor --fix` cannot repair from automated client health reports, while keeping unresolved repairable company journals reportable.
- Exclude personal-manifest and core-update findings from automated client health reports when `hq doctor --fix` classifies them as manual-only, while keeping the checks visible in doctor output.
- Keep existing Task subagent company bindings across session resumes, and tell valid but unbound agents to restart or respawn while their company access stays denied.
- Reject ontology-garden back-reference settings unless the compaction threshold exceeds the number of inline facts.
- The capability-link check now scans past large trailing tool output to find the newest assistant reply, and verification failures no longer block the turn.

- Run the hook timeout watchdog and attribution regressions concurrently in macOS shell-smoke; keep Windows tests in separate steps after the timing-sensitive watchdog failed under contention.
- Forward `hq-dm-bind.sh` to its hq-cli command while retaining the existing
  `core-native-utilities` rollback gate.
- Batch policy frontmatter reads into one `hq core policy frontmatter` invocation while preserving single-file output.
- Route derive-trigger-facts, eval-trigger, and migrate-policy-triggers through generated `hq core` forwarders while keeping the existing script paths and shell fallback. The helpers first shipped in hq-cli 5.341.3; derive-trigger-facts now requires 5.342.5 for Windows stdin support, so the scaffold floor and staging CI pin are 5.342.7.
- Forward audit-log, git-pack-extension-check, hq-pin, and refresh-vault-access to hq core; core-native-utilities remains the rollback switch. Staging CI pins hq-cli 5.342.7 to exercise all current forwarders.
- Measure master dispatcher startup through its first child launch in the existing bounded startup phase timing, alongside active phase and child elapsed context.
- Include the allowlisted active master-hook phase in timeout metadata when no completed child duration identifies the slow work.
- Include the watchdog's allowlisted trigger-time master phase in warning metadata.
- Route the policy age report, retire, and frontmatter commands through generated `hq core` forwarders. Existing script paths stay in place, and the `core-native-policy` flag keeps the bundled shell fallback available.
- Resolve relative Bash policy-write targets against the dispatcher-provided working directory.
- Resolve absolute Bash policy-write targets through either logical or physical spellings of a symlinked HQ root.
- Reduce mandatory scope authorizer process starts on path-free Bash, workspace Read, and personal Write calls while preserving deny behavior.
- Preserve and assert zero-millisecond active watchdog phases on Bash 3.2, while keeping case [7] checks for the named slow child and positive wait duration.
- Bound optional monitor, settings-heal, CLI-version, npm-prefix, PATH-scan, and release-network checks so slow probes do not stall SessionStart.
- Make the master watchdog smoke case independent of second boundaries on Bash 3.2: the fixture's slow child now waits for the next wall-clock second before triggering the watchdog, so the active `external_command` phase is always timed on whole-second clocks (macOS CI failures on #1058 and #1061). No assertion or timeout changed.
- Reduce cold startup work in the checkpoint Stop and reindex hooks.
- Reuse the dispatcher-parsed Bash command and skip both repo guards for non-Git commands and plain read-only `git -C … status` calls.
- Make watchdog smoke case [6] platform-deterministic: its fixture reports Linux from `uname`, so Windows-only diagnostic startup work no longer uses up the case's 15-second budget on Git Bash runners (Windows CI on #1067). No assertion or timeout changed.
- Document the flag-gated HQ Anywhere global install and its hqd daemon. The runtime kill switch defaults on when its registry row is absent or unreadable; an explicit false keeps it off.
- Reuse the dispatcher's parsed tool name in the vault write guard to avoid cat and jq starts for unrelated tools.
- Keep session journal counter updates under an owned lock; skip on contention and reclaim locks only after their recorded process exits.
- Bound policy-trigger ledger lock retries to two seconds so a contended SessionStart hook skips ledger recording instead of waiting through repeated metadata probes.
- Parse session-title hook payload fields in one jq process on SessionStart and UserPromptSubmit, preserving the emitted title and first-turn context.
- `/deploy` static pages without an image now unfurl with hq-deploy's generated share card instead of a blank placeholder PNG.
- Publish per-session project-resolution completion before title generation, avoiding the redundant first-prompt wait.
- Route in-root Claude hooks through hqd when hq-anywhere-runtime is enabled, while keeping global and project registrations to one dispatch.
- After a successful `/update-hq`, offer the global HQ runtime install once when `hq-anywhere-runtime` is enabled; record the answer per user.
- `/brainstorm` and `/prd` can offer Work Mesh project creation after confirmation when `workmesh.offer-project-create-on-brainstorm` is enabled; cloud UID lookup also falls back to the company manifest.
- The client-health hook no longer tries the removed direct-Sentry CLI route; degraded checks continue through the existing feedback report.
- Deliver native PostToolUse policy reminders through the hook context field, and keep policies eligible for retry when output budgeting omits them.
- Gate expandable technical details in `/handoff`, `/learn`, and `/checkpoint` reports behind the default-off `output.command-report-details-expandable` hq-flags key.
- Clarify that task-specific reply instructions can override the shared HQ style for that task without saving a lasting style preference.
- Reuse an existing HQ Desktop-managed hq CLI before attempting a global restore, avoiding duplicate installs (US-506, feedback_47d1ade4).
- Gate core-worker Codex model overrides from company and personal profiles behind the default-off `workers.codex-model-overrides` flag; keep CLI flags pinned to the selected worker profile.
- `/handoff` marks a durable handoff as ready in the predecessor session title, and `/startwork` carries its work subject into the successor title.
- Clarify that handoff follow-ups run sequentially and include a rough duration estimate before dispatch.
- Fix the hq-core release gate's staging checkout path and large check payload handling.
- Keep CI hq-cli installs on 5.312.1 or newer so qmd reindex uses exclusive lock ownership.
- Preserve existing user PATH entries in Claude settings, append managed tools, and filter temporary npx paths.
- Explain when to leave Claude Code's Worktree toggle unchecked for HQ sessions.
- Document that gated deployed apps cannot be embedded in third-party sites.
- Keep the capability-link Stop guard accurate for Codex response_item assistant transcripts, including bounded scans (feedback_4ff48409-1a0f-4b4f-823a-02a8bf0228bf).
- Clarify that `/new-hire` provisioning is run by the onboarding admin in the terminal, while the teammate follows the existing login, invite-acceptance, and workspace-sync checklist.
- Launch every registered hook with BASH_ENV neutralized before Bash starts, avoiding host profile startup cost on Windows Git Bash. (SC-CLI-BR)
- Policy trigger ledgers record only rows included in final SessionStart and UserPromptSubmit reminders; cap-withheld and non-visible hook output remain eligible for later delivery.
- Gate cloud-first `/newcompany` setup behind the default-off `core.setup.newcompany-cloud-first` hq-flags key.
- Give the one-time `/newcompany` flag lookup a 5 s budget while keeping setup PATH reads at 150 ms.
- Clarify `/hq-bug bug <title>` and `/hq-bug feature <title>` as the report entry points through `hq feedback`.
- The hq-core release bot waits for every check on the exact PR head and retries pending checks on a schedule.
- Add a default-off flag that lets a canonical HQ session continue after changing its shell directory into an HQ worktree.
- Fix Codex explicit-path flag reads for bound companies, including machine-identity tokens, while keeping module and request waits bounded.
- Codex explicit-path guard reads the exec workdir from Codex 0.159+ code-mode transcript records, so unanchored Git commands get the `git -C <dir>` rewrite and relative paths get the exact project path.
- Documented explicit HQ-root paths for Codex shell commands and added an opt-in guard for relative paths that depend on the hidden tool workdir.
- Skip the hq CLI SessionStart auto-update when pnpm is unavailable and show the guarded 24-hour install command instead of using npm latest.
- Preserve the company session-directory `.gitkeep` files through starter rendering and seed promotion.
- Gate the session-bind warning for an installed but unloaded Work Mesh daemon behind the default-off hq-flags key hooks.work-mesh-daemon-not-loaded-warning.
- Refresh a missing or older-than-24-hours vault-access manifest in the background so SessionStart stays fast.
- `/hq-heal` now classifies stale presign-upload rejections and throttled sync manifests as sync failures.
- Fixed Windows `/handoff` rewriting the slash-leading next command during JSON output.
- Cache npm downloads used by the Windows shell-smoke HQ CLI install, keyed by the CLI version inputs.
- Detached handoff and project-registration shell tests now wait for their child-process markers before asserting.
- Keep new-company renderer output out of the sync engine's server-owned ontology, signals, and sources prefixes.
- Bound the senior-monitor UserPromptSubmit lookup so a stalled CLI cannot consume the hook's full timeout.
- Include the timed-out hook's safe script basename and elapsed time on direct hook-timeout warnings.

### Changed: Hook timeout reports include bounded phase durations (SC-CLI-HOOK-TIMEOUT-CLUSTER)
- Existing timeout attribution now distinguishes master entry-shell startup from dispatched child time, journal JSON/helper work, and monitor readiness from drain time. On Bash versions with `EPOCHREALTIME`, timing uses shell builtins and writes only allowlisted phase names and elapsed milliseconds to the local watchdog journal; the CLI sends duration buckets as tags.

### Fixed: hq-bug submissions avoid rm cleanup (US-169)
- The skill submits the report body from a Write-created temp file and no longer asks an agent to run a sandbox-rejected `rm` cleanup; `hq feedback --body-file -` over stdin is the fallback when the host has no Write tool.

### Fixed: SessionStart bypasses profile startup before the hook dispatcher (SC-CLI-2C)
- The SessionStart command starts Bash with `BASH_ENV=/dev/null` before the master hook begins. This avoids host profile and nvm startup delay while keeping the hook chain and timeout unchanged.
- The hook path scanners follow the `env` launcher and still verify that the SessionStart master hook exists.

### Fixed: strict HQ-root Git guard follows SSH command payloads (US-354)
- When the strict guard is enabled, inspect SSH remote-command arguments for nested Git mutations without executing them; quoted checkpoint prose remains allowed. The strict guard default is unchanged.

### Fixed: Work Mesh reports when the CLI is missing
- The trusted session bind hook now prints one warning when it cannot launch Work Mesh reconciliation because the hq CLI is not on PATH.

### Fixed: PRD skills no longer invoke an unavailable Beads conversion script (US-162)
- The `/prd`, `/deep-plan`, and retained `/plan` guidance now treats `bd` as an optional CLI and skips Beads setup when it is not installed.
### Fixed: session-start reaping preserves detached runs with a live owner (US-325)
- Conduct dispatch records its owning Claude process identity before detaching; the session-start reaper keeps those runs while that exact process remains alive.
### Fixed: handoff background work avoids visible Windows consoles (US-358)
- Detached handoff cleanup and worktree tasks use a hidden Windows child process; Linux and macOS keep their existing `nohup` launch behavior.
### Fixed: Windows stale-journal-lock smoke case uses a measured outer bound (US-361)
- Give the nested warning/compaction fixture 30 seconds on Git Bash while keeping its 15-second Linux bound; main Windows run 36805735147 measured a passing 11.608-second case [18], leaving only 3.392 seconds under the old bound.
### Fixed: handoff knowledge commits follow the session changeset (US-240)
- `/handoff` passes only intentionally changed files to personal/core knowledge commits, leaving unrelated dirty files outside the commit.

### Fixed: vault write protection can deny unknown access roles (US-210)
- The block for an unknown role, absent company entry, or malformed access manifest is behind the default-off `hooks.vault-write-deny-unknown-access` hq-flags gate. With the flag off, these cases retain the prior allow behavior; a missing manifest remains allowed until the first manual refresh.

### Fixed: Windows settings PATH detects the HQ CLI shim (US-306)
- Resolve semicolon-separated Windows PATH entries through `cygpath` when available, recognize `hq.cmd` and `hq.exe` shims, and preserve Windows separators when adding a discovered shim to settings.

### Fixed: Windows hook watchdog smoke fixtures allow measured process startup time
- The Windows shell-smoke fixtures now use a bounded 20-second per-report budget and a 60-second bound for the 25-hook journal case, based on observed Git Bash run times. Linux fixture bounds remain unchanged.

### Fixed: bound-company scope checks allow contained Bash globs (US-247)
- Bash globs are expanded from the command working directory and each realpath must remain inside the session's bound company; company-segment, cross-company, escaping, unchecked, and unbound globs remain blocked. Brace expansion in companies/ paths is always refused because its expansions cannot be safely scoped. Variable-expanded paths are reconstructed without nested quote artifacts so stock macOS Bash checks the path the shell will open.
### Fixed: concurrent knowledge pulses

- A per-company/date claim allows only one background knowledge pulse to garden
  the shared company index and append daily metrics.

### Added: merged write-guard shadow canary

- Add an optional typed outcome to scheduled agent session replies, with a bounded reason for blocked or needs-input results.

- Add a default-off hq-flags shadow canary that records merged write-guard decisions without changing tool permissions. The existing write guards remain registered and enforcing.
### Fixed: monitor guard targets the active session and skips heredoc text (US-240)
- Wait guidance now names the session from the hook payload, and command text inside a here-document does not trigger the foreground-wait guard.
### Fixed: Company Mode reads story status from the Work Mesh Board (US-238b)
- Company Mode now uses Board statuses for story completion and keeps local PRD data for project description and acceptance only.
### Fixed: reindex hooks bound stale-worktree cleanup (HQ-CLI-B6)
- The reindex hook passes `--from-hook`, so stale-worktree cleanup observes its five-second hook budget. Any remaining candidates wait for a later reindex.


### Fixed: hermetic tests preserve the pinned hq CLI opt-out
- Clean-environment test helpers now carry `HQ_NO_UPDATE_CHECK` only when the caller sets it, preventing the pinned CLI from self-updating inside qmd tests.

### Fixed: /startwork binds resolved companies before repo context (US-236c)
- Persist `company_slug` as soon as startwork resolves the company so company-scoped hooks are active before project scans and repository commands.
### Fixed: company skills mirror with the slug when no prefix is configured (US-195)
- A default-off `hooks.company-skill-slug-fallback` hq-flags gate lets top-level company skills use a validated company slug as their mirror prefix when the manifest prefix is empty. Existing prefixes and user-owned mirror paths are preserved.

### Fixed: master hook output writes are bounded
- Bound output parsing, merging, and stdout writes to a shared deadline. A blocked stdout writer is abandoned with a retained `output_abandoned_stdout` debug phase; PreToolUse deny output keeps its existing aggregation path.

### Fixed: CI keeps running the pinned hq-cli when the server minimum rises
- `install-pinned-hq-cli.sh` sets `HQ_NO_UPDATE_CHECK=1` for itself and later CI steps. Since the server minimum moved to 5.293.0 at about 12:20Z on 2026-09-30, the pinned 5.269.0 floor build self-updated and exited on every command, which failed the hq-cli probes in pr-checks on main and on every PR.

### Fixed: transcript-tail checks retain oversized nonfinal assistant records
- Stop hooks recover the newest assistant record when small metadata records follow it, using a bounded 16 MiB scan and blocking capability-link checks when the record cannot be verified within that cap.

### Fixed: handoff-post test fixtures include required session inputs
- The document-release fixture copies `session-id.sh`, which `handoff-post.sh` sources. The no-Claude fixture records its bound session company so its sync assertion matches the session-scoped behavior added in #959.

### Fixed: single-company sessions bind at startup (US-251)
- SessionStart now binds an unbound user session to the only real company in the manifest, so the first read of that company's files is allowed.
- Held sessions use the manifest fallback only when Work Context explicitly says `unresolved`; other or unreadable states stay unbound. Wrapped manifest metadata no longer counts as a company.

### Fixed: handoff mirrors stay within the session's bound company (US-208)
- Handoffs touching multiple companies no longer create company workspace mirrors or sync pushes; single-company mirrors must match the session binding.

### Added: /deploy adds routes to existing deploys
- A static artifact that belongs on a site that is already live is now added as a route on that app (`https://<host>.indigo-hq.com/<route>/`) instead of getting a new app. When it is unclear whether the artifact belongs there, /deploy asks. Headless runs never guess and deploy a new app.
- hq-deploy replaces every live file on each static upload and has no download API, so /deploy now keeps a local snapshot of each static site it publishes (`~/.hq/deploy-hosts/`, indexed in `~/.hq/deploy-routes.json`) and re-uploads the host's pages with the new route. Reuse is refused when the snapshot is missing or older than the live deploy, when a sensitive page would land on a public host, or when the page uses root-absolute asset paths.
- Redeploying a host now asks before deleting routes that were added to it later.

### Fixed: setup PATH snapshot can use the machine-local settings override (US-166)
- The default-off `core.setup-path-settings-local` flag writes the PATH snapshot to `.claude/settings.local.json`, leaving locked `.claude/settings.json` unchanged. With the flag off, setup keeps the existing behavior.

### Fixed: autocommit failures reach the model (US-156a)
- When the default-off `hooks.hq-autocommit-failure-context` flag is enabled and flag configuration is valid, PostToolUse supplies a structured failure warning to the model while keeping the stderr/log warning and exit behavior. Without valid flag configuration, the hook prints the plain warning without starting Node.js.

### Fixed: opt-in autosave covers Bash-created HQ files (US-165)
- At Stop, a default-off hq-flags gate allows a bounded sweep of changed HQ-root files; ignored, repository, worktree, and other existing autosave exclusions stay protected.

### Fixed: /hq-sync refreshes skill wrappers after tombstone-only pulls (US-123)
- Post-pull wrapper reindexing for downloaded files or tombstones is opt-in behind the default-off `hq-sync.post-pull-reindex` flag.

### Fixed: Bash core-write guard tracks protected variable assignments (US-158)
- The Bash write guard carries protected-root assignments through later variable expansions and blocks unresolved expansion targets conservatively. The auto-ACL test now passes paths to Python through the environment, and CI rejects Bash 4.4-only parameter transformations in shell tests.

### Fixed: gated hooks have profile coverage (US-157)
- The documented standard-profile capture-estimates hook now runs in standard and strict sessions. CI fails when a gated registry hook is missing from every profile and has no owner-deferred exception.

### Fixed: scope checks resolve directory symlinks for search and shell tools (US-160)
- Grep, Glob, and Bash now check resolved company scope for bounded directory-symlink searches and paths.
- Bash scope checks unwrap command wrappers and inspect all grep-family and rg tokens through `--` for follow flags, including flags after operands or option values.

### Fixed: Transcript lookback reads a bounded tail
- AssistantIntent matching and recent-turn hooks read a bounded transcript
  suffix of about 1 MiB, beginning at a complete JSONL record.

### Changed: pin audit workflow actions to commits (TD-04 wave 2)
- Pin the third-party actions used by the audit workflow to their current commits.

### Fixed: cowork plugin build reports missing prerequisites before staging (US-150)
- Before creating a staging directory, the script checks for shell utilities, Node.js/npm, rsync, and zip. It prints install instructions when a tool is missing.

### Fixed: handoff skips document-release when the skill is unavailable (US-139)
- Handoff checks the active company skill catalog before dispatching `/document-release`. When the skill is unavailable, it records the follow-up as skipped and leaves out the recovery command.

### Fixed: run-project completion notes require branch delivery evidence (US-147)
- For projects with a configured repository branch, run-project reports completion only when every story passes and delivery evidence exists: a commit ahead of the base, or a commit added during a run directly on the base branch.

### Changed: Windows shell smoke skips documentation-only pull requests (GH-8)
- Pull requests that change only documentation or worker-skill content now skip this job. Shell, workflow, hook, and validated skill-metadata changes still run the full job; main pushes always run it.

### Changed: PR checks run on Node 22 (TD-07)
- The PR check and doctor advisory workflows set up Node 22 instead of Node 20, which no longer receives security updates. Action pins are unchanged.

### Added: CI checks every tracked shell script with ShellCheck (TD-08)
- `core/scripts/lint-shell-errors.sh` finds every tracked `.sh` file and every tracked file with a bash or sh shebang, and runs `shellcheck -S error` on them. The pr-checks shell-portability job runs it, so a new error-level ShellCheck finding anywhere in the tree fails the PR. Warnings are not checked yet.

### Fixed: policy-trigger linter counts missing trigger fields (US-144)
- Preserve empty TSV columns while parsing policy facts, so missing `when:` or `on:` fields are reported and fail lint instead of being shifted into later columns.

### Fixed: knowledge-pulse policy fields and positional gh repo anchors (US-146)
- The policy check uses `when` and `on` from the current format, and the Git mutation guard recognizes explicit positional repository targets on `gh repo` archive, delete, and edit commands and repository-scoped `gh api` mutations. Anchors do not bypass other HQ-root Git mutations in the same command.

### Fixed: Outpost timers use systemd's OnCalendar timezone syntax (US-136)
- The reconciler appends a validated job timezone to `OnCalendar=` and reports failed timer enables as skipped instead of counting them as armed.

### Added: Wave 8 hook-helper contract and availability check
- Document registered call-site failure behavior for the Wave 8 helpers and pin it with targeted tests. `check-hq-hooks.sh` reports missing helpers, non-executable helpers used directly, and CLI-floor failures for helpers that run; presence-only guards require only the file.

### Fixed: swarm retries no longer stop candidate filtering (TD-02)
- The retry filter now assigns its scratch variables at top level. A non-empty retry queue no longer makes the runner exit before it processes the remaining candidates.

### Fixed: /deploy sends API-backed apps through the app handler (US-105)
- App artifacts now include root `api/` handlers within the size and file caps, then use the multipart `type=app` route. Static uploads keep the presigned route.

### Fixed: work-mesh sweeps read the spool once
- The late-reconcile sweep reads distinct session/company pairs in one jq pass. It skips transcript searches when every company for a session has both reconciled and copied markers, or a terminal marker.
- Malformed JSONL rows are skipped and counted in the hook log so valid rows around a torn append are still reconciled.
- A timed-out sweep writes the existing last-run marker. Subsequent triggers observe the cooldown.

### Fixed: autosave retries transient Git index lock contention (US-111)
- HQ autocommit retries `git add` failures that report `index.lock` and `File exists` up to three times with 200 ms waits; other add failures remain immediate, and stale-lock recovery remains the only lock removal path.
- Retried adds use the C locale for stable lock-error matching and check the staged set before committing, leaving separately staged paths untouched.

### Fixed: zero-change handoffs sync the bound company workspace
- The finalizer carries the current session's bound company into the handoff metadata, so the thread is mirrored and post-handoff sync runs even with no changed paths. The post step does not change or trust a device-wide active-company value.
### Fixed: handoff finalization works without Git metadata
- Synced HQ roots without a Git checkout now keep the handoff thread and pointer durable while skipping local Git mirroring, staging, and commits.

### Fixed: merge-hold prefilter preserves merge command coverage
- The registry prefilter keeps the existing broad merge token scan so wrapped, quoted, tab-separated, newline-separated, and API merge commands still reach the hold shim. Unrelated commands may also reach the shim; its command check allows them through.

### Added: Git repository guards for company folders
- PreToolUse now blocks Git and GitHub CLI commands that create or populate a repository under `companies/`, including URL-derived clone destinations, `git -C`, preceding `cd`, and relative paths. Write, Edit, and MultiEdit also block direct writes inside a company `.git` directory or to a worktree `.git` file.
- Claude and Codex dispatch the same guards through the hook registry and Codex fallback set. Regression coverage is registered in `pr-checks.yml`.

### Changed: Company knowledge is a plain synced directory
- Company knowledge scaffolding, planning, cleanup, import, and worker guidance now use real directories with no Git metadata. The manifest `knowledge` field is documented as the directory path, and personal knowledge retains optional embedded Git support.
- Added manual guidance for preserving existing company knowledge history and uncommitted files before users remove legacy Git metadata. No automatic metadata deletion is performed.

### Fixed: import-context redacts credentials before report previews (US-103)
- The redactor now removes credentialed URLs, private-key blocks, case-insensitive JSON credential fields, and indented or exported environment assignments. It accepts stdin, runs on stock macOS Bash 3.2, and scan previews pass through it before they are written to the report.
- Policy imports now target company policies or personal policies, and knowledge repositories are identified by `claude_repos[].is_knowledge`.
- Added synthetic regression coverage for the redactor and scan output.

### Fixed: Outpost timer reconciliation reports systemd enable failures (US-110)
- When `systemctl --user enable --now` fails, reconciliation reports the job id, exit code, and error text, increments errors instead of armed, and keeps the generated unit files for diagnosis.

### Fixed: run-project dry runs do not change project state (US-108)
- `run-project <project> --dry-run` prints the story order without creating a worktree or writing state, progress, or audit files.

### Fixed: package installs enforce the 24-hour release-age minimum (US-107)
- A package install is now blocked when `minimumReleaseAge` (or `minimum-release-age`) is set below 1440 minutes or is not an integer, whether it comes from the command line, the environment, `.npmrc` or `pnpm-workspace.yaml`. Before, any value, including 0 or an empty value, was accepted. The `HQ_ALLOW_UNSAFE_INSTALL` bypass is unchanged.

### Fixed: new company scaffolds use deterministic starter files
- The server seed and `/newcompany` now share the template-owned README, knowledge README, and fixed-timestamp board bytes. A manifest records shared, local-only, substituted, and never-seeded paths.

### Fixed: portable policy recipes and scoped knowledge-pulse commits (US-091)
- Shell guidance uses Node built-ins for filesystem and JSON helpers, and knowledge-pulse commits only the exact paths it changed inside an embedded repository.

### Fixed: shallow discovery clones, Codex model fallback, and OpenAI skill metadata
- `/discover` now keeps the full origin fetch refspec when it performs a shallow clone, so a later plain fetch sees branches beyond the default branch.
- `/execute-task` resolves Codex models from the story override or the worker profile and reports a missing profile value as a configuration error.
- `generate-openai-yaml.sh` now locates the HQ root correctly, fails clearly when the skills directory is missing, and removes dangling punctuation from bounded descriptions. Missing Codex metadata was generated for every eligible skill.
- Custom worker profiles without execution.codex_model now stop with a configuration error instead of falling back to gpt-5.4.

### Fixed: process-budget checks no longer depend on staging history (US-113)
- Hook process-budget baselines are vendored as fixtures so hq-core promotion checks do not require staging-only commits.

### Fixed: HQ autocommit handles linked worktrees and Windows paths (US-085)
- The autosave hook accepts linked worktrees, converts Git Bash drive paths before staging, and records paths it cannot resolve.

### Changed: Move Linux PR checks to ARM runners (GH-4)
- The Linux jobs in `pr-checks.yml` use `ubuntu-24.04-arm`; the macOS and Windows shell smoke jobs keep their existing runners.
- The CI suite remains unchanged. Runner-label and yq architecture tests guard the ARM configuration.


### Fixed: Outpost job failure alerts use the job owner
- Generated units preserve the resolved `hq` CLI path, including a global npm prefix. Alerts pass each job's `personUid` to `hq dm` unchanged. If the CLI cannot be found, the notify script logs the skipped DM and leaves the job outcome intact.

### Fixed: clean-worktree reconciles handoff mirrors before merge
- The pre-merge check removes the main-checkout pointer and copied thread only when each file exactly matches the incoming branch. Differing local files remain in place and are surfaced before the merge.

### Added: repo merge-hold PreToolUse shim
- Added a Bash guard that asks `hq lanes hold check` before merge commands and
  denies valid exit-3 responses with `ok:false` and a non-empty `error`. Checks
  have a five-second timeout and fail open with one diagnostic for malformed
  payloads, invalid check output, missing or older hq-cli, and other errors,
  matching hq-cli's fail-open contract. Codex uses the same registered
  PreToolUse hook as Claude.
- Added regression tests for fail-open results, exact command forwarding,
  profile registration, master-hook dispatch, and Codex denial translation.

### Fixed: generated Outpost job units sanitize systemd PATH (US-083)
- Systemd environment values double percent before quoting. Generated unit PATH values keep first-seen absolute entries only, dropping empty and relative items so global npm hq remains resolvable.

### Added: pricing and billing reference with a drift check (workforce-no-included-agents US-011)
- `core/knowledge/public/hq-core/pricing-and-billing.md` explains plans, the member rule, per-box agent billing, the legacy Workforce rule, meeting hours, outposts, trials, cancelling and invoices. Its numbers section is generated from `core/knowledge/public/hq-core/pricing.json`, a copy of the `GET /v1/pricing` statement.
- `core/scripts/refresh-pricing.sh` fetches the endpoint, rewrites `pricing.json`, and regenerates only the text between the numbers markers.
- `core/scripts/check-pricing-drift.sh` fails when `pricing.json` differs from the endpoint on any plan price, allowance, agent rung, add-on or the legacy Workforce rule, and names each field. It exits 2 when the endpoint is unreachable. pr-checks runs it on every PR.
- New hard policy `core/policies/hq-pricing-source-of-truth.md`: quote pricing only from `pricing.json` or the endpoint; the endpoint wins on disagreement.
- The quick reference links the pricing reference.
- `GET /v1/pricing` is live, so CI runs the drift check without an unreachable-endpoint allowance. `pricing.json` was refreshed from the live statement after the Workforce v2 cutover: all three agent rungs (basic, power, dev) are buyable.
- Regression: `core/scripts/tests/pricing-drift.test.sh`.

### Fixed: PreToolUse hook blocks name their source (US-073)
- The master dispatcher and hook gate now write a one-line stderr reason when a
  child blocks with exit code 2 or returns a JSON deny. Tests cover silent hooks
  and confirm that reading the handoff finalizer is allowed.

### Fixed: session binding requires exact company directory names (US-072)
- Spawn auto-binding now matches a company slug to a real directory entry by
  exact name, so a case-insensitive filesystem cannot bind a differently-cased
  alias. A trusted fallback rewrites stale aliases in session metadata and
  scope capability; without a valid replacement, both stale bindings are
  cleared. Manual `hq-session.sh set company_slug` rejects case aliases, and
  its wrapper delegates only to an installed CLI that advertises the exact
  directory-match capability. The reserved `personal` binding is unchanged.
- Policy loading from an existing session slug also requires the exact company
  directory entry before reading that company's policy directory.

### Fixed: delegate ACL preflight, worker index, and company binding (US-049)
- `/delegate` now accepts the normalized shared-folder prefix returned by
  `hq files acl --json`. The preflight still checks the requested company and
  rejects any other prefix.
- The public workers index now lists the shipped directories. The existing
  worker-registry CI test checks that the index stays in sync with them.
- `hq-session.sh`, spawn auto-binding, and agent-session authorization accept
  safe case-sensitive ASCII company IDs that match company directory names. The
  scope authorizer still binds to the exact company ID.
### Changed: setup bot invites teammates through the new-hire flow
- When the setup bot invites someone, it follows the new-hire skill's steps (membership check, role, invite, access, follow-through) without naming the skill, and tells the person to have the invitee check their spam folder.

### Changed: setup bot confirms a connected app and says where connections live
- After the first app it connects, once it reads real data from it, the setup bot says "Great, <Tool> is connected" with a link to the company's integrations page on hq.computer, and says the person can ask it or any other AI in HQ to connect another.

### Fixed: flag-gated HQ-root git guard wrapper checks (US-071)
- The optional `hooks.hq-root-git-guard-strict` hq-flags key enables recursive checks for `bash -c`, `sh -c`, `zsh -c` and `eval` git operations. The default-off path preserves the current behavior.
- With strict checks enabled, `HQ_ALLOW_HQ_ROOT_GIT=1` only exempts the same git mutation when it is a leading environment assignment on that command. SSH remains unchanged.

### Fixed: root git guard and skill catalog frontmatter parsing (US-067)
- The HQ-root guard now allows the read-only `git check-ignore` command.
- Skill catalog descriptions written with YAML block scalars are folded into one line. Inline descriptions keep their existing output.

### Fixed: handoff post syncs workspace mirrors to the thread company
- Workspace sync now passes the thread's company slug to hq sync push.
- The document-release gate counts string paths and objects with a string path. Unsupported entries are logged and skipped.

### Fixed: handoff pointers are atomic and worktree-resumable (US-083)
- The finalizer atomically replaces handoff pointers through a same-directory temp file. A linked-worktree handoff copies its thread into the main checkout and writes a checkout-relative pointer, so the handoff remains portable without changing explicit staging or commit behavior.

### Fixed: npm hq-cli install windows no longer trigger a pnpm shadow restore
- Before restoring hq, the UserPromptSubmit hook checks for a matching npm or pnpm install process and an npm staging directory. If hq is still missing, it waits two seconds and checks again.
- If npm owns the package, the restore pins the version in its `package.json`. If that version cannot be read, or neither manager owns an install, the hook uses pnpm with `minimumReleaseAge=1440` and logs why it fell back.
- When both global copies contain hq, PATH repair selects npm's directory first. Tests use temporary prefixes and fake npm and pnpm commands.

### Fixed: /team-access repairs member folder access that older rules block
- Step 2 reads the legacy bare `<root>` row alongside `<root>/` and `<root>/*`. A bare row outranks `<root>/*`, so a whole-folder grant now also writes `@all` on an existing bare row. The skill never removes entries from a bare row or creates one, because an emptied legacy row is kept and locks members out.
- Before writing a new row, the skill lists the person, email, group, and app grants the row would hide from `*` and asks whether to copy them. App grants cannot be copied with the CLI and are reported.
- An `ACL_PATTERN_CONFLICT` from an empty `<root>/` private-folder row stops that folder and tells the owner to contact Indigo support about DEV-3405. The skill does not attempt a workaround.
- Readback checks `.direct` on the row that wins for members. `effectivePermission` is no longer accepted as proof, since it reflects the caller's owner or admin role.
- After a root grant, the skill lists subfolder rows with their own grants (left unchanged) and probes direct subfolders for empty locked rows, asking before opening each. Empty rows deeper than one level cannot be listed from the CLI; the skill says so.
- `--all-owned` walks every cloud company where the caller is an owner, one company per question. Hosts without `AskUserQuestion` get the same questions in chat.
- `core/scripts/tests/team-access-skill.test.sh` covers the contract and the shipped jq programs on fixture ACL output.

### Changed: macOS shell smoke uses path detection (GH-2)
- The `shell-smoke-macos` job runs for shell source changes, chmod-only shell changes, its workflow, and non-shell inputs read by its tests: `.claude/settings.json`, `.claude/hooks/**`, `.grok/hooks/**`, `core/core.yaml`, `.claude/skills/deploy/SKILL.md`, and `core/scripts/lib/**`. Missing base history runs the job.
- The regression test compares each single-path commit to its immediate parent and covers the non-shell inputs, shell additions and removals, mode-only changes, unrelated documentation, and missing-base fallback. The required `denylist-scan` check still runs on every ready PR.

### Fixed — Bash scope authorizer handles shell path variables and PR body heredocs (US-033)
- The Bash guard resolves one simple assignment and bounded `for` values before checking company paths. It blocks unresolved expansions and values that leave the bound company.
- Heredoc text is treated as data for recognized `gh pr create` body options. Executed heredocs and redirects into another company's files remain checked.
- A single delayed read picks up a company bind that completes between parallel tool calls.
- Regression coverage checks the manifest allowlist, safe shell values, foreign-company paths, and heredoc writes.

### Added: hq monitor policies and hook delivery (MON-2, 2026-09-25)
- Added the `monitor.enabled` hq-flags gate, resolved by hq-cli's
  `hq monitor enabled` command, for the cross-runtime wait guard and event
  delivery hooks. The guard covers long foreground sleeps,
  polling loops, and GitHub watch commands. Delivery hooks drain events only
  when a monitor is active or its inbox has content.
- Added the hard `hq-monitor-for-long-running-waits` policy with check-ins every
  55 minutes. Updated `claude-bg-shell-pressure-reap` to prefer persistent hq
  monitor watches.
- The Claude Stop waiter uses `asyncRewake`; Codex and Grok get events at their
  next interaction. The key is owned by hq-cli; event delivery needs
  hq-cli 5.203.0 or later.

### Fixed — hq CLI hooks preserve newer global installs
- The UserPromptSubmit repair hook now treats a timed-out `hq --version` probe as unknown and leaves the install untouched. The SessionStart floor updater bounds its probe and skips pnpm restore when an equal or newer `hq` is available elsewhere on PATH or in npm-global. Regression coverage proves timeout silence, newer npm-global preservation, and restore when `hq` is truly missing.

### Fixed — Outpost instance tokens stay out of process arguments
- `hq-job-run.sh` and `hq-job-probe.sh` now give curl the instance-auth header through a mode-600 temporary file. The file is removed after the request and by an exit trap, including transport failures. Identity resolution and header creation suppress xtrace while handling the token, so `bash -x` does not print its value. Request headers, timeouts, retries, and exit behavior are unchanged.
- The CI regression verifies curl argv and `/proc` cmdline, xtrace and output, the header received by the curl stub, file permissions, and cleanup after success and failure. Rotate existing instance tokens after this fix is released.

### Fixed: tenant checks resolve symlinked HQ paths (US-018)
- Absolute paths now resolve through a symlinked HQ root and symlinked path components before the authorizer checks tenant scope. Missing file tails remain supported. Regression cases cover cross-company denial, same-company access, and a file symlink into another company.

### Fixed — cross-session repo guard works again (hq-harness-crud US-016, 2026-09-25)
- `block-on-active-run.sh`, `check-repo-active-runs.sh` and `codex-preflight.sh` looked for `$HQ_ROOT/scripts/repo-run-registry.sh`, which no install has, and exited 0. They now use `core/scripts/repo-run-registry.sh`, so an Edit, Write or writing Bash command in a repo owned by another session's `/run-project` is blocked again, and SessionStart warns inside such a repo.
- `repo-run-registry.sh` parsed timestamps with BSD `date -j` only. On Linux every live run read as stale and was deleted on the first check. It now falls back to GNU `date -d`. Its lock also failed on an install without `workspace/orchestrator/`, so the first `register` timed out.
- `list`, `owner-of` and `check` pruned stale entries without the registry lock, so a check running beside a `register` or `heartbeat` could write an older snapshot over it and drop the new owner. They now prune under the lock, and skip the prune if the lock stays busy.
- The registry prefilter now keys on `workspace/orchestrator/active-runs.json` instead of the helper script, so the guard does not start on an install where no run was ever registered. SessionStart no longer creates that file. When the file exists but lists no runs, the guard exits in-process before parsing the payload or walking its process ancestry.
- `check-hq-hooks.sh` reports FAIL when `core/scripts/repo-run-registry.sh` is missing or not executable; the guard also prints a stderr line instead of exiting silently.
- Operator impact: edits into a repo held by another session's `/run-project` are blocked. Bypass for one command: `HQ_IGNORE_ACTIVE_RUNS=1`. Stale owners clear when the owning process exits or after the heartbeat timeout (15 minutes by default).
- Regression: `core/scripts/tests/block-on-active-run.test.sh` runs the shipped registry in a temp root. It fails with the old hook path, with the BSD-only date parse, and with the old lock. Three existing tests that stubbed the wrong path now use the real one.

### Fixed: agent secret reveal hook (US-015)
- Added support for the default-off hq-flags key `secrets.agent-reveal-block` in the Bash PreToolUse hook. Only an explicit true value in a loaded snapshot denies agent tool calls that invoke secret-reveal commands or their supported shell wrappers, with guidance to use `hq secrets exec` or `hq run`. The key must be registered and enabled before the hook blocks reveal. Missing keys and false values use the default-off behavior silently; lookup errors and timeouts use the same default and print one sanitized error-class notice. Direct CLI output remains unchanged.
- Updated the hq-secrets skill: `generate-link` accepts personal scope in the CLI and forwards that scope to the API.
- Regression test: `core/scripts/tests/block-agent-secrets-reveal.test.sh` covers the hook registry, Claude dispatch, the Codex adapter, shell wrappers, and allowed commands.

### Fixed — shipped settings follow the newest Opus instead of pinning Opus 4.8 (2026-09-23)
- `.claude/settings.json` pinned `"model": "claude-opus-4-8"` and `CLAUDE_CODE_SUBAGENT_MODEL=claude-opus-4-8` (added in #201, 2026-05-28). Every Claude Code session started on Opus 4.8 unless the user picked another model, and every Claude Code subagent ran on Opus 4.8 whatever the session model was. Codex and Grok sessions do not read these keys and are unaffected. Both keys now use the `opus` alias, which Claude Code resolves to its newest Opus model. `core/policies/model-context-window.md` now describes the alias default and uses `opus[1m]` for the per-command 1M-context opt-in.
- Cost and behavior: Claude Code subagents now follow the newest Opus, so their cost and behavior can change when a new Opus model ships.
- Operator impact: new sessions pick up the change after `/update-hq`. To run a different model, pick it per session with `/model` or start Claude Code with `--model`.
- Regression: `core/scripts/tests/hook-settings-release-contract.test.sh` check [2c] fails when `model` or any `*MODEL*` env key in the shipped settings starts with `claude-` or contains `anthropic.`.

### Fixed — portable mktemp templates in shipped skills
- Handoff, journal, and deploy examples no longer place a filename suffix after the `mktemp` X run. The shell portability linter now catches suffixes in shell scripts, and its regression test pins the shipped skill examples.
- Deploy guardrails now check `tar` exit status, remove partial archives, and report `tar_create_failed`; the documented Open Graph rebuild follows the same failure path.

### Fixed — policy write guard handles empty arrays under Bash 3.2 nounset (2026-09-25)
- `block-policy-writes-bash.sh` now snapshots and restores empty argument and tracked-variable arrays without aborting under `set -u`. Regression coverage also checks the active hook registry and Bash profile wiring.

### Changed — narrower triggers for two broad policies (2026-09-24)
- `hq-github` fired on every command containing `git`, including `git status` and `git log`, and on no `gh` command. It now fires on repository-scoped `gh` families (`pr`, `run`, `issue`, `release`, `workflow`, `api`, `label`, `repo`, `secret`, `variable`, `ruleset`, `cache`) and on `git` with `push`, `fetch` or `remote`.
- The repo policy `hq-core-staging-changes-via-new-worktrees` fired on any mention of `repo`, `git`, `branch` or `pr`. It now fires on every `git` command that moves HEAD, changes the working tree or index, or updates refs (`worktree`, `branch`, `commit`, `push`, `fetch`, `pull`, `switch`, `checkout`, `merge`, `rebase`, `reset`, `stash`, `restore`, `cherry-pick`, `revert`, `am`, `apply`, `add`, `rm`, `mv`, `clean`, `tag`), on `gh pr`, and on edits naming `hq-core-staging`. Read-only commands such as `git status`, `git log` and `git diff` no longer fire it. It is evaluated on UserPromptSubmit, PreToolUse and AssistantIntent. `SessionStart` is dropped from `on:`: SessionStart facts are only `always`, which the old expression never matched, so no session-start reminder is lost.
- Regression: `core/scripts/tests/git-policy-trigger-coverage.test.sh` evaluates both policies' current `when:` against 49 commands with the production fact deriver and evaluator. It fails on the first draft of this change, which missed `git checkout`, `git switch`, `git merge`, `git rebase` and the `gh label`/`repo`/`secret`/`variable` families.
- Every expression passes `eval-trigger.sh --check` and `lint-policy-triggers.sh`. `hq-qmd-first-for-hq-search` is unchanged because `inject-policy-e2e.test.sh` requires it to fire on `grep`.

### Fixed: policy reminder trimming avoids per-line process launches (2026-09-24)
- `.claude/hooks/inject-policy-on-trigger.sh` now chooses the first output-ceiling fit in one AWK invocation. Local C-locale Bash arithmetic counts UTF-8 output bytes correctly. Policy order, cut notices, and fallback output keep their previous behavior.
- Regression: `core/scripts/tests/inject-policy-output-trim-performance.test.sh` measured 248 `tail` launches with the base hook and 0 with the optimized hook on 250 synthetic matches. It also checks UTF-8 output ceilings and emission stats.

### Fixed — Codex and Grok hook adapter dispatch overhead (HP-1, 2026-09-24)
- Shared registry prefilters and event-level watchdog dispatch across the Codex and Grok adapters, avoiding per-hook gate and watchdog processes while preserving hook order, policy checks, disabled-hook handling, and fail-closed matcher behavior. The Claude registry uses the same prefilter helpers.
- Policy-vocabulary matching now shares derived text facts with the policy injector, including completion and key-shaped token signals. First-session injection and in-place policy edits invalidate safely; master-hook runs every registry hook if its shared dispatcher library cannot load.
- Codex `apply_patch` per-file events query Edit before Write so Edit-specific hooks still run when a Write prefilter would skip them; shared hook records remain de-duplicated.
- Regression coverage: `core/scripts/tests/hook-adapter-prefilter-watchdog.test.sh`; adapter integration fixtures now include the shared helpers and exercise matching, non-matching, and dual-matcher payloads.

### Fixed — tool-write hook passes same-company project switches to prd-sync (F14, 2026-09-23)
- `core/hooks/PostToolUse/35-work-mesh-tool-writes.sh` used to exit when the written project slug differed from the session's bound project. A write of `companies/<same-company>/projects/<other-slug>/prd.json` now still calls `hq mesh context prd-sync` (one flight per session, same lock as today) so hq-cli can rebind and emit against the new project. Writes to other files in another project stay skipped. Cross-company stays skipped.
- Regression: `core/scripts/tests/work-mesh-tool-writes-bind.test.sh` (bound to A, write B/prd.json same company → prd-sync; B/note.md → not invoked; other company → not invoked).

### Added — worker-folder policy injection (2026-09-23)
- `inject-policy-on-trigger.sh` now accepts `HQ_POLICY_WORKER_DIR` for a worker profile's `policies/` directory. Worker policies take precedence over company, repo, personal, and core policies; company worker directories load only for the matching session company. The hook exposes `# hq-capability: worker-policy-dir v1` for lane launchers.

### Fixed — case-insensitive policy trigger identifiers (2026-09-23)
- Trigger identifiers now match the lowercase facts produced by `derive-trigger-facts.sh`, including in the inline hook evaluator and trigger linter. Existing policy files remain unchanged.

### Fixed: UserPromptSubmit hook latency (2026-09-23)
- An exact Monitor timeout notice skips request routing, session titles, update checks, repo sync, lane monitoring, and grounding. Policy injection and turn-start still run. Other prompts use the normal dispatch. The injector reads matched hard-policy bodies in one AWK pass. The lane monitor makes fewer `jq` calls and includes AssistantIntent facts in its evaluation-cache key.
- Regression coverage: `core/scripts/tests/inject-policy-batched-bodies.test.sh`, `core/scripts/tests/master-hook-monitor-notification-fast-path.test.sh`, and `core/scripts/tests/lanes-senior-monitor-cache-budget.test.sh`.

### Fixed — writing in a project folder binds the session (US-040, 2026-09-23)
- `core/hooks/PostToolUse/35-work-mesh-tool-writes.sh` reads `file_path` on Write/Edit/MultiEdit. A path under `companies/<co>/projects/<slug>/` in the session company binds a `needs_project` session through `hq mesh context bind-project`, detached. The success marker is written only after the bind exits 0; a backoff file limits retries. Writing that project's `prd.json` runs `hq mesh context prd-sync` when supported, one flight per session with coalescing.

### Fixed — register-project on an older hq-cli (US-039, 2026-09-22)
- `core/scripts/register-project.sh` needs `hq mesh project ensure`, which shipped in hq-cli 5.139.0. It probes `hq mesh project ensure --help` instead of parsing a version string. When that probe fails it exits non-zero, says the project stays local until hq-cli 5.139.0 or newer is installed, and sets `pending_registration` on the company `board.json` entry. SessionStart (`core/hooks/SessionStart/35-work-mesh-session-start.sh`) retries at most three pending projects for the bound company once the CLI has the subcommand. The retry is detached (`nohup`, log under the temp dir, mkdir lock so only one retry runs per company) and is not on the session-start path.

### Added — offline preflight fixtures (US-016, 2026-09-22)
- SessionStart accepts only the classifications hq-cli emits for offline preflight. The allow-list is `core/hooks/SessionStart/preflight-fixtures.json`, vendored from `hq-cli` `contracts/preflight/v1/fixtures.json` (contractVersion 1). A result outside that set is rejected and does not bind the device default. `core/scripts/check-preflight-fixtures.sh` diffs the vendored copy against an installed hq-cli when one is present. Bump contractVersion on both sides together.

### Fixed — Work Mesh tool-writes hook preserves session binding (2026-09-21)
- **Work Mesh: the tool-writes hook no longer wipes a session's company, project and task binding on every edit.** `core/hooks/PostToolUse/35-work-mesh-tool-writes.sh` rewrote `~/.hq/work-context/sessions/<sid>.json` with a fixed five-field stub on every Edit/Write/Bash redirect, dropping `companyUid`, `companySlug`, `projectId`, `taskId`, `startedAt`, `bindingEpisodeId`, `decision` and the CLI's `contextStatus`. On macOS/Linux the next reconcile re-established the company (attribution flickered); on Windows nothing repaired it and attribution was lost for the session. The hook now calls `work_mesh_live_bump_tool_writes` from `core/scripts/lib/work-mesh-live-hook.sh`, which changes only `toolWrites` and `updatedAt` (jq when available, pure-bash in-place edit otherwise), creates the same minimal stub when the file is absent, leaves a file it cannot parse untouched, and keeps temp+mv and mode 600. Because hq-cli writes the same file without a lock (tmp + rename), the helper takes a `<path>.lock` mkdir lock (bounded ~200ms wait, stale reclaim after 5s; bump skipped if the lock cannot be taken) and re-reads the file right before its rename so a reconcile write landing mid-bump is merged instead of overwritten.
- Regression suite: `core/scripts/tests/work-mesh-tool-writes-preserve.test.sh` (seeded compact/pretty state with and without jq, absent-file stub, missing counters, malformed JSON, contextStatus bound, concurrent writer mid-bump, held and stale locks; picked up by the `work-mesh-tests` pr-checks job).

### Fixed — default company anchors sessions and planning (US-008)

- Sessions and company-anchoring skills now use an enabled device default company when no explicit prompt or session company exists. SessionStart records `company_source: device_default`; fleet identities, disabled defaults, and `needsChoice` states remain unbound and open the normal chooser. At HQ root, `/plan` now files company work under the selected company and can complete Work Mesh registration.

### Fixed — owner-authorized local AWS profile is not blocked in interactive sessions (feedback 2305, 2026-09-19)
- **`hq-load-company-hard-policies-on-mid-session-bind` no longer treats every session as a vault-only HQ agent.** Unattended HQ agents (fleet, Outpost jobs, scheduled/cron/background, `HQ_UNATTENDED`) still take production AWS credentials only via `hq secrets exec` and still have no local AWS-profile fallback. An interactive assistant may use a named local AWS profile when a verified company member explicitly names it, the name matches the company manifest `aws_profile` (or a company-documented profile), and `aws sts get-caller-identity` confirms the account — without reading `~/.aws/credentials` or printing secrets. Cross-company profile fallback stays forbidden. `credential-access-protocol` cites the same split.
- Regression suite: `core/scripts/tests/hq-load-company-hard-policies-on-mid-session-bind.test.sh` (run from `ralph-orchestrator-policy.test.sh` in pr-checks).

### Fixed — fleet agents can use `/deploy` with their machine identity (2026-09-19)
- **`/deploy` now recognizes readable machine credentials and uses `hq-auth-refresh` to mint a session without browser login.** It sends the Cognito ID token to hq-deploy and vault membership resolution so the agent identity claims select its company membership. Agents with no active company membership now receive an explicit administrator action instead of attempting a personal-scope deploy. This ships in the next hq-core release; the fleet self-update runs about every six hours and re-runs `hq rescue --hq-root` to refresh the agent HQ root.

### Fixed — env-dump hook blocks redirected dumps (DEF-026 follow-up, 2026-09-19)
- **`block-env-dump.sh` no longer lets a dump through just because stdout is redirected.** The matcher treated end-of-command or a pipe as the only dump tail, so `printenv > file`, `printenv >> file`, `printenv>/file`, `printenv 1>file`, `env > file`, `set > file`, `declare -x > file`, and `docker exec … printenv > file` returned 0 and could write the process environment to disk. Piped forms (`printenv | tee file`) were already blocked. The dump tail now includes redirection (`>`, `>>`, `1>`). `printenv VAR` and `env VAR=x cmd` still pass, including `printenv HOME > file`.
- Regression suite: `core/scripts/tests/block-env-dump.test.sh` (bare, piped, redirected, tee'd; hook-gate + master-hook under every profile).

### Fixed — env-dump hook is on the live PreToolUse path (DEF-026, 2026-09-19)
- **`block-env-dump.sh` now ships in the scaffold and is registered.** Launch QA found the owner's copy blocked bare `printenv`/`env` when invoked directly, but the hook was missing from `hook-registry.json` and the three `hook-gate.sh` profile lists, so `master-hook.sh PreToolUse` allowed the dumps. The hook now blocks bare `printenv`/`env`, `set` with no args, `export -p`, `declare -x`, `cat /proc/self/environ`, and dumps piped into other commands (`env | grep -c`); `printenv VAR` and `env VAR=x cmd` still pass. Wired in `hook-registry.json` (Bash matcher, next to `detect-secrets`), all three hook-gate profiles, and the Codex/Grok adapter fallback list. JSON block payloads use `jq --arg`.
- **Cursor scaffold (DEF-002).** The template now includes `.cursor/rules/hq.mdc` (Cursor 0.47+ / 3.x MDC project rules, `alwaysApply`) pointing at `.claude/CLAUDE.md`, and `core/core.yaml` lists `.cursor/` as locked + replace-from-staging so `create-hq` / `/update-hq` ship it.
- Regression suite: `core/scripts/tests/block-env-dump.test.sh` (hook-gate + master-hook under minimal/standard/strict; wired into `pr-checks`).

### Fixed — shipped `permissions.defaultMode` is `auto` again (2026-09-18)
- **v15.0.146 changed the shipped default permission mode from `auto` to `plan` without notice.** The change was one line inside an unrelated hooks fix (`020f891f`) and was not intended. Every `hq rescue` or `/update-hq` run since then reset operators to Plan mode, and PR #772 added a healer step that rewrote `auto` back to `plan` on every run. This restores `auto` in `.claude/settings.json`, removes the healer rewrite so `restore-hook-settings.sh` leaves `defaultMode` alone, and flips the release contract check to require `auto`. Policy `hq-claude-code-default-mode-plan-not-auto` is rewritten (v3) to document `auto` as the shipped default, forbid healers from touching `defaultMode`, and drop the advice to set `auto` in `settings.local.json`, which Claude Code ignores. Operators who were put into Plan mode: run `/update-hq` once, or switch the mode picker in the Claude desktop app.
- **v4 of that policy names the Auto hatch that local settings still ignore.** Claude Code does not honor `defaultMode: "auto"` from project or `.claude/settings.local.json`. If Plan still returns after `/update-hq`, set `permissions.defaultMode` to `"auto"` in `~/.claude/settings.json`, or use the mode picker. Do not tell operators that the local file alone restores Auto.

### Fixed — Browser MCP coordinate clicks on Google Docs canvas (2026-09-18)
- **Do not click canvas apps from screenshot coordinates.** Claude-in-Chrome `computer:left_click` aimed from a reported screenshot frame (1277x952) landed ~30% low/right on the Google Docs canvas. Policy `hq-prefer-agent-browser` v4, `core/knowledge/public/agent-browser/`, and the PreToolUse MCP nudge now require snapshot/find refs for DOM controls and keyboard for canvas text.
- **Unscoped `type` can write into the live document body.** A find-box type inserted stray text into a team Doc and autosaved. Confirm focus with a DOM ref or a keyboard-opened control before typing.
- **agent-browser cannot reuse a logged-in Chrome Google session.** Google Workspace needs headed sign-in, then `state save`. The MCP fallback hook now warns even when agent-browser is missing (the path that produced the mistype). Regression: `core/scripts/tests/prefer-agent-browser-canvas.test.sh` (run from the `prefer-native-capabilities` pr-checks job).

### Fixed — update-hq / hq rescue no longer leaves hook wiring only in settings.local.json (2026-09-18)
- **Empty `.claude/settings.json` hook arrays after `/update-hq` are restored.** Rescue can treat shipped `master-hook.sh` lines as local drift, write empty event arrays into `settings.json`, and copy the dispatchers into `settings.local.json`. Deleting that local `hooks` key then disabled every hook. `core/scripts/restore-hook-settings.sh` writes the nine canonical master-hook registrations back into `settings.json` (PATH and other keys stay), and removes the local `hooks` key. `/update-hq` and setup run it after rescue; `check-hq-hooks.sh` fails when the local overlay still carries `master-hook.sh`.
- Regression suite: `core/scripts/tests/restore-hook-settings.test.sh` (run from `hook-settings-release-contract.test.sh` in pr-checks).

### Fixed — Handoff/learn/checkpoint chat reports follow plain-language output (2026-09-18)
- **`/handoff`, `/learn`, and `/checkpoint` no longer paste operator Report fields when the default HQ output style is on.** Those skills' chat templates printed Scope, Dedup, Action, paths, thread IDs, and PIDs even after a successful save (feedback 2286). Default HQ now ends with a short plain line; `/output-style hq-operator` still gets the technical report. Files those commands write stay full prose.
- Regression suite: `core/scripts/tests/skill-plain-report.test.sh` (run from `skill-command-refs.test.sh` in pr-checks).

### Fixed — Stale workers registry no longer advertises missing directories (2026-09-17)
- **Active `core/workers/registry.yaml` rows whose path is gone are called out at SessionStart.** A registry entry that points at nothing is discoverable (Read/grep the index) but unusable, which routed an Amass depletions session to a raw ingest script instead of the missing CHANGES worker (feedback_a0ca0cb2). `inject-local-context.sh` now lists those ids and tells the session not to treat them as available. Helper: `core/scripts/lib/workers-registry.sh`.
- **`/hq-sync` regenerates the workers registry after a completed sync.** `hq reindex` is path-gated on in-session edits and does not run after an out-of-band pull, so the index could stay stale when worker directories were never downloaded or were pruned. `/run` and `/startwork` skip missing paths instead of inventing a fallback.
- Regression suite: `core/scripts/tests/workers-registry-missing.test.sh` (runs from the `manifest-nested-parse` pr-checks job).

### Fixed — Windows sequential qmd vsearch no longer downloads a GGUF model in-turn (2026-09-15)
- **Cold `qmd vsearch` / `query` / `embed` / `pull` is blocked in the foreground** when `~/.cache/qmd/models/` has no GGUF. First use auto-downloads ~300MB–2GB and stalled a Windows Git Bash prompt for more than two hours (cli 5.114.0, core 15.0.136) after `/learn` ran an in-turn vsearch dedup. In-turn search and `/learn` dedup use `qmd search` (BM25). Embeddings go through `hq index background` or `run_in_background: true`. Hook: `.claude/hooks/block-qmd-model-download.sh`. Escape hatch: `HQ_ALLOW_QMD_MODEL_DOWNLOAD=1`.
- **`hq feedback --body-file` on Windows Git Bash now passes a native path.** `mktemp -t` yields `/tmp/...` which the native `hq` binary cannot read (`body must not be empty`). `/hq-bug` converts with `cygpath -m` in the same Bash call. Helper: `portable_native_path` in `core/scripts/lib/portable.sh`.

### Fixed — master-hook empty json_outputs no longer downgrades PreToolUse exit 2 (2026-09-15)
- **Layered PreToolUse blockers that exit 2 with plain-text stderr keep exit 2 on macOS bash 3.2.** `.claude/hooks/master-hook.sh` ran `for jo in "${json_outputs[@]}"` under `set -u` with no empty-array guard. When no dispatched child emitted a JSON object — the normal path for `10-Edit,Write,MultiEdit--block-repo-edits-use-worktree.sh` plus the browser-nudge sibling — bash 3.2 aborted after `exit_code` was already 2, and the process returned 1 (a non-blocking error). The scan, timeout-warning prepend, and multi-JSON merge now use the same `${arr[@]+"${arr[@]}"}` idiom as the hooks dispatch loop. Hooks registered directly through `hook-gate.sh` were never affected. Regression suite: `core/scripts/tests/master-hook-empty-json-outputs.test.sh`.

### Fixed — `claude-bg-shell-pressure-reap` v2: detach recipe that detaches, narrower rule (2026-09-15)
- **The detached-waiter recipe now actually detaches.** v1 recommended `setsid nohup <deadline> <script> & … disown`. On Linux, launched with `&` from the tool shell, `setsid` is not a process-group leader, so it calls setsid(2) in place and stays the shell's child (`ppid` is the shell, not 1). The recipe is now `setsid --fork sh -c 'd=$1; shift; echo $$ >"$d/poll.pid"; exec <deadline> "$@"' _ "$dir" <command> [args...]`. It forks into a new session, clears any stale PID file first, passes every argument through, waits (bounded) for the PID file because `setsid --fork` returns before the child writes it (missing on 8 of 20 immediate checks), and requires `ps -o ppid=` to no longer be the launching shell (usually 1; a systemd user subreaper can also adopt it).
- **Narrower, stronger rule 3.** Nine hours after v1 shipped, sessions that received it kept idle-waiting with harness-tracked background loops, because v1 only forbade re-arming after a kill. v2 forbids idle-waiting on external state (logs, CI, deploys, lanes) with a harness-tracked background task. Long builds and test suites that do real work stay allowed as background tasks, consistent with `hq-foreground-timeout-killed-by-harness-deadline`.
- `claude-bg-shell-pressure-reap-trigger.test.sh` now executes the documented recipe verbatim, with a short deadline and a multi-argument command. It asserts the PID file appears, `ppid` is 1, and every argument arrives. It still rejects the in-place `setsid nohup` form.

### Added — Policy: background Bash tasks killed "because the system is running low on memory" (2026-09-15)
- **New hard policy `claude-bg-shell-pressure-reap`.** Idle `run_in_background` Bash pollers were being killed dozens of times with this message while `free` showed 34 GB available. The killer is Claude Code itself, not kernel OOM, cgroups, or oomd: its bundled Bun runtime arms a PSI trigger (`some 150000 2000000` on `/proc/pressure/memory`), and the CLI kills tracked background shells in sessions idle for 30+ minutes when that trigger fires. The policy explains how to diagnose it (PSI and refaults, not `free`), forbids re-arming the same loop, points to pollers that survive (Monitor, or a detached process with a wake path), and documents the operator-only `CLAUDE_CODE_DISABLE_BG_SHELL_PRESSURE_REAP` opt-out. It fires on any harness-tracked background Bash call (`run_in_background`, surfaced at most once per session by the injector's dedupe ledger) and on prompts about low-memory or OOM kills of background tasks. To support that, `derive-trigger-facts.sh` now emits a structured `run_in_background` fact for PreToolUse Bash calls with `run_in_background: true`, so policies can tell a backgrounded command from the same command run in the foreground. Regression suite: `core/scripts/tests/claude-bg-shell-pressure-reap-trigger.test.sh`.

### Fixed

- Delegation verifies exact ACL identities using HQ CLI 5.109.7+, recovers grants that committed despite an error response, and publishes the final owner and dossier before sending. Stale receipts, concurrent verification and delivery, and failed state writes block notification. Uncertain DM outcomes remain pending reconciliation; recipient access and Work Mesh ownership are reported separately.

- `work-mesh-live-hooks.test.sh` no longer flakes on loaded CI runners. The
  wall-clock `adj_p95 < 20ms` assertion is now informational on CI
  (`GITHUB_ACTIONS`/`CI` set), and off CI it runs only when the 1-minute load
  is under half the CPU count and the bash-true baseline p50 is at most 10ms.
  `cpu_p95 < 20ms` (user+sys) remains asserted everywhere;
  `HQ_WORK_MESH_FORCE_WALL_ASSERT=1` forces the wall assertion. Motivated by
  PRs #698 and #701 failing with `adj_p95=229ms` at load 0.72/2 on a 2-CPU
  GitHub runner while the same job passed on re-run.

### Fixed — Safety hooks (CEEL self-audit follow-up, 2026-09-07)
- **`context-warning-50.sh` is retired for real.** The 50% context Stop hook printed a mandatory checkpoint directive to stdout, but Claude Code does not deliver Stop-hook stdout to the model, so the directive was never seen (confirmed on a session that fired it at 10:20 and ran until 13:27 unaware). Its threshold was also a transcript-size heuristic (1.75 MB with the default window), uncalibrated against real usage. The July 2026 recalibration (PR #436) retired it, but that PR was closed by an age-based backlog sweep and the local deletion was restored by sync, leaving the hook registered. It is now unregistered from `.claude/settings.json` and `hook-gate.sh`, left in place as an inert stub so stale references no-op, and checkpointing keeps its one mechanical trigger: PreCompact (`auto-checkpoint-precompact.sh`), whose output the model does receive. `core/scripts/tests/context-checkpoint-hooks.test.sh` now pins the retirement (silent at any size, not registered anywhere) alongside the PreCompact directive.
- **`detect-secrets.sh` scans file writes, not just Bash commands.** Since March the detector guarded only `Bash`, and three policies documented "write it with the Write tool instead" as the sanctioned recovery from a false positive — so a real secret written into a file under `companies/` (synced to the vault and to teammates) was never scanned. The same patterns and the same false-positive escapes now apply to `Write` content, `Edit` / `MultiEdit` `new_string`, and `NotebookEdit` `new_source`; the block message names the tool and points at the vault workflow. Example keys in docs and tests must look fake or be assembled from fragments. Regression suite: `core/scripts/tests/detect-secrets-file-tools.test.sh` (new, wired into `pr-checks`).
- **`mandatory-scope-authorizer.sh` covers file mutations.** The cross-company guard was registered for `Read`, `Grep`, `Glob`, and `Bash` only, so a session bound to one company could write into another tenant's folder with the editing tools while the identical path was blocked in Bash. `Write`, `Edit`, `MultiEdit`, and `NotebookEdit` now go through the same session-identity and path rules; read-side behaviour is unchanged and deliberately strict (see the hook header for the 2026-08-19 incident). Regression coverage: cases `[24]`–`[26]` in `core/scripts/tests/mandatory-scope-authorizer.test.sh`.
### Changed — Policy injection is an index with retrieval on demand (2026-09-07)
- **No more count cap; every matching policy is listed.** `inject-policy-on-trigger.sh` now emits one index line per matching policy (id, tier, scope, one-line summary) with no 16-slot cut. Only HARD rules that matched *this* event (reactive) carry full text, inside the 5 KB budget; always-on baseline rules are index lines too. The whole emission stays under the 8,000-byte host ceiling, and the trailer tells the agent to pull a rule's full text (`qmd get <slug>` or the file) before acting in its area. `HQ_SESSION_POLICY_CAP=<n>` restores the legacy count cap for box preflight. Rationale: one session fired 1,466 policies through triggers that match on any word, so body injection could never fit the pipe; an index of all matches plus retrieval of the few that matter is the model Claude Code, Cursor rules, and skills already use.
- **Ranking by specificity.** Within each reactive/baseline and hard/soft group, a policy whose `when:` matched more distinct facts (`deploy && vercel && indigo`) ranks above one that matched fewer (`deploy`); scope order is the tie-break.
- **Retrieval is now measured.** New PostToolUse hook `record-policy-retrieval.sh` (Read + Bash) records when a session pulls a policy's full text into `workspace/orchestrator/policy-retrieval-state/<session>.txt`. `policy-age-report.sh` exposes it as `retrieved`, the usage signal retirement should key on.
- **Retirement is a state, not a deletion.** `core/scripts/policy-retire.sh <slug> --reason …` sets `status: retired` (with who/when/why) and `--restore` reverses it; `--from-report <age-report.json> --class <never-fired|dormant|stale-refs|single-incident-old> --yes` retires a whole candidate class. The loader, the company-bind digest, and the age report all skip retired policies. The loader also skips HQ Sync conflict twins (`*.conflict-*`) by filename.
- **A delivery benchmark exists.** `core/scripts/policy-benchmark.sh live` reports truncated hook outputs, sessions, policies fired and retrieved per session, and the retrieval rate for the last N days; `policy-benchmark.sh scenarios --file <json>` runs the loader against scenario prompts and scores recall, full-text delivery for hard rules, and bytes under the ceiling. Behavioural compliance (did the agent obey) still needs live agent runs and is the follow-up.
- **Core change tests are written down and include live runtimes.** `core/docs/hq/CORE-CHANGE-TESTS.md` lists the four layers: CI unit/contract suites, the new `core/scripts/tests/harness-live-smoke.sh` (one real headless turn each in Claude Code, Codex, and Grok Build, asserting hooks fired and every reminder stayed under the host ceiling via the new per-event `workspace/orchestrator/policy-emit-stats` ledger), the agents-v2 fleet canary drill (`--fleet`), and the delivery benchmark trend.
- **Retirement mechanism hardened after its first real run.** Only `core/`, `.claude/`, `companies/<co>/` references are judged (personal/, workspace/, repos/ are environment-specific); runtime dirs and placeholder names are ignored; a same-stem sibling (`foo.sh` → `foo.mjs`) is a rename and a needs-fix, lines that say a path is deleted/legacy/not-to-be-used are not dependencies, and a rule is retired for staleness only when every judged reference is gone. `policy-retire.sh --auto` (human on the loop) writes one dated report per day, appending a section per run, and `/hq-checkup` runs it.
- Removed the last "context feels heavy / context is precious / session feels long" prose (remnants of the closed July recalibration PR #436) from `/checkpoint`, `/setup`, and the auto-checkpoint spec; PreCompact is the only checkpoint trigger.


### Changed — Policy delivery: ranked, under the host ceiling, and measurable (CEEL self-audit follow-up, 2026-09-07)
- **Every policy reminder now fits under Claude Code's hook-output ceiling.** Claude Code persists hook stdout above ~10,000 bytes to a file and shows the model a ~2 KB preview; the rest is lost for that turn. One install had 3,341 such truncated outputs, most from `inject-policy-on-trigger.sh` (hard-rule full-text budget 16 KB) and the company-bind digest in `hq-session.sh` (40 KB). Defaults are now 5,120 / 2,048 bytes per policy for the loader and 7,168 for the digest, and the loader enforces an absolute `HQ_POLICY_OUTPUT_CEILING_BYTES` (8,000) on its whole emission: over it, hard policies fall back to summary lines with a notice; still over, lower-ranked lines are cut and counted. Ledger recording moved ahead of emission so the fallback never double-records. `core/scripts/tests/inject-policy-output-ceiling.test.sh` fails if any default is raised past the ceiling.
- **Hard rules rank ahead of soft ones under the count cap.** The 16-slot cap cut in glob order, so a hard rule about production credentials could lose its slot to a soft style note that sorted earlier. Within each reactive/baseline group, `enforcement: hard` is now stable-partitioned first; scope order (company > repo > personal > core) is preserved inside each tier.
- **`core/scripts/policy-age-report.sh` gives rule retirement its inputs.** Per policy: sessions fired (from the trigger ledgers), last fired, age, backtick-quoted HQ paths in the rule that no longer exist (an inaccuracy proxy), and single-incident provenance. `--candidates` lists never-fired, dormant, stale-reference, and old single-incident rules with the evidence. It deletes nothing; it is the measurement half of "retire when out of date, fade when unused". Regression suite: `policy-age-report.test.sh`.

### Added — Status truth: done-marks and delegations that can be checked
- **Done-marks carry verified evidence.** The `/run-project` and `/execute-task` return contract gains an `evidence` list (what the worker actually produced: `path:`, `repo-path:`, `branch:`, `url:`; `commits` count automatically). `core/scripts/verify-story-deliverables.sh` checks every claimed reference (and any `deliverables` the PRD optionally declared up front) against disk and git, exits 3 naming anything that does not exist, and with `--write` records the verified references on the story as `evidence[]` — an audit trail that can be re-checked later, which is what the CEEL audit lacked. Deliberately not strict: a story with no evidence and no declaration still passes (reported as unverified); only a claim or declaration that turns out to be absent blocks the flag. Wired into `/run-project` Step 3b.7, `/execute-task` 7a.2, and `/prd` (optional field). Suite: `verify-story-deliverables.test.sh`.
- **Delegation ends in a receipt or a FAILED state.** `core/scripts/hq-delegate-pickup.sh` adds `picked-up` (an acknowledgement, a recipient commit on the handed-over branch, or operator-observed evidence) and `failed` (no evidence within `HQ_DELEGATE_PICKUP_WINDOW_HOURS`, default 72, with the reason). `/delegate` step 10 records it; `/startwork` probes manifests still at `sent`. Suite: `hq-delegate-pickup.test.sh`.
- **Handoff next steps carry ids and can be closed.** `handoff-finalize.sh` normalizes every step to `{id: "<thread>#<n>", status: "open"}`; `core/scripts/handoff-open-steps.sh list|close|reopen` lists open steps across recent handoffs and closes them in place. `/handoff`, `/resumework`, and `/startwork` use it so a step is either closed or still open — never silently re-copied forward. Suite: `handoff-open-steps.test.sh`.

### Added — hq-pack-engineering absorbed into the base release
- **The engineering surface ships in core again, reversing the v15.0.0 extraction.** 24 skills (`/tdd`, `/review`, `/execute-task`, `/architect`, `/diagnose`, `/investigate`, `/run-project`, `/land`, `/ship`, `/prd`, `/deep-plan`, and the rest), 6 workers (`qa-tester`, `security-scanner`, `accessibility-auditor`, `frontend-designer`, `performance-benchmarker`, `site-builder`), 4 knowledge sets (Ralph, agent-browser, ai-security-framework, dev-team), 3 policies (`e2e-testing-standards`, `hq-bugfix-requires-tests`, `hq-no-test-shortcuts`), and 3 hooks now ship with hq-core. Nothing needs installing: a lean greenfield install gets the full engineering surface, and the pack-install lines previously printed by `/plan`, `/ideate`, `/strategize`, and `/tutorial` are gone because the commands always resolve. Rationale: core's own charter already treated these guardrails as non-negotiable, so gating them behind an optional install left core asserting rules it did not ship.
- **`hq-pack-engineering` is no longer a recommended package** and has been dropped from `core/core.yaml`. Its `auto_install` conditional (the v15.0.0 transparent-extraction gate for upgraders) went with it, along with the test that covered only that predicate.
- **Upgraders: remove the now-redundant pack.** `/update-hq` deliberately preserves `core/packages/` across an upgrade, so the old pack is **not** removed for you and will sit alongside the native copies. `scan-packages.sh` refuses to clobber the shipped files, so nothing breaks — but clean it up once with:
  ```bash
  hq packs uninstall hq-pack-engineering
  ```
- **Defects fixed in transit**, all caught by core contracts the pack was never checked against: `/land` and `/land-batch` shipped `agents/openai.yaml` without the required `interface:` mapping; six skills declared `allowed-tools` that did not cover the concrete commands they document; `/outpost-host` invoked `host-app.sh` through its old `core/packages/...` path, which ceases to exist on uninstall; `/run-pipeline` documented commands prefixed with a hardcoded `cd /Users/{your-name}/Documents/HQ`; and `/review` pointed users at `/pr`, a command that ships nowhere.
- **`core/policies/hq-prefer-agent-browser.md` was NOT taken from the pack.** Core's copy is newer (hard enforcement, tier 1, the auto-install product direction); the pack carried a stale soft fork. The pack's `knowledge/agent-browser/auth-profiles.md` **was** taken — it adds the vault-backed `hq secrets exec` patterns and drops a hardcoded password from the worked example.
- **`hq-pack-policies-excluded-from-core-release` is narrowed, not retired.** It still keeps builder/admin-only content (`hq-pack-admin`) out of the base release, which `core/core.yaml` depends on, but now distinguishes that from an adopted capability pack, which may be promoted. This promotion is recorded as the worked precedent.

### Fixed — Active-run coordination
- **`block-on-active-run.sh` again consults the repo-run registry under the resolved root.** Since v15.0.112-beta.3 (commit `7f4ac726`), which added shell-command parsing, the hook sourced its helper library with `. "$HQ_ROOT/core/scripts/hook-lib.sh" 2>/dev/null || true`. Sourcing a **missing** file is fatal in a non-interactive bash — the `|| true` guard is bypassed — so on any resolved root lacking `core/scripts/hook-lib.sh` (fresh installs, git worktrees, or a `CLAUDE_PROJECT_DIR` pointing at a non-standard tree) the PreToolUse hook exited `rc=1` before reaching the ownership check, silently disabling cross-session Edit/Write/Bash blocking. The source is now guarded by a `[ -r ... ]` readability test so a missing lib degrades gracefully instead of aborting the hook. Regression coverage: case `[6]` of `core/scripts/tests/hook-path-resolution.test.sh` (fake root without `hook-lib.sh`) now also asserts a clean `rc=0`, pinning the source as non-fatal.

### Fixed — Autosave and handoff durability
- **HQ autosave and the handoff finalizer no longer fail silently (feedback_b16e277b).** `hq-autocommit.sh` shipped with `|| exit 0` on every git call and sent all output to `/tmp`, so an orphaned `.git/index.lock` stopped autosave for four hours while producing no signal anywhere — which read as a healthy quiet system. Git failures are now recorded in `workspace/logs/hq-autocommit.log` and warned about once per session per cause; deliberate no-ops (nothing staged, excluded path, live lock contention) stay silent as before, and a failure still exits 0 so it never blocks the editor (`HQ_AUTOCOMMIT_STRICT=1` makes it exit non-zero for diagnostics). A lock older than five minutes is called out as stale rather than treated as ordinary contention. `handoff-finalize.sh` used to emit `hq_committed:false` inside an exit-0 payload with the staged paths listed as `committed_paths`; it now reports `hq_commit_status` (`committed` / `nothing-to-commit` / `failed` / `stage-failed`), lists `committed_paths` only when the commit actually landed, carries git's message in `hq_commit_error`, reports unstageable paths in `stage_failures`, and exits **4** whenever the handoff is not durable — including the held-`index.lock` shape where every `git add` fails, nothing is staged, and no commit is even attempted. Regression suites: `core/scripts/tests/hq-autocommit.test.sh` (extended) and `core/scripts/tests/handoff-finalize-commit-status.test.sh` (new), both newly wired into `pr-checks`.

### Fixed — Agent runtime
- **Codex fleet reply capture (AE incident 2026-07-28).** codex-cli 0.145.0 can end a run with no final agent message on stdout (long runs finishing on hook/auto-checkpoint activity), which the session engine read as "no reply" — completed answers were discarded and users saw a task-failed message. The codex adapter now passes `--output-last-message` on both `codex exec` and `codex exec resume`, and `hq-agent-session.sh` resolves the reply through a fallback chain: provider stdout → `last-message.txt` → the last stderr `codex` block (codex-only, last resort; a genuinely empty run still fails honestly). Regression suite: `core/scripts/tests/hq-agent-session-last-message-fallback.test.sh`.
- **`check-hq-hooks.sh --require-ledger` is now runtime-aware for agents-v2 (hermes) fleet boxes (A5-SMOKE / live drill 2026-09-04).** The ledger assertion is unchanged — a present `workspace/orchestrator/policy-trigger-state/<session>.txt` still reads `OBSERVED` (exit 0), a missing one `NOT OBSERVED` (exit 2), same exit codes and same `hq doctor`-compat mapping. What changed is the recovery guidance: an agents-v2 box writes that SAME ledger through the SAME `.claude` hooks (dispatched by the on-box `hq-agents-v2-hook-adapter.sh`), but only during a live hermes turn, so a box that has taken no turn yet legitimately reads NOT OBSERVED. The checker now detects such a box (runtime marker `${HQ_RUNTIME_MARKER_FILE:-/var/lib/hq-agent/runtime.json}` `runtimeMode=="agents-v2"`, or the adapter installed under the tree at `.agents-v2-hooks/hq-agents-v2-hook-adapter.sh`) and prints v2-appropriate steps (drive one live Slack/`hq dm` turn, then re-run) instead of the Claude Desktop/SDK steps that misled operators into thinking hooks were broken. Regression coverage: new case `[18]` in `core/scripts/tests/hook-health-check.test.sh` (v2 guidance on both detection signals, identical OBSERVED/NOT OBSERVED assertion, no Claude-CLI leak, default runtime unchanged). The companion adapter-side proof lives in hq-agents-v2 (`hooks/tests/test-agents-v2-hook-adapter.sh`).
- **`check-hq-hooks.sh --require-ledger` now self-attests OBSERVED on an agents-v2 box under the `hq doctor` path (A5-SMOKE follow-up, live drill 2026-09-05).** The previous fix only made the *guidance* runtime-aware; the attestation still keyed on `hq doctor`'s `hooks.runtime.enforcement` verdict, which classifies the hermes host as platform "unknown" and refuses to self-attest. On a real HQ tree (where `hq` is present and the checker delegates to `hq doctor`) a v2.17 canary therefore read `NOT OBSERVED` (exit 2) even with a fresh, populated `workspace/orchestrator/policy-trigger-state/<session>.txt` and a fully wired `.claude/settings.json` — the inline fallback already reached OBSERVED on a present ledger, but the doctor path relayed the host-unknown FAIL verbatim. `render_from_doctor` now grants the identical OBSERVED verdict when, and only when, all three hold: the runtime is agents-v2 (`hq_runtime_mode` — runtime marker or the on-box adapter under the tree), `.claude/settings.json` wires `hq-agents-v2-hook-adapter.sh`, and a policy-trigger ledger exists (the exact session's under `--session-id`, otherwise any ledger modified within `HQ_V2_LEDGER_MAX_AGE_HOURS`, default 24h, so a long-dead tree cannot self-attest off a stale file). No non-agents-v2 host changes verdict and every Claude-CLI path stays byte-identical. Regression coverage: new case `[19]` in `core/scripts/tests/hook-health-check.test.sh` drives the doctor path with a stub `hq` reproducing the exact host-unknown verdict (wired v2 + fresh ledger → OBSERVED/exit 0; wired v2 + missing ledger → NOT OBSERVED/exit 2 with v2 guidance; unknown host + ledger → unchanged NOT OBSERVED; stale ledger gated without `--session-id` but self-attested with it).
- **agents-v2 attestation signal 2 now keys on the hermes runtime config, not `.claude/settings.json` (A5-SMOKE follow-up, live drill 2026-09-05).** The prior `[19]` fix asserted `.claude/settings.json` wires `hq-agents-v2-hook-adapter.sh`, but on a real agents-v2 box it never does: the v2 runtime's shell-hook dispatcher (`agent/shell_hooks.py`) reads a `hooks:` block from `~/.hermes/config.yaml` that invokes the adapter, and the adapter merely *reads* `.claude/settings.json` to fan out to the classic `hook-gate.sh` hooks. On the v2.17 canary (`i-0277243ad3aed8109`) `settings.json` had 0 adapter refs / 94 `hook-gate.sh` refs while `~/.hermes/config.yaml` wired the adapter across 7 events, so the old grep could never fire. Signal 2 (`hq_runtime_config_wires_v2_adapter`) now requires BOTH the adapter installed under the tree at `.agents-v2-hooks/hq-agents-v2-hook-adapter.sh` AND the runtime config at `${HQ_HERMES_CONFIG_FILE:-~/.hermes/config.yaml}` invoking it. All three signals are still required, no non-agents-v2 host changes verdict, and every Claude-CLI path stays byte-identical. Regression coverage: `[19]` fixtures in `core/scripts/tests/hook-health-check.test.sh` rebuilt to mirror a real box — `settings.json` wiring the classic `hook-gate.sh` hooks (not the adapter), the adapter present under the tree, and `~/.hermes/config.yaml` wiring it via `HQ_HERMES_CONFIG_FILE`.

### Changed — Tooling
- **`.gitattributes` forces LF for text on every OS** (`* text=auto eol=lf`) plus explicit `binary` rules for images/fonts/archives. Prevents Windows checkouts from materializing CRLF under locked core paths, which made desktop Core Drift report mass false "Modified" files against LF release blobs. macOS/Linux behavior unchanged (already LF).
- **`core/scripts/normalize-eol-lf.sh`** — one-shot repair for *existing* Windows worktrees that already have CRLF on disk after the attributes change (pull alone does not rewrite unchanged files). Force-rechecks out tracked paths under `eol=lf`. Wired into `/update-hq` post-rescue. Refuses a dirty tree.

### Added — Skills
- **`/new-agent` — provision a fleet agent end-to-end.** One flow from "agent exists somewhere" to "verified capable for a defined job": resolves identity + membership, checks the company is cloud-backed, derives a capability manifest from the job (read-only by default, payment-key scope verified by prefix before sharing), issues secret/file grants with the field-tested CLI syntax (agent-email principal form, required `--permission`), generates a runtime bootstrap block for the layers grants can't reach (team-vault join, MCP registration), writes a mission brief into `companies/{co}/knowledge/agents/` (a synced path — unknown top-level dirs are silently excluded by sync), and gates "done" on the agent confirming a probe checklist from its own runtime. Repair mode diffs existing access and grants only gaps.
- **`/new-hire` — onboard a human teammate end-to-end.** Invite with role, groups-before-per-person-shares, least-privilege secret/file grants, an onboarding packet written into the team vault, an approval-gated welcome message, and follow-through until membership is active and the setup checklist is confirmed. Top-up mode brings an existing member's access up to their role without re-inviting.
- **`/project-summary` — visual project artifact + auto-deploy.** New skill that reads a project's `prd.json` (plan mode) or `brainstorm.md` (deck mode), renders a self-contained branded `index.html` on the company's design pack (falling back to a shipped neutral theme when none is bound), and deploys it gated via hq-deploy, returning a link. Plan mode renders objectives, the story-map, phasing, and auto-detected UX mockups (user-facing products) or an architecture diagram (backend/infra). Deck mode renders the framing, premise verdict, what-we-know/don't, an options comparison with the recommended approach highlighted, and the recommendation. Idempotent (stable per-project app name → stable URL); deploy failures are non-fatal to the caller.

### Changed — Skills
- **`/new-agent` documents the Agents v2 (create agent v2) branch.** Create mode now surfaces `--provider agents-v2` on `hq agents provision`, and a new "Agents v2 branch" section walks the two-phase delivery — provision → ready → `install-agents-v2-runtime` (the hq-pro operator script, dry-run by default, `--commit` to act, `plan|install|activate|rollback|status` with `--artifact-key`/`--sha256`) → the v2 probe checklist (unit active, `runtimeMode=agents-v2`, socket connected, heartbeat active, plus the legacy inbox watcher still active) and a live DM round-trip. Notes that the codex/grok brain CLI sign-in is a human step.
- **`/brainstorm` now auto-deploys a research deck (Step 6.6).** On completion, brainstorm invokes `/project-summary … --brainstorm` to publish a visual deck of the findings and surfaces the live link in its confirmation. Non-fatal: a failed deploy logs a one-line skip and never blocks the brainstorm.

## [15.0.0] — BREAKING — engineering surface extracted

### Added — Skills
- **`/hq-share` — Claude-drafted note pre-fill (Step 3.5).** When `/hq-share` is invoked with the shared paths locally readable, the skill inventories the files, drafts a 1–2 sentence factual note describing what's being shared, and confirms with the user (Use as-is / Edit / Skip / Type-my-own) before minting. The accepted draft rides on the share-session URL as `?note=<urlencoded>`; the HQ share form reads it on mount and seeds the note textarea — sender just reviews and approves. New `--no-draft` flag opts out of the draft step entirely. Rule #6 captures the no-speculation drafting guidance. Companion form-side reader shipped in a coordinated HQ console release.

### Changed
- Root structure now keeps user-visible top-level directories to `companies/`, `core/`, `personal/`, `repos/`, and `workspace/`; public HQ docs moved to `core/docs/hq/`.
- Personal/HQ project instructions now point to `personal/projects/`; company projects remain under `companies/{co}/projects/`.
- `core/core.yaml` is the only shipped version manifest; legacy root `core.yaml` is no longer part of the scaffold.
- `/update-hq` now reads public changelog and migration docs from `core/docs/hq/`, with a legacy fallback for older installs.

### Removed (legacy scaffold)
- Removed legacy root `data/` scaffold and root copies of public HQ docs.

### Removed from shipped `core/` (now provided by `hq-pack-engineering`)

- **Skills (17):** architect, clean-worktree, commit-main, deep-plan, diagnose, discover, document-release, execute-task, investigate, land, land-batch, prd, quality-gate, review, run-pipeline, run-project, tdd
- **Workers (6):** accessibility-auditor, frontend-designer, performance-benchmarker, qa-tester, security-scanner, site-builder
- **Knowledge (4):** Ralph (orchestration), agent-browser, ai-security-framework, dev-team
- **Policies (4):** e2e-testing-standards, hq-bugfix-requires-tests, hq-no-test-shortcuts (hard), hq-prefer-agent-browser

### Migration — transparent for upgraders, opt-in for greenfield

Upgrading from `< 15.0.0` requires **no action**: `/update-hq` auto-installs `hq-pack-engineering` (Phase 5d-PRE) before removing the inline copies, then symlinks all contributions back to their bare-name paths via `scan-packages.sh`. `/tdd`, `/review`, `/execute-task`, `qa-tester`, etc. keep working with zero prompts. If the install can't reach the pack, the inline copies are kept in place and a retry command is shown — nothing is lost.

Greenfield (`npx create-hq`) stays lean: the auto-install conditional skips fresh installs. Coders opt in with:

```bash
hq install github:indigoai-us/hq-packages#packages/hq-pack-engineering
```

### Why

Vanilla `hq-core` is an orchestration layer over Claude Code, Cursor, and Codex. The engineering surface assumes a coding workflow — repo, PR pipeline, tests, deploys — which many HQ users (founders, ops, sales, knowledge-work tenants) never touch. Splitting keeps the default scaffold minimal while existing coding installs keep every capability automatically.

### Not changed

- Upgraders keep the full engineering surface (auto-installed); greenfield stays opt-in via `hq install`
- Staying skills (adr, brainstorm, checkpoint, handoff, harness-audit, learn, newworker, plan, retro, setup, startwork) — these reference the moved set; with the pack auto-installed for upgraders the refs keep resolving
- 12 personal-overlay dev policies in `personal/policies/` — those are user-personal, not core, so they stay where they are

### Companion pack

[`indigoai-us/hq-packages`](https://github.com/indigoai-us/hq-packages) — `packages/hq-pack-engineering/` (live on `main`).

## [14.1.0] — 2026-05-13

### Headline
**Team AI OS reframe, session journals, Codex parity, and public policy sweep.** HQ's product description shifts from "personal OS" to "team AI OS." Six new commands land (`accept`, `decision-queue`, `hq-share`, `journal`, `onboard`, `promote`), four new hooks enforce session journal lifecycle and supply-chain safety, and 13 Codex skill bridges close the dual-runtime gap. A narration policy (`quiet-by-default`) silences routine ops. The public policy set is slimmed by 165 files — distilled to the guardrails that matter for distribution. Codex pets arrive with the Indigo Gem mascot.

Fully additive over beta.1. No breaking changes. No migration required beyond `/update-hq`.

### Added — Commands
- **`accept`** — Accept a pending decision from the decision queue
- **`decision-queue`** — Interactive decision queue for batched user decisions
- **`hq-share`** — Mint encrypted share-session URLs via `hq files share` with browser-based ACL picker
- **`journal`** — Manual journal management (open/close/status) for session journals
- **`onboard`** — Guided onboarding flow for new HQ installations
- **`promote`** — Change a member's role on a company (admin+ only, via VaultClient)

### Added — Skills & Codex Bridges
- **13 new Codex skill bridges** — `accept`, `adr`, `architect`, `calibration-report`, `decision-queue`, `diagnose`, `finish-estimate`, `hq-bug`, `hq-share`, `onboard`, `out-of-scope`, `promote`, `track-estimate` — each with `SKILL.md` + `agents/openai.yaml`
- **`journal` skill** — Codex-adapted SKILL.md for session journal management

### Added — Hooks
- **`block-unsafe-package-install.sh`** — PreToolUse hook hard-blocks raw `npm install`/`yarn add`/`bun add` without version pinning; enforces minimum release age for supply-chain safety
- **`journal-due.sh`** — Surfaces journal deadline reminders during active sessions
- **`journal-precompact.sh`** — Captures journal state before autocompact fires
- **`load-journal-index-on-start.sh`** — SessionStart hook indexes active journals for quick lookup

### Added — Policies
- **`quiet-by-default-narration.md`** — Soft policy. Silent on routine ops (install, lint, build, test, fmt), surface only user decisions, irreversible actions, security signals, and blockers
- **`credential-access-protocol.md`** — Hard policy. Manifest lookup → company policies → company settings; never guess credentials
- **`hq-pnpm-min-release-age-supply-chain.md`** — Hard policy. Package installs must respect minimum release age
- **`model-context-window.md`** — Documents context window sizes for model selection
- **`subagent-fanout-budget.md`** — Limits concurrent sub-agent spawning to prevent context explosion

### Added — Scripts & Specs
- **`session-journal.sh`** — Shared session journal helper (194 lines) powering journal lifecycle across skills
- **`token-usage-report.sh`** — Token usage telemetry and reporting (237 lines)
- **`session-journal-spec.md`** — Formal spec for the session journal subsystem at `core/knowledge/public/hq-core/`

### Added — Codex Pets
- **Indigo Gem** — Codex pet mascot with contact sheet, spritesheet, and metadata at `.codex/pets/indigo-gem/`

### Changed
- **Product description reframed** — HQ described as "team AI OS" rather than "personal OS" across CLAUDE.md and core docs
- **`companies/personal/` removed** — Personal namespace relocated to root `personal/` directory
- **`master-sync` expanded** — Now surfaces skills as commands under `.claude/commands/<ns>/`, closing the gap between skill and command discovery
- **Inline nested project workers** — `run-project` builder supports nested worker definitions within project scope
- **`deploy` skill** — Taught about hq-deploy's new third access mode (`private`) with email allowlist seeding and `409 ACCESS_MODE_CONFLICT` handling
- **`hq-share` default behavior** — Share link now surfaces directly in chat by default
- **`update-hq` command** — Recommends smart merge for upstream changes
- **`feedback` skill renamed** — Now `hq-bug` with updated wiring
- **`hq-files` skill** — Documents browser flow, `@all` grants, and capability-URL policy
- **Codex parity** — Default `run-project` builder set to Codex in Codex sessions; clickable question UI preferred; hardened worker-backed routing
- **`.hqignore`** — Removed ignored paths; `.claude/settings.local.json` un-ignored with CI tripwire
- **`companies/_template/`** — Edits now denied by hook

### Removed
- **165 policies removed** — Public policy set slimmed from ~200 to ~35 core guardrails. Removed policies were overly specific, session-scoped, or duplicated by specs/skills. Retained: platform guardrails, security, credential isolation, testing standards, and behavioral fundamentals

### Fixed
- **`manifest.yaml` YAML form** — Switched to block form so `HQ_INDIGO_MCP=1` env append produces valid YAML (was breaking inline flow style)

---

## [14.1.0-beta.1] — 2026-05-12

### Headline
**Journal system, policy sweep, and core consolidation.** Per-project session journals land as a first-class subsystem with shared `journal.sh` skill, auto-capture hook, and hard-enforcement policy. 27 new platform policies codify guardrails for AWS, GitHub, Linear, Slack, Supabase, Vercel, Expo/EAS, and internal tooling. Scripts relocate from root to `core/scripts/`, 8 new INDEX rebuild scripts enable deterministic regeneration, and a personal pack scaffold prepares the `personal/` namespace for user-scoped customization. Core-write protection hooks, a precompact thrashing detector, and Obsidian integration round out the release.

Fully additive. No breaking changes. No migration required.

### Added — Skills
- **`.claude/skills/_shared/journal.sh`** — Shared journal helper with `open`/`append`/`close`/`path`/`attach` subcommands. Powers per-project session journals across 7 skills (brainstorm, deep-plan, prd, plan, startwork, handoff, checkpoint). `attach` persists research and overflow material under the active journal's project tree.
- **`hq-files` skill expanded** — Documents browser flow, `@all` grants, and capability-URL policy for HQ vault file sharing.

### Added — Hooks
- **`block-core-writes.sh` + `block-core-writes-bash.sh`** — Hard block on direct writes to `core/` directory. Prevents accidental mutation of locked core files.
- **`journal-autocapture.sh`** — PostToolUse hook. Tool output exceeding 1 KB (Agent results, WebFetch, WebSearch) spills to `{project_dir}/journal/attachments/` instead of being truncated.
- **`precompact-thrashing-detector.sh`** — Detects repeated autocompact cycles and surfaces checkpoint/handoff options.
- **`context-warning-50.sh`** — Context advisory threshold lowered from 60% to 50% (renamed from `context-warning-60.sh`).

### Added — Policies (27 new)
- **Platform guardrails:** `hq-aws.md`, `hq-github.md`, `hq-linear.md`, `hq-slack.md`, `hq-supabase.md`, `hq-vercel.md`, `hq-vercel-discipline.md`, `hq-eas-expo.md`
- **Security & revenue:** `hq-revenue-critical-three-gate-defense.md`, `hq-share-session-urls-are-capabilities.md`, `hq-slack-verify-scopes-beyond-auth-test.md`, `hq-auth-middleware-whitelist-password-flow.md`
- **Tooling:** `publish-kit-allowlist-and-stage0.md`, `publish-kit-diff-and-reconcile.md`, `publish-kit-source-is-strict-allowlist.md`, `hq-cmd-publish-kit-python-yaml-free.md`, `hq-cmd-publish-kit-rerun-diff-on-scope-narrow.md`, `hq-cmd-stage-kit-settings-json-direct-edit.md`
- **Behavioral:** `decision-queue-one-at-a-time.md`, `e2e-testing-standards.md`, `hq-cmd-brainstorm-deep-mode-suspends-batching.md`, `journal-project-scoped-writes.md`, `paper-mcp-context-isolation.md`
- **Infrastructure:** `hq-deploy-default-style-goclaw-admin.md`, `hq-nextjs-host-redirect-requires-domain-attachment.md`, `hq-oidc-trust-subject-shape-ref-vs-environment.md`, `vercel-deploy-checks.md`

### Added — Scripts
- **8 INDEX rebuild scripts** — `rebuild-all-indexes.sh` (umbrella) + per-domain: `rebuild-companies-index.sh`, `rebuild-company-knowledge-index.sh`, `rebuild-projects-index.sh`, `rebuild-public-knowledge-index.sh`, `rebuild-reports-index.sh`, `rebuild-social-drafts-index.sh`, `rebuild-workers-index.sh`

### Added — Infrastructure
- **Personal pack scaffold** — `personal/` directory with `.gitkeep` stubs for hooks, knowledge, policies, settings, skills, workers
- **Design-styles template** — `companies/_template/knowledge/design-styles/` with README + packs
- **`.claudeignore` + `.gitattributes`** — Repo hygiene files from GHQ
- **Obsidian integration** — `.obsidian/` config (app, appearance, bookmarks, core-plugins, graph, hotkeys, snippets, types)
- **Knowledge docs** — `journal-spec.md` and `auto-checkpoint-spec.md` at `core/knowledge/public/hq-core/`
- **Paper designer worker** — New worker in `core/workers/public/dev-team/`
- **Audit workflow** — Slack notifications (#hq-core), per-repo extensions, review-required remediation loop

### Changed
- **Scripts relocated** — Root `scripts/` moved to `core/scripts/` for consolidation under the core directory
- **Setup command rewritten** — Reads install manifest and actively remediates issues (simplified)
- **Codex skill bridge expanded** — Significant additions to `core/scripts/codex-skill-bridge.sh` (406 lines, +250)
- **Skills/hooks namespacing** — Extended to core, personal, and packs via `master-hook.sh` + `master-sync.sh`
- **`.claude/settings.json`** — 94 lines of new hook wiring and permissions
- **CLAUDE.md** — Major update reflecting journal system, personal packs, core consolidation, and updated thresholds
- **11 dev-team workers updated** — backend-dev, code-reviewer, codex-coder, codex-debugger, codex-reviewer, database-dev, frontend-dev, infra-dev, motion-designer, qa-tester, frontend-designer
- **Multiple existing policies** — Frontmatter fixes, enforcement rebalancing, scope corrections

### Fixed
- **master-sync** — Preserve mispointed namespace symlinks instead of repointing them
- **Audit workflow** — Permission prompt bypass, max-turns raised to 50, OIDC id-token:write, App token minting at runtime
- **run-project** — Termination protocol JSON detection + HQ_ROOT git fallback
- **Auto-checkpoint** — Threshold fixes and missing spec added

### Removed
- **`run-project-repo-bootstrap.md`** — Policy deleted (superseded by updated run-project logic)

---

## [14.0.1] — 2026-05-11

### Headline
**Journal writes stay project-scoped.** Reference material captured during a journal session — research excerpts, agent overflow, WebFetch bodies — now lands under `{project_dir}/` via `journal.sh attach`. The auto-capture hook spills tool output larger than 1 KB into `journal/attachments/` instead of truncating-and-discarding. A new hard-enforcement policy makes the invariant explicit across the seven journal-using skills.

Fully additive. No breaking changes. No migration required — `journal.sh attach` is a new verb, the overflow spill is internal to the hook, and the new policy formalizes behavior that callers already follow.

### Added — Policy
- **`core/policies/journal-project-scoped-writes.md`** — Hard policy. Every file written *because of* a journal capture lives under `{project_dir}/`: the journal itself (`journal/{ts}-{skill}-{thread}.md`), auto-capture overflow (`journal/attachments/{ts}-{tool}-{hash6}.{ext}`), or curated research (`research/{ts}-research-{hash6}.{ext}`). Forbidden destinations: `/tmp`, `workspace/*`, or any HQ-root path that isn't `.claude/state/active-journal` (the runtime pointer). Auto-loaded for `brainstorm`, `deep-plan`, `prd`, `plan`, `startwork`, `handoff`, `checkpoint`.

### Added — Skills
- **`.claude/skills/_shared/journal.sh attach <kind> [<source_path>] [--ext <ext>]`** — New subcommand alongside `open`/`append`/`close`/`path`. Persists reference material under the active journal's project tree:
  - `attach research [src]` → `{project_dir}/research/{ts}-research-{hash6}.{ext}` + cross-ref bullet under `## Findings`.
  - `attach attachment [src]` → `{project_dir}/journal/attachments/{ts}-attachment-{hash6}.{ext}` + cross-ref under `## Auto-capture`.
  - Reads `project:` from active journal frontmatter — callers stay dumb.
  - Stdin supported (omit source path or pass `-`); `--ext` overrides inferred extension.
  - Fail-soft contract preserved: warns to stderr, exits 0 — never blocks the calling skill.

### Changed — Hooks
- **`.claude/hooks/journal-autocapture.sh`** — Tool output larger than `OVERFLOW_BYTES=1024` (Agent results, WebFetch bodies, WebSearch results) is now spilled to `{project_dir}/journal/attachments/{ts}-{tool}-{hash6}.txt` instead of being truncated-and-discarded. The inline digest line in `## Auto-capture` gains a `(full: journal/attachments/...)` suffix so the journal cross-references the spilled file. Truncation under the threshold is unchanged; spill is silent on failure (no behavior change to the journal contract).

### Changed — Spec
- **`core/knowledge/public/hq-core/journal-spec.md`** — Promoted the reference-material rule from a parenthetical inside section invariants to a top-level `## Reference material` section. Documents the permitted/forbidden destinations table, the `attach` API, the overflow-spill mechanic, and cross-links to the new hard policy.

### Why this matters
Project folders travel with HQ Sync; `workspace/` and `/tmp` don't. Seven skills participate in the journal subsystem — without a single helper + a hard policy, drift across them was inevitable. The invariant now lives in three reinforcing places: the spec teaches it, `journal.sh attach` is the one-line path that does the right thing, and the policy hard-blocks violations during review.

---

## [12.4.0] — 2026-05-02

### Headline
**Per-company workspace mirror.** HQ session history (checkpoints, handoffs) now appears inside the company folder it touched, so each company has its own audit trail at `companies/{co}/workspace/`. The canonical session store at `workspace/threads/` remains the source of truth — mirroring is purely additive via hardlinks (zero disk overhead) plus a committed `index.jsonl` audit log per company. Cloud durability rides the existing `hq-sync` infrastructure with no server-side change required.

Fully additive. No breaking changes. Migration is one settings.json edit + one backfill command — see MIGRATION.md.

### Added — Hooks & Scripts
- **`.claude/hooks/mirror-thread-to-company.sh`** — PostToolUse(Write|Edit) hook. When a `workspace/threads/T-*.json` is written and has `metadata.company`, hardlinks the file into `companies/{co}/workspace/sessions/{thread-id}.json` and appends a row to `companies/{co}/workspace/index.jsonl`. Idempotent (deduped by `(thread_id, ts, kind)`), silent no-op when company is missing, ~10ms on negative path. Multi-company arrays in `metadata.company` mirror to all touched companies.
- **`core/scripts/backfill-workspace-mirror.sh`** — One-time script that walks `workspace/threads/*.json` and replays the mirror logic for every existing thread. Idempotent — safe to re-run.

### Added — Policy
- **`core/policies/co-workspace-mirror.md`** — Documents the rule, mechanics, multi-company semantics, retention (forever, no pruning), and append-only conflict resolution for `index.jsonl`.

### Changed — Hooks
- **`.claude/hooks/hook-gate.sh`** — Adds `mirror-thread-to-company` to standard + strict profiles.
- **`.claude/hooks/auto-checkpoint-trigger.sh`** — Extends the workspace-loop exclusion regex to skip `companies/*/workspace/(sessions/|index.jsonl|.gitignore)` writes, preventing checkpoint-triggers-checkpoint feedback loops on mirror writes.

### Changed — Commands
- **`/newcompany`** — Scaffolds `companies/{slug}/workspace/sessions/`, an empty `index.jsonl`, and the per-company `.gitignore` so newly-created companies are mirror-ready from day one.

---

## [12.3.0] — 2026-05-02

### Headline
**Codex bridges go end-to-end + deploy refactor + charter restructure.** Two new bridges (policy + hook) close the Codex parity loop. `/deploy` Phase A is 250× faster and now the default sharing path. `CLAUDE.md` is reorganized as Purpose / Rules / Map. Policy enforcement is rebalanced (hard→soft) based on four weeks of friction data, cutting cold-start context injection from ~50KB to ~20KB. Codex parity now 50/50 skills + 41/41 commands.

Fully additive. No breaking changes. No migration required.

### Added — Commands
- **`/discover`** — Pull a repo into HQ at latest main, fan out parallel exploration sub-agents, and synthesize structured knowledge + (gated) policies under the owning company.
- **`/land-batch`** — Triage, review, and sequentially merge multiple open PRs. Handles CI monitoring, conflict resolution between PRs, Codex-style review, and post-merge deploy verification.
- **`/sync-registry`** — Regenerate a company's resource-registry index (`registry.yaml`) from per-resource YAMLs in `companies/{co}/registry/resources/`.

### Added — Codex Bridges
- **Codex policy bridge** (`core/scripts/codex-skill-bridge.sh install-policies`) — symlinks `core/policies/` to `.codex/policies/` so HQ policies are visible to Codex sessions.
- **Codex hook bridge** (`.codex/hooks/hq-codex-hook-adapter.sh`) — normalizes Codex `apply_patch` payloads into Claude-shaped hook payloads, routing through the existing `hook-gate.sh` so `protect-core`, `detect-secrets`, and other guardrails work unchanged for Codex.
- **Company skill auto-mirror** (`.claude/hooks/auto-mirror-company-skill.sh`, `route-company-skill-creation.sh`) — Writes to `companies/{co}/skills/{name}/SKILL.md` automatically symlink to `.claude/skills/{prefix}-{name}` (where `prefix` is the company's 3-char manifest key). Reverse hook blocks direct writes to `.claude/skills/{prefix}-*` and routes the author back to the canonical company-folder path.
- **Codex-native `/run-project`** — replaces Claude-only primitives (`Task`, `ExitPlanMode`, `/checkpoint`) with a router that offers interactive vs Ralph/headless execution, plus `core/scripts/run-project.sh` wrapper.

### Added — Tooling & Policies
- **Changeset-aware handoff** — `core/scripts/handoff-finalize.sh` validates session scope against `workspace/baseline/hq-local-baseline.json` so noisy local repos don't bleed into handoff records. Smoke-test coverage at `core/scripts/tests/handoff-finalize-smoke.sh`. Hard-enforcement policy `hq-handoff-changeset-scope.md`.
- **Codex decision-gate fallback policy** (`hq-codex-decision-gate-fallback.md`) — preserves command decision gates even when `AskUserQuestion` is unavailable to the Codex runtime.

### Changed — Deploy
- **`/deploy` Phase A is 250× faster** — three serial Task sub-agents replaced with inline parallel scripts (~15s → ~58ms). Wire-password 401 bug fixed (was hitting wrong endpoint).
- **`/deploy` reinforced as default sharing path** — first-class user surface (no longer silent auto-trigger). Auto-password protection for sensitive artifacts (PII, financial filenames, paths under `companies/*/data/` or `repos/private/**`). Lazy `/hq-login` when Cognito tokens missing. Full rules: `core/policies/hq-deploy-reinforcement.md`.

### Changed — Charter
- **`CLAUDE.md` restructured** — three sections (Purpose / Rules / Map). ~45-line net reduction by removing content that auto-loads via SessionStart-injected policies. Charter rule prevents future sprawl.
- **`AGENTS.md` is now a symlink** to `.claude/CLAUDE.md` — Claude Code and Codex sessions read identical instructions from a single source.

### Changed — Policy Enforcement
- **~140 policies rebalanced from hard to soft enforcement** based on four weeks of friction data. Soft-enforcement policies note deviations rather than blocking, dramatically reducing cold-start context injection (~50KB → ~20KB).

### Changed — Codex Parity
- **50/50 skills now have `agents/openai.yaml`** (was 48/48 in v12.2.0). Added missing metadata for `/discover` and `/hq-files`.
- **41/41 commands have paired Codex skills** (was 39/39 in v12.2.0).

## [12.2.0] — 2026-04-30

### Headline
**Codex parity** — HQ becomes a first-class environment for both Claude Code and OpenAI Codex. Adds `AGENTS.md`, the `.codex/` entrypoint tree, an `.agents/skills` exposure for Codex skill discovery, the `/convert-codex` repair command, and `agents/openai.yaml` metadata for every shipped skill — bringing Codex skill metadata coverage to 48/48 and command-skill coverage to 39/39.

Fully additive. No Claude Code behavior changes. Existing operators on v12.1.x can stay on Claude Code without doing anything; users wanting to invoke HQ from Codex run `/convert-codex --apply` once and gain the new entrypoints.

### Added — Commands
- **`/convert-codex`** — Additive conversion for older Claude-first HQ roots. Dry-run by default. Adds missing `AGENTS.md`, `.codex/config.toml`, `.codex/claude` and `.codex/prompts` bridges, `.agents/skills` exposure, and missing `agents/openai.yaml` metadata. Never overwrites existing files; refuses to replace a real `.agents/skills` directory with a symlink.

### Added — Codex Entrypoints
- **`AGENTS.md`** at HQ root — 20-line orientation doc that points Codex at `.claude/`, `.agents/skills`, and `.codex/`. Mirrors the role `CLAUDE.md` plays for Claude Code.
- **`.codex/config.toml`** — Codex sandbox + model settings (`workspace-write`, `network_access = true` for HQ workflows that need outbound calls).
- **`.codex/claude`** → symlink to `.claude/` (Codex sees the same instructions Claude does).
- **`.codex/prompts`** → symlink to `.claude/commands/` (Codex prompt library mirrors Claude commands).
- **`.agents/skills`** → symlink to `.claude/skills/` (Codex skill discovery without duplication).

### Added — Codex-Adapter Skills (18 new SKILL.md files + 30 new openai.yaml files)
- New SKILL.md adapters: `checkpoint`, `cleanup`, `convert-codex`, `garden`, `goals`, `harness-audit`, `hq-sync`, `idea`, `newcompany`, `newworker`, `personal-interview`, `quality-gate`, `recover-session`, `resolve-conflicts`, `run-pipeline`, `setup`, `strategize`, `sync-registry`, `tdd`, `update-hq`.
- Each adapter delegates to its source `.claude/commands/{name}.md` for the canonical workflow — single source of truth, no duplicate maintenance.
- Adds `agents/openai.yaml` metadata (`display_name` + `short_description`) for skill discovery: now 48/48 covered.
- Bumps Codex command coverage to 39/39 commands with paired adapters.

### Added — Tooling
- **`core/scripts/convert-codex.sh`** (446 lines) — set-euo-pipefail, dry-run-first, create-only repair script. Validates symlink targets before touching them, refuses to overwrite, and prints a compact parity audit on exit.
- **`core/scripts/codex-preflight.sh`** (216 lines) — explicit Codex-side preflight checks for `search`, `bash`, and `edit` operations. Routes through hardcoded hook filenames; pipes sanitized JSON via `jq --arg` (no injection vectors).
- **`docs/codex-hook-porting.md`** — 70-line decision record mapping each of HQ's 20 Claude hooks to a Codex strategy.

### Changed — Policies
Path renames in 4 policy files to reflect the current contributor layout. Enforcement levels unchanged.

- `hq-cmd-stage-kit-settings-json-direct-edit.md`
- `hq-nested-repo-git-status-check.md`
- `hq-settings-local-for-personal-allows.md`
- `run-project-conflict-marker-guard.md` (propagation list updated)
- `_digest.md` regenerated.

---

## [12.1.1] — 2026-04-29

### Headline
**Hotfix on top of v12.1.0** — finishes the dev→prod Cognito cutover by flipping the last user-visible dev-pool reference and codifies the no-bandaid principle that drove the cleanup.

### Fixed
- **`/designate-team`** — the env-echo block (`HQ environment for designation:`) printed a stale Cognito domain whenever the operator hadn't set `HQ_COGNITO_DOMAIN`. Misleading post-2026-04-25 cutover, since the running CLI uses a different default. Now the displayed default mirrors the canonical pool, so operators can sanity-check at a glance.

### Added — Policies
- **`prefer-systemic-fix-over-user-bandaid`** (hard, global) — codifies the rule that bug fixes ship as systemic patches (default change + version bump + release), not as per-operator env exports. Banned framings: "Layer A: unblock <user> today", "tell <user> to set HQ_FOO=…", "quick fix vs proper fix". Compounds with `hq-fix-root-cause-not-symptoms`. Source: 2026-04-29 user correction during the create-hq cognito cutover.

---

## [12.1.0] — 2026-04-28

### Headline
**Iteration release on top of v12.0.0's hq-core split.** Adds the auth/identity command set (`/hq-login`, `/hq-logout`, `/hq-whoami`), the `/hq-sync` CLI-driven full-sync command, an interactive `/resolve-conflicts` flow for HQ Sync conflicts, a heavy-duty `/deep-plan` separated from the now-lightweight `/plan`, the `/import-claude` migration command for hydrating an existing machine into HQ, and the `hq-secrets` skill that codifies the secret-injection playbook (`hq secrets exec --only … -- <command>`). `/designate-team` is now shipped publicly and gains an end-to-end self-check via `/membership/me`. Background: trimming session cold-start to ~36KB (was ~93KB) and a policy-rationale leak-scan word-boundary fix.

### Added — Commands
- **`/hq-login`, `/hq-logout`, `/hq-whoami`** — Cognito identity flow (status → refresh → browser fallback).
- **`/hq-sync`** — Full HQ sync from CLI (same engine as the HQ Desktop App Sync button).
- **`/resolve-conflicts`** — Interactive walk-through of HQ Sync conflicts (keep local | take cloud | discard).
- **`/import-claude`** — Scan the machine for Claude artifacts (sessions, MCPs, commands, skills, hooks, policies, knowledge, repos, plans) and guide a selective import into HQ.
- **`/deep-plan`** — Heavy planning split from `/plan`: research subagents (codebase / HQ / repo) + a 3-tier 15-question interview (Strategic / Architecture / Quality), with smart-skip and pushback. Use for large or strategically important PRDs; `/plan` remains lightweight for everyday work.
- **`/designate-team`** — Mark an HQ company directory as cloud-backed and run company sync. Now public; delegates to `hq cloud provision company` under the hood.

### Added — Skills
- **`hq-secrets`** — Playbook for the `hq secrets` CLI: inject via `exec --only … -- <cmd>` so values become env vars in the child process and never reach stdout; `get` redacts by default; `--reveal` is the only escape hatch; never wrap `exec` in `$(…)`. New `## Secrets` section in `.claude/CLAUDE.md` summarises the core rules.

### Changed
- **`/plan`** — Reverted to lightweight scope. Heavy interview + research moved to new `/deep-plan`. Existing call sites unchanged; choose the depth that fits.
- **`/designate-team`** — Now delegates to `hq cloud provision company`. Adds an env echo (vault URL, Cognito pool domain, `hq whoami`) before provisioning and a post-provision `/membership/me` self-check (audit JSONL gains a `membership_visible` field; new exit code `4` = entity created but operator can't see it — usually a userpool/token mismatch).
- **Session cold-start trim** — Default cold-start size dropped from ~93KB to ~36KB by trimming session-context defaults (still expandable on demand).
- **Public-policy gate** — Backfilled `public: true` on all 64 existing policies that should ship with hq-core; replayed the post-hardening promotion sweep.

### Fixed
- **`/hq-sync`** — Portable bash + arg parsing (was bash-4.x-only); renamed `status` → `cli_status` to avoid zsh's reserved-word collision.
- **leak-scan** — Word-boundary regex on policy-rationale scan (was matching substrings inside larger tokens).

---

## [12.0.0] — 2026-04-21

### Headline
**hq-core split.** `hq-core` is now a standalone repository (`indigoai-us/hq-core`) carrying the minimal scaffold seed — the lean monorepo template that `npx create-hq` clones to bootstrap a new personal OS. Rich add-ons (design style packs, design quality references, Gemini CLI workers, gstack-team) are extracted into four `@indigoai-us/hq-pack-*` npm packages (published separately) and install into `core/packages/` via `hq install`. Batteries-included UX preserved: a default `create-hq` run prompts to install everything in `core/core.yaml:recommended_packages`.

### Added
- `core/packages/` directory + `core/packages/README.md` — documents the pack convention, install flow, schema pointer, and the four recommended packs.
- `core/core.yaml:recommended_packages` — declarative list consumed by `create-hq`, `core/scripts/setup.sh`, and `update-hq.md`. Supports a `conditional` bash predicate per entry (gemini pack skips when `gemini` is not on `PATH`).
- `.gitignore` additions: `.vercel/`, `.next/`, `core/packages/*/node_modules/`.

### Removed (extracted to packages)
- `core/knowledge/public/design-styles/` → `@indigoai-us/hq-pack-design-styles`
- `core/knowledge/public/design-quality/` → `@indigoai-us/hq-pack-design-quality`
- `core/knowledge/public/gemini-cli/` → `@indigoai-us/hq-pack-gemini`
- `core/workers/public/gemini-{coder,designer,frontend,reviewer,stylist,ux-auditor}/` → `@indigoai-us/hq-pack-gemini`
- `core/workers/public/gstack-team/` → `@indigoai-us/hq-pack-gstack` (plus `core/scripts/gstack-bridge.sh` which ships with the gstack pack, not the seed)

### Removed (deprecated)
- `core/workers/public/impeccable-designer/` — superseded by `dev-team/frontend-dev` + `design-styles` pack (2026-04-15).
- `core/workers/public/sample-worker/` — template-only, not useful at runtime.
- `core/knowledge/public/impeccable/` — empty stub.

### Changed
- `hqVersion: "12.0.0"` (was `11.2.0`).
- `core/workers/registry.yaml` — trimmed entries for removed/extracted workers.
- `core/modules/modules.yaml` — trimmed entries for extracted knowledge bases.
- `core/workers/public/INDEX.md` / `core/knowledge/public/INDEX.md` — rebuilt to reflect the trimmed set.

---

## [11.2.0] — 2026-04-18

### Headline
publish-kit scope discipline — the release walker is now a **strict allowlist** that never traverses owner-private directories, and the publish target `template/` is **rebuilt from scratch** on every full release. Root-cause fix for the class of leaks that put owner content (company folders, project PRDs, workspace threads, `.obsidian/` vault state, owner-local settings) into prior publishes. PII-at-source scanning for publish-kit becomes structurally unnecessary: paths outside the allowlist cannot be reached by the walker, and anything no longer emitted is deleted naturally by the Stage R rebuild.

### Added — Policy
- **`core/policies/publish-kit-source-is-strict-allowlist.md`** (`scope: command`, `enforcement: hard`, `public: true`) — hard allowlist, starter-scaffold carve-outs, never-traverse denylist.

### Changed — Commands
- **`.claude/commands/publish-kit.md`** — Step 0.5 Source Allowlist Assertion (ALLOW_ROOTS / REMAPS / STARTER_SCAFFOLDS / NEVER_TRAVERSE); Step 4 renamed "Rebuild Target + Copy Files" with Stage R (`rm -rf template/`) + Stage E (emit); What-to-Sync table expanded with starter-scaffold rows and never-sync patterns.

### Added — Content (this release)
- **New commands (1):** `tutorial.md` — interactive HQ tutorial skill.
- **New policies (13):** `publish-kit-source-is-strict-allowlist`, `hq-cmd-publish-kit-python-yaml-free`, `hq-cmd-publish-kit-rerun-diff-on-scope-narrow`, `hq-cmd-stage-kit-settings-json-direct-edit`, `hq-publish-target-is-hq-template`, `hq-nested-repo-git-status-check`, `hq-permissions-fan-out-edit-write-multiedit`, `hq-settings-local-for-personal-allows`, `hq-figma-token-account-scope`, `preview-start-launch-registry-is-global`, `distributed-join-partial-failure-diagnosis`, `git-stash-build-artifacts-conflict`, `npm-subpackage-hydration`.
- **New skills (2 dirs):** `tutorial/` (full skill), plus `knowledge-pulse/agents/openai.yaml` + `tutorial/agents/openai.yaml` (Codex dual-format).
- **New worker scaffolds (44 files):** `dev-team/context-manager/` (audit/discover/learn/update skills), `dev-team/motion-designer/` (add-animation/add-transition/generateimage skills), `dev-team/reality-checker/` (cross-validate/final-gate), `dev-team/backend-dev/skills/e2e-testing.md`, `dev-team/frontend-dev/skills/{audit,polish,typeset,harden}/command.md` + `e2e-testing.md`, `dev-team/qa-tester/skills/electron-e2e.md`, `dev-team/gemini-coder/skills/{implement-feature,scaffold-component}.md`, `dev-team/gemini-reviewer/skills/{apply-best-practices,improve-code,review-code}.md`, `core/workers/public/INDEX.md`, `gemini-frontend/skills/{design-to-code,refactor-component}.md`, `pretty-mermaid/{assets,references,scripts,package.json}`, `social-publisher/skills/post.md`, `social-verifier/skills/post-results.md`, worker.yaml updates for `ascii-artist`, `frontend-designer`, `gstack-team`.
- **New knowledge (29 files):** New `getting-started/tutorials/INDEX.md` and `getting-started/tutorials/INDEX.md` and `impeccable/README.md`.

### Changed — Content (this release)
- **Commands modified (14):** `.claude/CLAUDE.md`, `brainstorm`, `cleanup`, `garden`, `harness-audit`, `idea`, `newworker`, `personal-interview`, `plan`, `run-project`, `run`, `setup`, `strategize`, `update-hq`.
- **Hooks modified (2):** `inject-local-context.sh`, `load-policies-for-session.sh`.
- **Policies modified (46):** context-stripped + denylist re-scrubbed under the new allowlist discipline. Includes `blog-post-x-draft`, `company-archive-cleanup`, `deconflict-postbridge-schedule`, `feature-flag-first`, `git-add-explicit-paths-no-drift`, `git-workflow`, `publish-kit-indigo-sed-ordering`, `publish-kit-denylist-*`, `hq-cmd-*`, and others.
- **Skills modified (3):** `plan/` (renamed from `prd/` — `/prd` → `/plan` throughout), publish-kit related skill files normalized.
- **Infra modified (1):** `.claude/CLAUDE.md` re-scrubbed + reformatted.

### Removed — Content (this release)
- **Skills removed (2):** `prd/` (renamed to `plan/`), `deploy/` (demoted to worker scope), `agent-browser/` (moved to `core/workers/public/qa-tester/skills/agent-browser/`).
- **Commands removed (20):** Private/company-scoped commands that should never have shipped — `approve-submission`, `assign-pack`, `audit-log`, `audit`, `dashboard`, `list-shared`, `list-submissions`, `model-route`, `prd` (renamed), `reanchor`, `remember` (now `/learn --hard`), `review-plan`, `review-submission`, `review`, `search-reindex`, `search`, `share`, `submit`, `sync-team`, `understand-project`. Most were owner/team workflow commands surfaced from earlier permissive walks.
- **Hooks removed (2):** `auto-handoff-trigger.sh`, `context-meter.sh` (neither is part of the public hook set).
- **Policies removed (123):** Policies that fail the new opt-in gate — either `public: false`, `scope: global` without `public: true`, or otherwise owner-workflow-specific (incident-narrative, company-name prefixes). Notable removals include pricing/vendor-verify rules, company-context verification, debugging session policies, editor/IDE policies, repo-specific rules, and SOC-specific guardrails.
- **Workers removed (394 files, from prior over-publish):** Large portions of `dev-team/` internal skills, `frontend-designer/` design-system refs, `impeccable-designer/` (deprecated worker), `content-shared/` team workflows, `ux-auditor/`, `gemini-ux-auditor/` — all filtered back out by the allowlist + per-worker `worker.yaml` public surface.
- **Knowledge removed (304 files):** `curious-minds/` book drafts (110 files — owner-only reading list), `design-styles/` internal pack variants (92), `hq-core/` owner runbooks (30), `Ralph/` team-training internals (12), `loom/` internal ops notes (9), etc. The public-eligible subset of each knowledge repo survives.
- **Other (8 files):** Owner-local `core/settings/` overrides, private `tools/` utilities, owner `data/` scaffolds, private `contacts/` sample data — all now blocked at the walker level.

### Migrating to v11.2.0
Non-breaking for HQ consumers. Downstream publish-kit authors should re-read the new allowlist policy — the walker now refuses to emit outside the allowlist, which may surface previously-silent bad paths. See `MIGRATION.md` for details.

---

# Changelog

## [11.1.1] — 2026-04-16

### Headline
Orchestrator + core-command patch. `/run-project` inline mode hardened around context preservation — each story now executes in a single per-story `Task` sub-agent with a strict JSON return contract, keeping raw worker output out of the parent session (gains ~300-500 tokens/story vs. several thousand under the old per-worker-inline model). `run-project.sh` hardened with worktree auto-create, builder phase-state heartbeats, cross-PRD deps, monitor-window keystroke-race fix, and a `validate_git_state()` conflict-marker guard that refuses to auto-commit unresolved merge artifacts. `/prd` renamed to `/plan` (compat alias keeps `/prd` working as a deprecation stub). Default model pinned to `claude-opus-4-7` (Opus 4.7 standard 200K — not the 1M variant).

### Changed
- `/run-project` (`.claude/commands/run-project.md`) — inline mode switched to a **per-story Task sub-agent** isolation model. Added `Task` to `allowed-tools`. The parent session performs only lightweight orchestration (announce, branch setup, Linear sync) and delegates the full worker pipeline to a fresh `general-purpose` Task sub-agent per story; the sub-agent runs `/execute-task` internally (which spawns the usual nested per-worker sub-agents) and returns a compact JSON summary. Regression gates now run in a one-shot Task sub-agent so raw test output never enters the parent context. Documentation references updated from `/prd` to `/plan`.
- Default model pinned to `claude-opus-4-7` in `.claude/settings.json` (top-level `"model"` key). `CLAUDE_CODE_SUBAGENT_MODEL=opus` alias unchanged.

### Fixed — Orchestrator (`scripts/run-project.sh` + `.claude/scripts/run-project.sh`)
- Auto-create worktree directory and `cd` into it before invoking the builder (previously failed when target dir didn't exist or session started outside it).
- Codex builder phase-state heartbeats — surface progress to the monitor instead of silent multi-minute gaps.
- Cross-PRD dependency resolution + worktree anchoring — sibling PRDs in the same repo now share a single worktree instead of fighting for the lockfile.
- Audit vocabulary normalized across log lines.
- **Conflict-marker guard in `validate_git_state()`** — refuses auto-commit when staged files contain unresolved merge markers (`^(<{7}|={7}|>{7})([^<=>]|$)`), resets the index, and pauses the run for manual cleanup. Prevents the failure mode where a sub-agent's surgical edit triggers a `git add -A` sweep that ingests pre-existing conflict garbage into the branch.

### Added
- **`/plan`** (`.claude/commands/plan.md`) — renamed from `/prd`. Both invocations work in 11.1.1; `/prd` is now a thin redirect stub.
- **3 orchestrator policies** (all `scope: command`, `enforcement: hard`):
  - `run-project-conflict-marker-guard.md` — codifies the guard above
  - `run-project-monitor-spawn-keystroke-race.md` — monitor window must spawn via `.command` file (not AppleScript `do script`) to dodge keystroke races
  - `run-project-worktree-heal-orphan.md` — `ensure_worktree` must heal orphan target directories (regenerable artifacts only) before `git worktree add`
- **3 cross-cutting policies** (`scope: global`/`command`, `public: true`):
  - `hq-cmd-handoff-must-complete.md` — `/handoff` must complete its full sequence (commit → write thread → update INDEX) before returning
  - `git-add-explicit-paths-no-drift.md` — never `git add -A`/`.` for orchestrated work; stage explicit paths
  - `reskin-separate-orchestration-from-visual.md` — reskin work must split orchestration changes from pure visual changes
- **Auto-deploy skill + directive** (merged from `main` via PR #76) — `skills/deploy/`, `policies/auto-deploy-on-create.md`, and `CLAUDE.md` Auto-Deploy section. When a web-servable artifact is created, it is deployed to `hq-deploy` and the link is presented — non-blocking, skipped for Vercel-managed projects, backend services, broken builds, or projects with `deploy: false` in prd.json.

### Migrating to v11.1.1
The `/prd → /plan` rename is **backward-compatible**. The shipped `/prd` is now a redirect stub that prints a deprecation notice and points consumers at `/plan`. Update any scripts, docs, or muscle memory that invoke `/prd` to use `/plan` instead. The stub will be removed in a future minor release.

The default model bump pins both Claude Code's main loop and `CLAUDE_CODE_SUBAGENT_MODEL` alias resolution to `claude-opus-4-7` (the standard 200K-context Opus 4.7 — explicitly NOT the 1M-context variant). If your project requires the 1M-context model, override at the project level via `.claude/settings.json`.

## [11.1.0] — 2026-04-16

### Headline
qmd sub-collection refactor — the monolithic `hq` collection is split into 4 focused collections (`hq-infra`, `hq-workers`, `hq-knowledge`, `hq-projects`), cutting indexed files from ~16K to ~1K per collection. Also: `design.md` replaces `.impeccable.md` as the per-repo design context file, 54 policies refreshed, 23 commands updated, `knowledge-pulse` skill added, and design-styles/design-quality knowledge bases synced.

### Added — Knowledge
- **`core/knowledge/design-styles/`** — full style pack system with 9 packs, foundations references, `_template/` scaffold, and `registry.yaml`. 52 new files including `PACK-SCHEMA.md`.
- **`core/knowledge/design-quality/`** — design quality references (typography, color, spatial, etc.)
- **`core/knowledge/hq-core/design-md-spec.md`** — spec for the new `design.md` repo context file
- **`core/knowledge/hq-core/insights-spec.md`** — spec for the `workspace/insights/` educational insights system
- **`core/knowledge/Ralph/11-team-training-guide.md`** — training guide for the Ralph orchestration pattern

### Added — Skills
- **`knowledge-pulse`** — lightweight background gardening pass for a company's knowledge base and policies

### Added — Policies (3 new)
- `run-project-swarm-branch-validation.md` — branch validation for swarm mode
- `run-project-swarm-merge-conflict-tombstone.md` — merge conflict tombstone handling
- `vercel-domain-transfer-reissues-verification.md` — domain transfer verification checks

### Removed — Policies (7)
Seven company- or product-specific policies were dropped from the public surface; they remain in the originating private repos.

### Changed
- **qmd collections** — `core/scripts/setup.sh` now creates 4 sub-collections (`hq-infra`, `hq-workers`, `hq-knowledge`, `hq-projects`) instead of one monolithic `hq` collection. Dramatically reduces noise in semantic search.
- **`design.md` replaces `.impeccable.md`** — per-repo design context file renamed. Workers resolve style packs via `core/knowledge/design-styles/registry.yaml`.
- **54 policies refreshed** — context-stripped, narrative-cleaned, and re-digested
- **23 commands updated** — synced from upstream with latest improvements
- **9 skills updated** — brainstorm, execute-task, handoff, investigate, land, learn, prd, run, startwork
- **8 hooks refreshed** — all `.sh` files synced from upstream
- **CLAUDE.md** — updated with qmd sub-collection docs, `design.md` references, new workers section, insights system
- **USER-GUIDE.md** — refreshed with current command catalog and workflow examples
- **`core/modules/modules.yaml`** — updated collection references
- **`core/workers/registry.yaml`** — refreshed worker descriptions
- **Policy digest** — regenerated with current 187 policies

### Migration
See migration steps below in `MIGRATION.md` — non-breaking, but `core/scripts/setup.sh` should be re-run to create the new qmd sub-collections.

## [11.0.0] — 2026-04-15

### Headline
**BREAKING:** Orchestrator externalized. `/run-project` is now a thin router around `core/scripts/run-project.sh`. Kits pulling this release must ensure the script exists and is executable — inline-run kits will stop working until the script is present. Also: cross-session repo-level active-run coordination, PII-free SessionStart context injection via `inject-local-context.sh`, two-stage context advisories (60% Stop + 75% PreCompact), hook profile system via `HQ_HOOK_PROFILE`, and a desktop bridge health check for the 260 GB leak class.

### Breaking
- **`/run-project` is a router.** The Ralph loop now lives in `core/scripts/run-project.sh` (worktree auto-create, per-story heartbeats, cmux monitor, stale PID detection). See `MIGRATION-v11.md` for the exact upgrade steps.
- **Repo-level active-run coordination.** A second session attempting to Edit/Write/destructive-Bash against a repo that another session's `/run-project` currently owns will be blocked with exit code 2. Emergency bypass: `HQ_IGNORE_ACTIVE_RUNS=1` (audited to `workspace/learnings/active-run-bypasses.jsonl`). Read/Grep/Glob/`git status` always allowed. Composes above the existing story-level `.file-locks.json` without regression.

### Added — Scripts
- **`core/scripts/run-project.sh`** — externalized Ralph loop. Worktree auto-create, per-story heartbeats, cmux monitor, stale PID detection.
- **`core/scripts/repo-run-registry.sh`** — cross-session repo lock registry at `workspace/orchestrator/active-runs.json`.
- **`.claude/scripts/monitor-project.sh`** — 552-line TUI refresh with 24-bit color palette, Unicode glyphs, ANSI Shadow banner. Walk-up root resolution is portable across kits.

### Added — Commands
- **`/land`** — PR → CI → review → merge → prod-monitor pipeline. Promoted from skill-only in v10.10.0.

### Added — Hooks
- **`check-claude-desktop-bridge-health.sh`** (SessionStart) — dual-signal detector for the 260 GB desktop-bridge memory leak pattern (bridge-state.json zombie entry + main.log leak signature). Advisory-only, always exits 0.
- **`rewrite-resume-sentinel.sh`** (UserPromptSubmit) — fixes the "No response requested" failure mode that can occur when resuming compacted sessions.
- **Settings**: new `UserPromptSubmit` event block wired to `rewrite-resume-sentinel.sh`; `check-claude-desktop-bridge-health.sh` added to `SessionStart`.

### Added — Policies
- `credential-access-protocol.md` — frontmatter audit trail (`learned_from` + `source`).
- `claude-desktop-bridge-state-zombie.md` — full policy for the 260 GB leak class. Pairs with the new `check-claude-desktop-bridge-health.sh` hook.

### Changed
- **`context-warning-60.sh`** moved from `SessionStart` → `Stop` in `settings.json`. The advisory fires after assistant turns when transcript crosses ~60% of the window — it's a Stop-event signal, not a session-start signal. Previously latent bug: it never fired on Stop.
- **`load-policies-for-session.sh`** — `HQ_ROOT` fallback now uses `${CLAUDE_PROJECT_DIR:-$HOME/HQ}` instead of a hardcoded tilde path. Works correctly in any Claude Code kit, not just the author's machine.
- **`inject-local-context.sh`** — 4-line filter that strips `{company}`/`{product}` placeholder noise from the worker count so a fresh kit with template-only companies displays a clean SessionStart banner.
- **`hook-gate.sh`** — 2-line add: `rewrite-resume-sentinel` recognized in `standard` + `strict` profiles.
- **`run-pipeline.sh`** — product-specific PR-creation branch stripped. All repos now use the standard `gh pr create` path.
- **15 commands refreshed**: `brainstorm`, `document-release`, `execute-task`, `harness-audit`, `land`, `learn`, `personal-interview`, `prd`, `quality-gate`, `retro`, `review`, `setup`, `strategize`, `tdd`, `update-hq`.
- **`prd/SKILL.md`** — **PRD v2 deep interview.** Three-phase upgrade: Phase 1 adds research subagents (codebase scan, HQ context scan, repo deep-read → `research/` directory). Phase 2 replaces 7-batch shorthand with one-at-a-time sequential questioning via `AskUserQuestion` (15-question bank across Strategic/Architecture/Quality tiers, pushback on vague answers, anti-sycophancy, smart-skip from research). Phase 3 adds adversarial spec review subagent (5 dimensions, max 3 fix-review iterations). Also includes Step 8.5 "Resolve Open Questions (Decision Mode)."
- **`prd-minimum-questions.md`** (new policy) — hard enforcement: minimum 10 questions spanning ≥2 tiers before PRD generation.
- **`learn/SKILL.md`** — `/remember` → `/learn --hard` refresh, new `public:` policy frontmatter, workflow self-check step.

### Migration
See `MIGRATION-v11.md` at the template root for the step-by-step upgrade (pull scripts, `chmod +x`, install required hooks, verify `run-project.sh --help`).

## [10.10.0] — 2026-04-13

### Headline
Command/skill cleanup: 38 → 30 commands, 18 → 16 skills. Pack frontmatter tags for organizational grouping. `/remember` merged into `/learn --hard`. `/land` promoted to core command.

### Removed — Commands (7)
- `dashboard` — Goals command is sufficient
- `model-route` — Moot with Opus 4.6 universal default
- `recover-session` — Handoff is reliable enough
- `remember` — Merged into `/learn --hard`
- `search` — Agents call qmd directly
- `search-reindex` — Triggered by hooks/scripts, not user-facing
- `understand-project` — Redundant with brainstorm

### Removed — Skills (2)
- `search` — Agents use qmd directly
- `agent-browser` — Relocated to qa-tester worker

### Added
- **`/land` command** — promoted from skill-only; lands PRs through CI → review → merge → production pipeline
- **Pack frontmatter tags** — `pack: dev` on quality-gate, review, retro, document-release, tdd; `pack: maintenance` on harness-audit
- **`ascii-artist` worker** — dedicated worker for ASCII block-art banner generation
- **14 new policies** synced from upstream

### Changed
- **`/learn`** absorbs `/remember` — use `--hard` or `--enforce` flag for hard-enforcement rules
- **10 skills updated** — ascii-graphic, brainstorm, execute-task, handoff, land, learn, prd, run, run-project, startwork
- **183 policies synced** (up from 162) — scope-filtered, context-stripped
- **CLAUDE.md** — updated command count (30), removed stale `/remember` references
- **Registry** — added ascii-artist worker entry

### Migration
- Replace `/remember` with `/learn --hard` in any custom scripts or workflows
- Removed commands will show "command not found" — no action needed unless referenced in custom automation

## [10.9.0] — 2026-04-13

### Changed
- Version bump (infrastructure release)

## [10.8.0] — 2026-04-11

### Headline
Design worker consolidation: 6 design workers → 2. Style pack system via `.impeccable.md`. Configurable models (gemini default, opus for creative skills).

### Breaking — Workers Removed (5)
- `impeccable-designer` — skills split between frontend-designer (18) and ux-auditor (4)
- `gemini-designer` — skills split between frontend-designer (1) and ux-auditor (3)
- `gemini-stylist` — 4 skills absorbed into frontend-designer
- `gemini-frontend` — 4 skills absorbed into frontend-designer
- `gemini-ux-auditor` — 4 skills absorbed into ux-auditor

### Added
- **`ux-auditor`** — new worker (11 skills). Design review & quality gate. Read-only, never writes code. Consolidates audit/critique/harden/normalize from impeccable-designer + 4 gemini-ux-auditor skills + 3 gemini-designer skills.
- **Style pack system** — `.impeccable.md` gains `style:` field. Workers auto-load design style specs + swipes. 9 styles: american-industrial, brutalist-raw, corporate-clean, dark-luxury, editorial-magazine, ethereal-abstract, liminal-portal, minimalist-swiss, retro-analog.
- `teach-impeccable` now presents style catalog during setup (Step 3)

### Changed
- **`frontend-designer`** — expanded from 0 to 27 skills. Now the single build+refine worker. Model: gemini (opus for frontend-design/overdrive/bolder/delight). MCP server preserved.
- `core/workers/registry.yaml` — version 10.8.0, Standalone Workers 11→9, Gemini Team 6→2
- `.claude/CLAUDE.md` — workers section updated
- `core/core.yaml` — version bump to 10.8.0

### Migration
See MIGRATION.md for step-by-step upgrade instructions.

## [10.7.1] — 2026-04-11

### Headline
Core cleanup: design skills moved to impeccable-designer worker, niche commands removed from core. Template ships a leaner, generic baseline.

### Breaking — Commands Removed from Core
- `/pr` — company-scoped (PR coordinator workflow)
- `/hq-growth-dashboard` — personal/niche metrics

### Breaking — Skills Moved to Workers
- **22 design skills** moved from `.claude/skills/` to `core/workers/impeccable-designer/skills/`. Invoke via `/run impeccable-designer {skill}`.
  - adapt, animate, arrange, audit, bolder, clarify, colorize, consolidate, critique, delight, distill, extract, frontend-design, harden, normalize, onboard, optimize, overdrive, polish, quieter, teach-impeccable, typeset
- **social-graphic** moved from `.claude/skills/` to `core/workers/social-strategist/skills/`.

### Changed
- `core/workers/impeccable-designer/worker.yaml` — added full `skills:` block (22 entries)
- `core/workers/social-strategist/worker.yaml` — added `social-graphic` skill entry
- `.claude/CLAUDE.md` — command count updated (44→36), workers section updated
- `core/workers/registry.yaml` — version bump to 10.7.1

## [10.7.0] — 2026-04-09

### Headline
Performance Audit Complete — ~50% session-start context reduction via pre-built policy digests. 8 commands consolidated to Archetype A (stub + SKILL).

### Added
- `.claude/hooks/load-policies-for-session.sh` — SessionStart digest loader
- `core/scripts/build-policy-digest.sh` — builds `_digest.md` from policy frontmatter
- `core/scripts/read-policy-frontmatter.sh` — YAML frontmatter parser helper
- `core/scripts/git-hooks/pre-commit` — auto-rebuilds digests on policy commits
- `core/policies/_digest.md` — pre-built global digest (94 hard + 78 soft)
- `core/policies/qmd-collection-masks.md` — qmd collection scoping policy
- `.claude/commands/audit-log.md` — renamed from `audit.md`, expanded to 208 lines
- `core/knowledge/hq-core/quick-reference.md` — new `## Command ↔ Skill Shapes` section (Archetype A/C docs)
- `workspace/orchestrator/monitor-project.sh` — single-project TUI dashboard (state.json
  + executions + progress.txt) now shipped with the template so `run-project.sh`'s
  auto-spawned monitor window has something to run

### Changed
- **7 commands flipped to Archetype A** (~20-line delegator stubs):
  `prd`, `handoff`, `learn`, `execute-task`, `search`, `startwork`, `brainstorm`
  → Canonical implementations now live in `.claude/skills/{name}/SKILL.md`
- `run-project.md` gained thin-router HTML comment (Archetype C marker)
- `.claude/settings.json` — `SessionStart` hook entry wired for digest loader
- `.claude/settings.json` — `cleanup-mcp-processes` Stop-hook timeout bumped 5 → 10s
- `.claude/scripts/run-project.sh` — `spawn_cmux_monitor()` rewritten to use
  Terminal.app via `osascript` instead of the cmux CLI. The cmux path failed
  silently under Claude.app (socket-ancestry auth + macos-applescript gate);
  Terminal.app is always scriptable so the monitor window actually opens.
- `.claude/settings.json` — added 5 rc-file deny rules (`~/.zshrc`, `~/.zprofile`,
  `~/.zshenv`, `~/.bashrc`, `~/.bash_profile`)
- 4 hooks refreshed — `auto-checkpoint-trigger`, `hook-gate`, `observe-patterns`,
  `screenshot-resize-trigger`
- 14 commands refreshed (non-Archetype-A bug fixes & polish)
- 8 net-new policies synced (now 171 total, up from 163)

### Performance
- HQ root session start: **−53% context** (37.2 KB → 17.3 KB)
- personal cwd: **−58% context** (45.5 KB → 19.1 KB)
- {company}-class cwd: **−61% context** (58.7 KB → 22.8 KB)
- code-repo cwd: **−62% context** (67.1 KB → 25.5 KB)

### Removed
- `.claude/commands/audit.md` — orphan (renamed to `audit-log.md`)

### Breaking Changes
- The 7 commands listed under "Changed" above now delegate to `SKILL.md`. Any local
  edits to those `.md` files will be overwritten on upgrade — move edits into
  `.claude/skills/{name}/SKILL.md` instead, or fork the stub.

### Migration (v10.6.0 → v10.7.0)
1. Pull latest kit
2. `chmod +x core/scripts/git-hooks/pre-commit`
3. `ln -sf ../../scripts/git-hooks/pre-commit .git/hooks/pre-commit`
   (or merge into existing pre-commit wrapper)
4. Verify SessionStart hook fires: start a new Claude Code session in the project
   dir; look for `<policy-digest>` banner in the first turn
5. If any of the 7 consolidated commands had local edits, port them to the
   corresponding `.claude/skills/{name}/SKILL.md`

## [10.6.0] — 2026-04-07

### Added
- **`cleanup-mcp-processes` hook** — kills orphan MCP server processes on session Stop

### Changed
- **21 commands updated** — audit, checkpoint, cleanup, garden, handoff, harness-audit, hq-growth-dashboard, learn, newworker, pr, prd, reanchor, recover-session, remember, run-pipeline, run-project, run, search-reindex, search, startwork, understand-project
- **11 skills updated** — ascii-graphic, colorize, consolidate, execute-task, handoff, land, prd, run-project, run, search, social-graphic
- **154 policies synced** — scope-filtered (global + command); removed cross-cutting scope from sync
- **5 hooks updated** — auto-checkpoint-trigger, hook-gate, observe-patterns, screenshot-resize-trigger, cleanup-mcp-processes (new)
- **CLAUDE.md** — refreshed all sections, removed stale references
- **USER-GUIDE.md** — cleaned private command references, updated examples
- **modules.yaml** — removed company-specific module entries
- **settings.json** — added cleanup-mcp-processes Stop hook, synced env keys
- **Workers** — codex-coder, codex-debugger, codex-engine, sample-worker updated
- **Registry** — bumped to v10.6.0

### Removed
- (none)

## [10.5.0] — 2026-04-04

### Added
- **`/run-pipeline` command** — orchestrate multi-step pipelines with parallel execution, retry logic, and checkpoint recovery
- **`land-batch` skill** — batch-land multiple PRs in dependency order with CI monitoring
- **8 new policies** — `hq-bugfix-requires-tests`, `hq-data-collection-isolation`, `hq-github-review-thread-resolution`, `hq-no-test-shortcuts`, `hq-no-worktree-for-repo-work`, `paper-text-wrapping`, plus 2 tool-scoped policies
- **`context-manager` worker** (dev-team) — discover, maintain, and audit project context

### Changed
- **18 commands updated** — refreshed with latest workflow improvements, policy references, and Codex compatibility
- **13 skills updated** — enhanced instructions, better error handling, updated checklists
- **161 policies synced** (up from 154) — scope-filtered: global, command, cross-cutting, tool only
- **11 hooks** — updated hook-gate routing, screenshot-resize-trigger, observe-patterns
- **Knowledge bases refreshed** — 294 files synced across Ralph, hq-core, dev-team, design-styles, workers, projects, and more
- **CLAUDE.md** — updated content counts, refreshed sections, removed legacy references
- **USER-GUIDE.md** — cleaner company section, updated command tables
- **modules.yaml** — cleaned up, hq-core now points to `indigoai-us/hq` (was `hq-starter-kit`)
- **settings.json** — added `PATH` env var for consistent tool resolution
- **Workers** — codex workers updated with latest model references (opus/gpt-5.4)
- **41 skills** — all Codex-ready with `agents/openai.yaml` (100% coverage)

### Removed
- `core/knowledge/Ralph/11-team-training-guide.md` (private content)
- `core/workers/dev-team/qa-tester/skills/electron-e2e.md` (deprecated)

## [10.4.0] — 2026-04-03

### Added
- **9 new Codex-ready skills** — `brainstorm`, `execute-task`, `handoff`, `learn`, `prd`, `run`, `run-project`, `search`, `startwork` — each with `SKILL.md` + `agents/openai.yaml` for dual Claude Code / Codex discovery
- **Codex dual-format documentation** — CLAUDE.md now documents the skill structure, adaptation rules, and `codex-skill-bridge.sh status` coverage tool
- **Denylist exceptions mechanism** — `scrub-denylist.yaml` now supports an `exceptions` section for terms that must survive scrubbing (e.g. `indigoai-us`)
- **Codex conversion step** in `/publish-kit` — Step 4.5 verifies all synced skills have `agents/openai.yaml`

### Changed
- `core/scripts/codex-skill-bridge.sh` — enhanced with `commands_with_skills_count()`, `print_coverage_report()`, and symlink support in `openai_yaml_count()`
- `core/scripts/run-project.sh` — refreshed with latest orchestrator improvements
- 154 policies synced (scope-filtered: global, command, cross-cutting only)
- Skill coverage: 39/40 skills now Codex-ready (97%)

## [10.3.0] — 2026-04-02

### Added
- **`land` skill** — land a PR: monitor CI, resolve review issues, merge, verify production
- **12 new policies** — frustration-prevention rules (announce before irreversible, confirm creative direction, fix root cause not symptoms, never swallow errors, no production testing, post-parallel build verify, PR single concern, alert baseline calibration), plus orchestrator improvements (prd-files-match-acs-for-swarm, run-project-name-matches-dir, run-project-sigkill-retry, scrub-hook-no-denylist-in-template)

### Changed
- `/run-project` — added `--inline` execution mode for plan-first, in-session sequential story execution
- `/update-hq` — rewritten to pull from indigoai-us/hq (replaces starter-kit references)
- `/hq-growth-dashboard` — updated for indigoai-us/hq repo references
- All commands, policies, and hooks refreshed with latest content

## [10.2.0] — 2026-04-02

### Added
- 17 missing workers copied from hq-starter-kit: accessibility-auditor, exec-summary, frontend-designer, gemini-designer, gemini-stylist, gemini-ux-auditor, gstack-sprint, impeccable-designer, paper-designer, performance-benchmarker, pretty-mermaid, qa-tester, social-publisher, social-reviewer, social-shared, social-strategist, social-verifier

### Changed
- template/ canonicalized as single source of truth for HQ content (hq-starter-kit archived)
- core/core.yaml version bumped to 10.2.0

## v10.2.0 (2026-04-01)

Codex app compatibility — all 30 HQ skills now discoverable from OpenAI Codex via `agents/openai.yaml` metadata and modernized `.agents/skills/` bridge paths.

### Added
- **`agents/openai.yaml` for all 30 skills** — Codex app can now render skill names and descriptions in its UI. Each file contains `display_name` + `short_description` extracted from SKILL.md frontmatter
- **`core/scripts/generate-openai-yaml.sh`** — batch generator to create `agents/openai.yaml` from SKILL.md for any new skills. Supports `--dry-run` and `--force` flags
- **`.agents/skills/` bridge path** — Codex's primary discovery path (`~/.agents/skills/hq`) now supported alongside legacy `~/.codex/skills/hq`
- **Repo-level `.agents/skills/` bridge** — skills discoverable when running Codex from within HQ directory

### Changed
- **`core/scripts/codex-skill-bridge.sh`** — now manages 5 bridges (added global `.agents/skills/`, repo `.agents/skills/`). Status output shows openai.yaml coverage count
- Updated commands, policies, hooks, knowledge bases, and CLAUDE.md
- Worker configs refreshed

### Removed
- (none)

## v10.1.0 (2026-04-01)

Onboarding education kit + setup command overhaul. New users now get training materials and a guided first week.

### Added
- **Getting Started education kit** (`core/knowledge/public/getting-started/`) — 3 guides that ship with every HQ install:
  - `quick-start-guide.md` — What HQ is, the Core Loop, daily workflow, key concepts, rules of thumb
  - `cheatsheet.md` — One-page daily reference card (commands, cadence, troubleshooting)
  - `learning-path.md` — 11-module self-paced progression from beginner to advanced
- **4 new policies**: `bun-overrides`, `chunked-reads`, `clipboard-file-protocol`, `deconflict-postbridge-schedule`

### Changed
- **`/setup` command overhauled** — now an educational onboarding experience:
  - Phase 0: Welcome block explaining the 1000-employee analogy
  - Toolkit bridge after dependency checks (what each tool does)
  - Context bridge after identity collection (why HQ learns who you are)
  - Phase 4: Education Kit section with auto-open of quick-start-guide
  - "Your First Week" roadmap (Day 1 + Week 1 tasks)
- **Multiple commands updated**: `/audit`, `/cleanup`, `/garden`, `/prd`, `/quality-gate`, `/reanchor`, `/run-project`, `/startwork`, and others
- CLAUDE.md, USER-GUIDE.md, modules.yaml refreshed
- Knowledge bases updated (agent-browser, hq-core, hq-desktop specs)
- Worker configs updated

### Removed
- (none)

## v10.0.0 (2026-03-31)

Obsidian vault integration, new policies, command updates, and scrub hardening.

### Added
- **Obsidian vault config** (`.obsidian/`) — pre-configured doc viewer with graph colors, CSS snippet, folder exclusions, bookmarks. Open HQ in Obsidian for instant browsing
- `/hq-growth-dashboard` — pull HQ growth metrics (npm downloads, GitHub stars)
- `protect-core.sh` hook — prevents edits to core infrastructure files
- **15 new policies**: `agent-browser-react-false-positives`, `articles-blog-first`, `bulk-sed-exception-ordering`, `cio-browser-navigation`, `dual-codex-review-pattern`, `git-filter-repo-case-variants`, `hq-docker-build-platform-amd64`, `hq-docker-in-docker-path-translation`, `hq-nextjs-clean-types-after-page-delete`, `hq-swarm-rust-hub-files`, `hq-telegram-single-poller`, `hq-tmux-plan-approval-dance`, `hq-use-neon-not-vercel-postgres`, `hq-verify-shared-files-after-parallel-agents`, `image-context-isolation`
- `obsidian-setup.md` knowledge doc in hq-core

### Changed
- **16 commands** updated: `/audit`, `/cleanup`, `/garden`, `/harness-audit`, `/model-route`, `/prd`, `/reanchor`, `/recover-session`, `/remember`, `/run-project`, `/run`, `/search-reindex`, `/search`, `/startwork`, `/understand-project`, `/update-hq`
- **4 skills** updated: `ascii-graphic`, `colorize`, `consolidate`, `social-graphic`
- **30+ policies** updated with latest learned rules
- **5 workers** updated: `accessibility-auditor`, `content-brand`, `content-legal`, `content-product`, `content-sales`
- **4 hooks** updated: `auto-checkpoint-trigger`, `hook-gate`, `observe-patterns`, `screenshot-resize-trigger`
- `CLAUDE.md`, `USER-GUIDE.md`, `modules.yaml`, `audit-log.sh` refreshed
- Scrub denylist expanded with `{company}` and `{company}`

### Removed
- `qa-screenshot-isolation.md` policy (replaced by `image-context-isolation`)

## v9.0.0 (2026-03-25)

Major expansion: skills, policies, and infrastructure blueprints now included in the kit.

### Added
- **30 skills** in `.claude/skills/` — `adapt`, `agent-browser`, `animate`, `arrange`, `ascii-graphic`, `audit`, `bolder`, `clarify`, `colorize`, `consolidate`, `critique`, `delight`, `distill`, `document-release`, `extract`, `frontend-design`, `harden`, `investigate`, `normalize`, `onboard`, `optimize`, `overdrive`, `polish`, `quieter`, `retro`, `review`, `review-plan`, `social-graphic`, `teach-impeccable`, `typeset`
- **26 gstack skills** — `g-autoplan`, `g-benchmark`, `g-canary`, `g-careful`, `g-codex`, `g-cso`, `g-design-consultation`, `g-design-review`, `g-document-release`, `g-freeze`, `g-gstack-upgrade`, `g-guard`, `g-investigate`, `g-land-and-deploy`, `g-office-hours`, `g-plan-ceo-review`, `g-plan-design-review`, `g-plan-eng-review`, `g-qa`, `g-qa-only`, `g-retro`, `g-review`, `g-setup-browser-cookies`, `g-setup-deploy`, `g-ship`, `g-unfreeze`. Credit: [Garry Tan](https://github.com/garrytan/gstack) (Y Combinator)
- **89 policies** in `core/policies/` — workflow rules, safety guards, tool-specific gotchas (git, Vercel, Supabase, Linear, Clerk, Expo, orchestrator, and more)
- `.ignore` — ripgrep ignore config, critical for Grep hygiene in HQ
- `core/settings/orchestrator.yaml` — swarm/file-locking/state-machine config for `/run-project`
- `USER-GUIDE.md` — command reference, worker guide, and typical session walkthrough
- `core/modules/modules.yaml` — knowledge module registry for `qmd` search integration
- `core/scripts/codex-skill-bridge.sh` — Codex ↔ Claude skill bridge installer
- `core/scripts/audit-log.sh` — structured audit log utility
- `core/scripts/resize-screenshot.sh` — screenshot resize utility (used by `screenshot-resize-trigger.sh` hook)

### Changed
- Updated all existing commands, workers, knowledge, hooks to latest HQ state
- CLAUDE.md refreshed with current structure and guidance

## v8.2.0 (2026-03-23)

New commands, workers, knowledge, and a comprehensive PII/company scrub across all files.

### Added
- `/document-release` — Post-ship documentation sync for README, CLAUDE.md, architecture docs
- `/investigate` — Iron Law debugging with structured root cause analysis
- `/retro` — Project/session retrospective with pattern surfacing
- `block-inline-story-impl.sh` hook — prevents inline story implementation outside `/execute-task`
- `impeccable-designer` worker — quality-obsessed design with full Impeccable skill chain
- `paper-designer` worker — bidirectional Paper Desktop design bridge via MCP
- `core/knowledge/impeccable/` — Impeccable design system knowledge base
- `core/knowledge/design-styles/formulas/` — design formula templates (app, print, slides, social)
- `core/knowledge/hq/handoff-templates.md` + `knowledge-taxonomy.md`
- `core/knowledge/agent-browser/tauri-testing.md` — Tauri app testing guide
- Story test runner in `run-project.sh` — cumulative regression guard after each story

### Changed
- 19 commands updated with latest improvements
- `review.md` + `understand-project.md` synced from upstream
- `auto-checkpoint-trigger.sh`, `hook-gate.sh`, `observe-patterns.sh` updated
- `run-project.sh` — codex model hints, story test runner, HQ_EXECUTING_STORY env var
- All Ralph, ai-security-framework, agent-browser, design-styles, dev-team, gemini-cli, loom knowledge updated
- Registry bumped to v10.0 with 45 public workers

### Removed
- `/imessage` command (personal, not generic)
- All {PRODUCT}/{Product}/{Product} references scrubbed from CLAUDE.md, commands, workers, knowledge
- {Product} Linear Integration section removed from CLAUDE.md
- {PRODUCT} Project Repos commit rules section removed from CLAUDE.md
- All company-specific examples replaced with generic placeholders

### Security
- Full PII scrub pass across 753 files
- ggshield secret scan — zero findings

## v8.1.1 (2026-03-12)

Fix missing scaffold directories — new installs now get the full canonical HQ folder structure.

### Fixed

- **Installer template** — Added missing directories: `repos/{public,private}`, `companies/`, `core/settings/`, `data/`, `core/modules/`, `core/scripts/`, `workspace/{learnings,reports}`
- **macOS .pkg builder** — `prepare_payload()` now creates all canonical directories (was missing 9)
- **`.ignore` file** — New installs now include ripgrep ignore for `repos/`, `node_modules/`, `**/.git/` (prevents Grep slowdowns)

### Added

- **`/review`** — Paranoid pre-landing code review with two-pass analysis (CRITICAL/INFORMATIONAL)
- **`/review-plan`** — Structured plan review with scope modes (EXPANSION / HOLD / REDUCTION)
- **`companies/_template/`** — Policy template and starter `manifest.yaml` included in new installs
- **`repos/{public,private}/`** — Added to starter-kit repo root

### Changed

- **Template CLAUDE.md** — Structure section updated to show full directory tree (13 dirs, was 7)
- **`auto-checkpoint-trigger.sh`** — Updated hook logic

## v8.1.0 (2026-03-12)

Ralph loop reliability — in-session mode default, 3-layer passes detection, swarm retry tracking, per-story branch isolation, project reanchor, and 10+ reliability fixes.

### Added

- **`/run-project` — In-session mode default** — Stories run as Task() sub-agents within the current Claude session (faster, no process overhead). Headless bash mode via `--bash` flag.
- **`/run-project` — `--codex-autofix` flag** — Auto-fix P1/P2 codex review findings via targeted `codex exec` agent with 300s timeout.
- **`/run-project` — Context safety limits** — Auto-handoff after 6 stories or 70% context ceiling.
- **`/run-project` — Project Reanchor** — Every 3 completed stories, evaluates remaining stories for spec drift. Writes reanchor report.
- **`run-project.sh` — 3-layer passes detection** — Layer 1 (JSON parse) → Layer 2 (full-file scan for task_id+status pairs) → Layer 3 (git heuristic: commits after checkout + declared files touched). Replaces simple grep fallback.
- **`run-project.sh` — Swarm retry tracking** — `_swarm_retry_get()`/`_swarm_retry_inc()` with max 2 retries per story. Exhausted stories filtered from new batch selection.
- **`run-project.sh` — Per-story branch isolation** — `project-branch--story-slug` naming avoids "already checked out" conflicts in swarm mode.
- **`run-project.sh` — Full commit-range cherry-pick** — Uses `merge-base` to capture all worktree commits, not just HEAD.
- **`run-project.sh` — Stale PID cleanup** — Dead PIDs from crashed processes cleaned from `current_tasks` on startup.
- **`run-project.sh` — macOS timeout fallback** — `gtimeout` → `perl -e alarm` chain for bash 3.2 compatibility.
- **`run-project.sh` — Mandatory termination protocol** — Stricter sub-agent JSON output enforcement ("LAST output must be JSON only").

### Changed

- **`/prd` — 7-batch interview** — Expanded from 4 to 7 question batches (Users/Current State, Data/Architecture, Integrations, Quality/Shipping as separate batches). Dynamic question enrichment from company policies and repo scan.
- **CLAUDE.md — Token optimization** — `MAX_THINKING_TOKENS` bumped to 31999. Added `CLAUDE_CODE_DISABLE_ADAPTIVE_THINKING` env var.
- **CLAUDE.md — Linear rules 11 & 12** — Default assignee by team + no-orphan-issues enforcement.
- **13 commands PII-scrubbed** — audit, cleanup, garden, model-route, reanchor, recover-session, remember, run, search, search-reindex, startwork, update-hq refreshed.

### Fixed

- `run-project.sh` — `files_changed` JSON validation in `update_state_completed()`
- `run-project.sh` — Empty PID → null (was crash on empty string)
- `run-project.sh` — `date -u` flag for BSD date UTC correctness
- `run-project.sh` — Per-story branch cleanup after worktree merge (was leaking branches)
- `run-project.sh` — `process_swarm_completion()` receives `start_epoch` for Layer 3 git heuristic

---

## v8.0.1 (2026-03-10)

### Fixed

- **`run-project.sh` — bash 3.2 crash** — 8 `local` declarations outside functions caused `set -e` to exit the script on macOS (bash 3.2). Affected swarm dispatch, sequential retry-skip, and project completion code paths. Replaced with plain variable assignments.
- **`run-project.sh` — worktree self-removal** — When `branchName` matches the repo's current checkout (e.g., both are `main`), `ensure_worktree()` now detects this and skips worktree setup instead of "reusing" the main repo as a worktree. Prevents `cleanup_worktree()` from attempting to `git worktree remove` the main working directory on exit.

## v8.0.0 (2026-03-10)

Policy-first system — all major commands now scan and enforce policies. `/learn` rewrite creates policy files as primary output. 1 new command (`/strategize`), smarter regression gates.

### Added

- **Standard Policy Loading Protocol** (CLAUDE.md) — 5-step protocol for all commands to load company → repo → global policies. Documents which commands implement it.
- **`/startwork` — Policy scan** (Step 2.5) — Sessions now load applicable policies on startup. Displays policy counts + hard-enforcement rule titles in orientation block.
- **`/run-project` — Pre-Loop policy loading** — Orchestrator loads company + repo + global policies before entering the Ralph loop. Hard-enforcement policies block the loop if violated.
- **`/prd` — Repo policy loading** — PRD creation now checks `{repoPath}/.claude/policies/` for repo-scoped constraints (commit hooks, deploy procedures, code location rules).
- **`/run` — Policy loading** (Step 1b) — Worker execution loads company policies from worker path context and repo policies if applicable.
- **`/learn` — Scan existing policies** (Step 4.5) — Before creating new rules, scans existing policy files for updates. Prevents duplicate policies.
- **`/learn` — Policy file output** — Primary output is now structured policy files (YAML frontmatter + Rule + Rationale) in scope-appropriate directories. Worker.yaml injection retained as fallback for worker-specific learnings only.
- **`run-project.sh` — Regression baseline** — Captures pre-existing error counts on first gate run. Only flags errors above baseline as regressions, preventing false positives in repos with pre-existing issues.
- **`run-project.sh` — Headless doc sweep** — `run_doc_sweep()` runs `codex exec` to update 4 documentation layers (internal docs, external docs, repo knowledge, company knowledge) after project completion. Replaces interactive doc-sweep-flag.json.
- **`run-project.sh` — Swarm mode** (`--swarm [N]`) — Parallel story execution via git worktrees. Pre-acquires file locks, dispatches eligible stories as background `codex exec` processes, monitors PIDs with periodic check-ins, cherry-picks commits sequentially. Stories without `files[]` are never swarmed.
- **`run-project.sh` — Signal trapping** — `cleanup_on_signal()` catches SIGINT/SIGTERM, kills swarm children, releases locks/checkouts, sets state to "paused".
- **`run-project.sh` — Worktree isolation** — Each project gets its own git worktree for branch isolation. `check_repo_conflict()` detects concurrent orchestrators on the same repo. `ensure_worktree()` / `cleanup_worktree()` manage lifecycle.
- **`core/settings/orchestrator.yaml` — Swarm config** — New `swarm:` section with `max_concurrency`, `checkin_interval_seconds`, `require_files_declared`.
- **New command** — `/strategize` for strategic prioritization with optional deep review.

### Changed

- **`/learn`** — Major rewrite: policy files are now primary output (was worker.yaml/CLAUDE.md injection). Step 3 scope resolution targets policy directories. Step 5 creates structured policy files per `policies-spec.md`. CLAUDE.md `## Learned Rules` reserved for global promotion of critical rules only.
- **`/startwork`** — Now policy-aware: loads company, repo, and global policies during session startup.
- **`/run-project`** — Now policy-aware: loads policies before first task, passes to sub-agents.
- **`/prd`** — Now loads repo policies in addition to company policies during PRD creation.
- **`/run`** — Now policy-aware: determines company from worker path and loads applicable policies.
- **`/audit`**, **`/handoff`**, **`/harness-audit`**, **`/model-route`** — Various improvements.
- **`run-project.sh`** — Regression gates upgraded with baseline comparison. Headless doc sweep. Swarm mode (+716 lines). Signal trapping. Worktree isolation. Budget caps removed.
- **`/execute-task`** — Self-owned lock skip (orchestrator pre-acquires for swarm). Orchestrator writes `passes` (single-writer pattern).
- **CLAUDE.md** — Added Standard Policy Loading Protocol to Policies section. Updated command count to 44+.

---

## v7.0.0 (2026-03-09)

Hook profiles, audit logging, 9 new commands, 4 new workers, full Ralph orchestrator.

### Added

- **Hook Profiles** — Runtime-configurable hook system via `HQ_HOOK_PROFILE` env var (minimal/standard/strict). All hooks route through `hook-gate.sh`. Disable individual hooks via `HQ_DISABLED_HOOKS`.
- **Token Optimization** (CLAUDE.md) — `MAX_THINKING_TOKENS`, `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE`, `CLAUDE_CODE_SUBAGENT_MODEL` env var documentation.
- **`hook-gate.sh`** — Profile routing hub for all hooks. Reads `HQ_HOOK_PROFILE` and `HQ_DISABLED_HOOKS` before delegating.
- **`detect-secrets.sh`** — PreToolUse hook blocks API keys, tokens, and credentials in bash commands.
- **`observe-patterns.sh`** — Stop hook captures session pattern analysis on conversation end.
- **`core/scripts/audit-log.sh`** — Audit log engine: append, query, summary. JSONL storage at `workspace/metrics/audit-log.jsonl`.
- **9 new commands** — `/audit`, `/brainstorm`, `/dashboard`, `/goals`, `/harness-audit`, `/idea`, `/model-route`, `/quality-gate`, `/tdd`.
- **4 new workers** — `accessibility-auditor` (WCAG 2.2 AA), `exec-summary` (McKinsey SCQA), `performance-benchmarker` (Core Web Vitals + k6), `reality-checker` (final quality gate).

### Changed

- **`settings.json`** — All hooks rewired through `hook-gate.sh`. Added PreToolUse Bash → `detect-secrets`, Stop → `observe-patterns`.
- **`run-project.sh`** — Full Ralph orchestrator (1390 lines). Audit log integration, `--tmux` mode, session ID tracking.
- **`/execute-task`** — Checkout guard prevents concurrent story execution.
- **`/prd`** — Brainstorm detection (steps 3.5 + 5.5) redirects to `/brainstorm` when appropriate.
- **`/run-project`** — Worked example, `--tmux` flag documentation.
- **CLAUDE.md** — Added Token Optimization + Hook Profiles sections. Updated workers section (+4 workers). Updated command count to 35+.
- **`core/workers/registry.yaml`** — Version 8.0 → 9.0. Added 4 new workers. Updated counts: Standalone 6→9, Dev Team 16→17.
- **README.md** — Updated What's New to v7.0.0, command count 18→35+, new directory structure with hooks/.

### Removed

- **PR team workers (6)** — `pr-shared`, `pr-strategist`, `pr-writer`, `pr-outreach`, `pr-monitor`, `pr-coordinator` removed (private/company-specific).
- **`core/knowledge/hq/`** — Duplicate of `core/knowledge/hq-core/`, deleted.

---

## v6.5.1 (2026-03-07)

LSP support, hook improvements, and command cleanup.

### Added
- **LSP section** (CLAUDE.md) — Guidance for using LSP tools (go-to-definition, find-references, type info) over grep when `ENABLE_LSP_TOOL=1` is set
- **LSP setup** (README) — Prerequisites section with setup instructions for enabling LSP
- **Grep safety hook** — PreToolUse hook (`block-hq-grep.sh`) for HQ root grep protection
- **Cross-company settings hook** — PreToolUse hook (`warn-cross-company-settings.sh`) warns when reading settings from wrong company context
- **context-manager worker** — Discover, maintain, and audit project context (4 skills: audit, discover, learn, update)

### Removed
- `/checkemail` — Moved to private (requires personal Gmail config)
- `/email` — Moved to private (requires personal Gmail config)

---

## v6.5.0 (2026-03-06)

Enhanced company isolation, new worker teams, expanded knowledge, and command updates.

### Added

- **Skills section** (CLAUDE.md) — `.claude/skills/` tree with Codex symlink bridge for cross-tool skill sharing.
- **Policies (Learned Rules) section** (CLAUDE.md) — Standalone section documenting policy file directories and precedence for programmatic rule storage.
- **Gemini workers** (3) — `gemini-coder`, `gemini-reviewer`, `gemini-frontend` for Gemini CLI-based code generation, review, and frontend work.
- **knowledge-tagger worker** — Auto-classify and tag knowledge documents.
- **site-builder worker** — Local business website builder.
- **gemini-cli knowledge base** — Gemini CLI integration docs.
- **New knowledge bases indexed** — agent-browser, curious-minds, pr, context-needs, project-context added to CLAUDE.md knowledge list.

### Changed

- **Company Isolation** (CLAUDE.md) — Expanded with manifest infrastructure routing fields (`services`, `vercel_team`, `aws_profile`, `dns_zones`), 3-step operation protocol, credential access policy reference, and stricter hard rules.
- **Workers** (CLAUDE.md) — Updated counts to include social-team (5), pr-team (6), gardener-team (3), gemini-team (3), knowledge-tagger, site-builder.
- **Knowledge Repos** (CLAUDE.md) — Clarified embedded git repo pattern for company knowledge. Added `Reading/searching` note.
- **Search rules** (CLAUDE.md) — Added rows for PRD discovery, worker yaml lookup, and company manifest lookup. Added Glob blocking rule for `prd.json`/`worker.yaml` patterns.
- **Infrastructure-First** (CLAUDE.md) — Updated `/prd` to reference company-scoped project paths.
- **Commands count** (CLAUDE.md) — Updated from 24 to 35+.
- **/execute-task** — Refined codex-reviewer inline pattern, improved back-pressure error handling.
- **/prd** — Company Anchor (Step 0) for automatic company scoping from arguments. Beads sync (Step 7).
- **/run-project** — Externalized to `core/scripts/run-project.sh` bash orchestrator with CLI flags (--max-budget, --model, --timeout, --retry-failed, --verbose). Process-level isolation via `codex exec`.
- **/handoff** — Added knowledge update step (0b) for documenting domain knowledge in company knowledge bases.
- **/learn** — Updated to inject rules into target files (worker.yaml, command .md, knowledge files, CLAUDE.md) with cap enforcement and global promotion.
- **/startwork** — Enhanced with company knowledge loading and Vercel project context.
- **/checkemail** — Email-triage app integration with queue/response JSON schema and Tauri desktop UI.
- **/email** — Expanded cleanup workflow with 4-phase triage, Linear ticket creation, and PRD creation for deferred items.
---

## v6.4.0 (2026-02-23)

Company-scoped projects, file lock acquisition, policy loading, and new commands.

### Added

- **/imessage** — Send iMessage to saved contacts via Messages.app.
- **/execute-task — File lock acquisition** (step 5.5) — Acquires file locks on start, releases on completion/failure. Conflict modes: `hard_block`, `soft_block`, `read_only_fallback`.
- **/execute-task — Policy loading** (step 5.6) — Loads applicable policies from company, repo, and global directories before worker execution.
- **/execute-task — Dynamic file lock expansion** (step 6d.5) — Workers can touch more files than predicted; locks expand dynamically.
- **/execute-task — File lock release on failure** (step 8.0) — Locks released even on task failure to prevent orphaned locks.
- **/execute-task — iMessage notify** (step 7c.5) — Optional completion notifications to contacts whose `context` includes the project.
- **/execute-task — Linear comments** (step 7a.6) — Comment on Linear issues with @mentions on state changes.
- **/run-project — Board sync** (step 4.5) — Sync project status to `board.json` on start and completion.
- **/run-project — File lock conflict check** (step 5a.1) — Skip stories with file conflicts during task selection.
- **/run-project — Linear comments** (step 5a.6) — Comment on issues during state transitions.
- **/prd — Board sync** (step 5.5) — Upsert project entry in `board.json` after PRD creation.
- **/prd — `files` field** — Story schema now includes `files: []` for file lock tracking.

### Changed

- **/execute-task** — Company-scoped project resolution: searches `companies/*/projects/` first, then `projects/` fallback.
- **/prd** — Company-scoped project creation at `companies/{co}/projects/{name}/`. Infrastructure pre-check now creates embedded repos (`git init` in `companies/{co}/knowledge/`).
- **/prd** — STOP after creation + handoff. Hard block on implementation in same session. MANDATORY file creation rule added.
- **/run-project** — Company-scoped project resolution. Auto-reanchor now re-reads policies (not learned rules). Board sync on completion.
- **/newworker** — Updated paths for company-scoped workers (`companies/{co}/workers/{id}/`).
- **/checkpoint** — Knowledge repo git state check now supports embedded repos (not just symlinks).
- **CLAUDE.md — Policies** — Three-directory structure (company > repo > global) with precedence and spec reference.
- **CLAUDE.md — Learning System** — Migrated from inline injection to policy file creation.
- **CLAUDE.md — Knowledge Repos** — Clarified embedded vs symlinked repos.

---

## v6.3.0 (2026-02-21)

Policies, file locking, Glob safety hook, and safe settings.json migration.

### Added

- **CLAUDE.md — Policies** — Company-scoped standing rules (`companies/{co}/policies/`) with hard/soft enforcement. Proactive directives that override default behavior. Template at `companies/_template/policies/example-policy.md`.
- **CLAUDE.md — File Locking** — Story-scoped file flags prevent concurrent edit conflicts in multi-agent projects. Config via `core/settings/orchestrator.yaml`, locks in `.file-locks.json`.
- **Glob safety hook** — PreToolUse hook (`block-hq-glob.sh`) blocks Glob from HQ root, preventing 20s+ timeouts from symlinked repos. Suggests scoped paths instead.
- **companies/_template/policies/** — Policy template for `/newcompany` scaffolding. YAML frontmatter (id, title, scope, trigger, enforcement) + markdown body.
- **/update-hq — settings.json merge** — New 5b-SETTINGS section with JSON-aware hook merging. Preserves user permissions and custom hooks, adds new hook entries from upstream without overwriting.

### Changed

- **CLAUDE.md — Company Isolation** — Added Linear credentials cross-posting guard: validate `workspace` field matches expected company before any Linear API call.
- **CLAUDE.md — Learned Rules** — 4 new rules: pre-deploy domain check, EAS build env vars, Vercel env var trailing newlines, model routing.
- **`.claude/settings.json`** — Added PreToolUse hook entry for Glob safety.
- **/update-hq** — Added settings.json special handling (5b-SETTINGS section), template directory handling, updated step numbering.

---

## v6.2.0 (2026-02-20)

New CLAUDE.md behavioral sections and expanded learned rules.

### Added

- **CLAUDE.md — Session Handoffs** — Explicit handoff workflow: commit first, write handoff.json, update INDEX, create thread. Never plan mode during handoff.
- **CLAUDE.md — Corrections & Accuracy** — Apply user corrections exactly as stated. No re-interpretation or paraphrasing.
- **CLAUDE.md — Sub-Agent Rules** — Sub-agents must commit own work before completing. Orchestrator verifies uncommitted changes.
- **CLAUDE.md — Git Workflow Rules** — Branch verification, merge-over-rebase for diverged branches, hook bypass during merge/rebase, no accidental main commits.
- **CLAUDE.md — Vercel Deployments** — Org/team verification, framework detection checks, SSO fallback to local testing.

### Changed

- **CLAUDE.md — Learned Rules** — 6 new rules: Vercel custom domain deploy safety, Task() sub-agents lack MCP, Shopify 2026 auth, Vercel preview SSO, Vercel domain team move, Vercel framework detection. Max cap raised 10 → 25.

---

## v6.1.0 (2026-02-20)

Codex CLI integration — fixes codex workers not actually calling OpenAI Codex in the pipeline.

### Changed

- **`/execute-task`** — Added inline Codex review step (6c.5) that runs `codex review --uncommitted` directly via Bash instead of spawning a sub-agent. Deterministic — cannot be skipped. Added pre-flight `which codex` check (step 2.5) with graceful degradation. Codex debugger auto-recovery now uses CLI when available.
- **codex-reviewer** — All 3 skills (review-code, improve-code, apply-best-practices) rewritten from MCP tool calls to Codex CLI (`codex review`, `codex exec --full-auto`). Worker YAML updated: MCP section replaced with CLI config.
- **codex-coder** — All 3 skills (generate-code, implement-feature, scaffold-component) rewritten from MCP to `codex exec --full-auto` via Bash.
- **codex-debugger** — All 3 skills (debug-issue, root-cause-analysis, fix-bug) rewritten from MCP to Codex CLI. Root-cause-analysis uses `codex exec --sandbox read-only` for analysis-only mode.
- **codex-engine** — Description updated. MCP server kept for standalone use but no longer required for pipeline execution.

### Fixed

- **Codex workers actually call Codex now** — Previously, Task() sub-agents didn't inherit MCP server connections, so codex-reviewer/coder/debugger could never access their MCP tools. They either skipped the phase or ran as Claude-only reviews. CLI-based approach works because Bash is always available to sub-agents.

## v6.0.0 (2026-02-19)

Major release: 5 worker teams (39 workers), gardener audit system, new commands.

### Added — Worker Teams

- **Dev Team (16 workers)** — Full development team now included (was removed in v5.0.0). Project manager, task executor, architect, backend/frontend/database devs, QA, motion designer, infra dev, code reviewer, knowledge curator, product planner, plus codex workers (coder, reviewer, debugger, engine).
- **Content Team (5 workers)** — Content analysis pipeline: brand voice, sales copy, product accuracy, legal compliance, shared utilities.
- **Social Team (5 workers)** — Social media pipeline: strategist, reviewer, publisher, verifier, shared utilities.
- **PR Team (6 workers)** — Public relations pipeline: strategist, writer, outreach, monitor, coordinator, shared utilities.
- **Gardener Team (3 workers)** — HQ content audit & cleanup: garden-scout (fast scan), garden-auditor (deep validation), garden-curator (execute actions). See `/garden` command.

### Added — Standalone Workers

- **frontend-designer** — Bold UI generation using Anthropic skill
- **qa-tester** — Automated website testing with Playwright + agent-browser
- **security-scanner** — Security scanning and vulnerability detection
- **pretty-mermaid** — Mermaid diagram rendering with 14 themes

### Added — Commands

- **`/garden`** — Multi-worker audit pipeline for detecting stale content, duplicates, orphans, INDEX drift, and conflicts. Three-phase (scout→audit→curate) with human approval gates. Scope by company, directory, or full HQ sweep.
- **`/startwork`** — Lightweight session entry point: pick company or project, gather minimal context.
- **`/newcompany`** — Scaffold a new company with full infrastructure (dirs, manifest, knowledge repo, qmd collection).
- **`/{custom-command}`** — Onboard new students with full pipeline (DB, PRD, deck).

### Changed

- **`core/workers/registry.yaml`** — Version 7.0. Now includes all 39 public workers across 5 teams plus 4 standalone workers.
- **`.claude/CLAUDE.md`** — Updated with gardener-team, company manifest, knowledge repo patterns, learned rules system, auto-checkpoint/handoff hooks.
- **22 existing commands refreshed** — Various improvements to `/checkemail`, `/checkpoint`, `/cleanup`, `/decide`, `/email`, `/execute-task`, `/handoff`, `/learn`, `/metrics`, `/newworker`, `/nexttask`, `/prd`, `/reanchor`, `/recover-session`, `/remember`, `/run`, `/run-project`, `/search`, `/search-reindex`.
- **Knowledge bases expanded** — New: agent-browser specs, PR knowledge, curious-minds. Updated: Ralph, hq-core, dev-team, design-styles, loom, workers, projects.

### Breaking

- Registry version 6.0 → 7.0 with restructured worker paths and team groupings. If you have custom workers, merge carefully.
- Dev team workers re-added (removed in v5.0.0). If you built custom equivalents, review for conflicts.

---

## v5.5.2 (2026-02-17)

### Added
- **Auto-checkpoint hooks** — PostToolUse hooks detect git commits and report/draft generation, nudge Claude to write lightweight thread files automatically. No more manual `/checkpoint` after every commit.
- **Auto-handoff hook** — PreCompact hook fires when context window fills, nudges Claude to run `/handoff` before state is lost.
- `.claude/hooks/auto-checkpoint-trigger.sh` — PostToolUse detection script
- `.claude/hooks/auto-handoff-trigger.sh` — PreCompact detection script
- `.claude/settings.json` — Hook registration (PostToolUse + PreCompact)

### Changed
- `/checkpoint` — New step 1: checks for recent auto-checkpoint (<5 min) and upgrades it to full checkpoint instead of duplicating
- `/cleanup` — Added 14-day auto-checkpoint purge (separate from 30-day manual thread archival)
- `CLAUDE.md` — Replaced aspirational Auto-Checkpoint/Auto-Handoff sections with concrete hook-backed procedures
- `core/knowledge/hq-core/thread-schema.md` — Added `type` field (`checkpoint` | `auto-checkpoint` | `handoff`) and lightweight auto-checkpoint schema variant

---

## v5.5.1 (2026-02-17)

### Changed
- `/setup` — `repos/public/` and `repos/private/` creation promoted to strict, first step in Phase 2. Removed duplicate `mkdir` calls.
- `/update-hq` — Added repos directory validation to Phase 4 pre-flight. Creates missing `repos/public/` and `repos/private/` during migration.

---

## v5.5.0 (2026-02-16)

### Added
- `/recover-session` — Recover dead Claude Code sessions that hit context limits without running `/handoff`. Reconstructs thread JSON from JSONL session data.
- `/update-hq` — Renamed from `/migrate`. Upgrade HQ from latest starter-kit release (friendlier command name).

### Changed
- `.claude/CLAUDE.md` — Updated command count (19→23), added Communication section with `/email`, `/checkemail`, `/decide`, added `/recover-session` to Session Management

### Fixed
- Scrubbed remaining company-specific reference from v5.4.0 changelog

### Renamed
- `/migrate` → `/update-hq` — Same functionality, more intuitive name

---

## v5.4.0 (2026-02-12)

### Added
- `/checkemail` — Quick inbox cleanup: auto-archive junk, then triage what matters one at a time
- `/decide` — Human-in-the-loop batch decision UI for classifying, reviewing, or triaging 5+ items
- `/email` — Multi-account Gmail management via gmail-local MCP
- **HQ Desktop knowledge** — 12 spec files for the upcoming HQ Desktop app (terminal sessions, knowledge browser, worker management, project views, notifications, event sources)
- `hq-core/quick-reference.md` — Lookup tables for workers, commands, repos
- `hq-core/starter-kit-compatibility-contract.md` — Contract between HQ and starter-kit
- `hq-core/desktop-claude-code-integration.md` — Claude Code integration specs
- `hq-core/desktop-company-isolation.md` — Company isolation for desktop
- `hq-core/hq-structure-detection.md` — HQ structure detection logic

### Changed
- `/run-project` — Sub-agents now explicitly forbidden from using EnterPlanMode/TodoWrite (prevents Claude from overriding the PRD orchestrator with its own plan)
- `/execute-task` — Added anti-plan rule to Rules section (defense-in-depth)
- `/checkpoint`, `/cleanup`, `/handoff`, `/metrics`, `/newworker`, `/reanchor`, `/remember`, `/run`, `/search`, `/search-reindex` — Various improvements and refinements
- Codex workers (codex-coder, codex-reviewer, codex-debugger) — Updated worker configs and skills
- Knowledge files updated: `index-md-spec.md`, `thread-schema.md`, `skill-schema.md`, `state-machine.md`, `projects/README.md`, `core/workers/README.md`

### Fixed
- Scrubbed remaining PII from prior releases (company names in examples, absolute paths)
- Removed company-specific command references from changelog and migration guide

## v5.3.0 (2026-02-11)

### Added
- **Codex Workers (3)** — Production-ready AI workers powered by OpenAI Codex SDK via MCP:
  - `codex-coder` — Code generation, feature implementation, component scaffolding (3 skills)
  - `codex-reviewer` — Code review, targeted improvements, best-practices pass (3 skills)
  - `codex-debugger` — Error diagnosis, root-cause analysis, bug fixing with back-pressure loop (3 skills)
- **MCP Integration Pattern** — Workers can now connect to external AI tools via Model Context Protocol. Codex workers demonstrate the shared MCP server pattern (codex-engine wraps the Codex SDK, three workers share it).
- **9 skill files** — Full markdown skill definitions with process steps, arguments, output schemas, and human checkpoints for all codex workers.
- **README — Codex Workers section** — Complete documentation with usage examples, prerequisites, and architecture overview.
- **README — OpenAI Codex** added to prerequisites table (optional).

### Changed
- **`core/workers/sample-worker/worker.yaml`** — Enhanced with modern patterns: MCP integration (commented-out template), reporting section, spawn_method, retry_attempts, dynamic context loading, verification with back-pressure commands, human checkpoints.
- **`core/workers/registry.yaml`** — Version 5.0 → 6.0. Added dev-team section with 3 codex workers.
- **`.claude/CLAUDE.md`** — Added MCP Integration section, updated Workers section with bundled worker listings, updated structure tree with dev-team directory.
- **README** — Updated "What's New" to lead with Codex Workers + MCP (v5.3). Worker YAML example updated to show modern patterns (execution, verification, MCP, state_machine). Updated worker type examples.

---

## v5.2.0 (2026-02-11)

### Added
- **`/setup` — CLI dependency checks**: Now checks for GitHub CLI (`gh`) and Vercel CLI (`vercel`) during setup, with install + auth instructions. Non-blocking (recommended, not required except `claude` itself).
- **`/setup` — Knowledge repo scaffolding**: Setup now creates a personal knowledge repo (`repos/private/knowledge-personal/`) as a proper git repo and symlinks it into `companies/personal/knowledge/`. Explains the symlink pattern and how to convert bundled knowledge later.
- **README — Prerequisites table**: New section listing all CLI tools (claude, gh, qmd, vercel) with install commands.
- **README — Knowledge Repos guide**: Full walkthrough: how symlinks work, creating repos, committing changes, converting bundled knowledge.
- **README — `repos/` in directory tree**: Directory structure now shows `repos/public/` and `repos/private/`.

### Changed
- **`.claude/CLAUDE.md`** — Knowledge Repos "Adding new knowledge" expanded from one-liner to step-by-step with commands for HQ-level and company-scoped knowledge.
- **`/setup`** — Phase 0 expanded (2 checks → 4), Phase 2 now includes knowledge repo creation + symlinks + `.gitignore` updates. Time estimate 2min → 5min.

---

## v5.1.0 (2026-02-08)

### Added
- **Context Diet** — New section in `.claude/CLAUDE.md` with lazy-loading rules to minimize context burn on session start. Sessions no longer pre-load INDEX.md or agents.md unless the task requires it.

### Changed
- **`.claude/CLAUDE.md`** — Added Context Diet section, updated Key Files to discourage eager loading
- **`/checkpoint`** — Recent threads now written to `workspace/threads/recent.md` (not embedded in INDEX.md). INDEX.md gets timestamp-only updates.
- **`/handoff`** — Same change: threads to `recent.md`, slim INDEX.md updates
- **`/reanchor`** — Added "When to Use" guidance: only run when explicitly called or disoriented, never auto-trigger
- Knowledge files refreshed: `Ralph/11-team-training-guide.md`, `hq-core/index-md-spec.md`, `hq-core/thread-schema.md`, `core/workers/README.md`, `core/workers/skill-schema.md`, `core/workers/state-machine.md`, `core/workers/templates/base-worker.yaml`, `projects/README.md`

---

## v5.0.0 (2026-02-07)

### Added
- **`/personal-interview`** — Deep conversational interview to build your profile and social voice. Populates `profile.md`, `voice-style.md`, and `agents.md` from ~18 thoughtful questions.
- **`core/workers/sample-worker/`** — Example worker with `worker.yaml` and `skills/example.md`. Copy and customize to build your own.

### Changed
- **`/setup`** — Simplified from 5 phases to 3. Now asks just name, work, and goals. Recommends `/personal-interview` for deeper profile building.
- **`.claude/CLAUDE.md`** — Updated structure (18 commands, sample-worker), added `/personal-interview` to commands table. Removed bundled worker listings.
- **`/execute-task`** — Added codebase exploration guidance (qmd collection search for workers), Linear sync integration for completed tasks
- **`/handoff`** — Added auto-commit of HQ changes before handoff (not just knowledge repos)
- **`/prd`** — Added target repo scanning via qmd collections during PRD creation
- **`/run-project`** — Added Linear sync integration (sets tasks to "In Progress" on execution start)
- **`/search`** — Added company auto-detection from context (cwd, active worker, recent files), enhanced collection scoping
- **`/search-reindex`** — Multi-collection architecture docs, instructions for adding new repo collections
- **`/cleanup`**, **`/reanchor`** — Genericized company INDEX paths
- `core/workers/registry.yaml` — Version 5.0, sample-worker only
- `core/knowledge/Ralph/11-team-training-guide.md` — Expanded with week-by-week team training insights
- `core/knowledge/hq-core/index-md-spec.md` — Genericized company references
- `core/knowledge/workers/README.md`, `skill-schema.md` — Updated examples
- `core/knowledge/projects/README.md` — Updated project examples

### Removed
- **All bundled workers** — `core/workers/dev-team/` (12 workers), `core/workers/content-*/` (5 workers), `core/workers/security-scanner/` removed. Build your own with `/newworker` using `sample-worker/` as reference.
- **`starter-projects/`** — Removed. Use `/prd` to create projects.

### Breaking
- Workers directory restructured: all pre-built workers removed. If you use dev-team or content workers, keep your existing copies.
- `/setup` no longer offers starter project selection. Use `/prd` + `/newworker` instead.

---

## v4.0.0 (2026-01-31)

### Added
- **`/learn`** — Automated learning pipeline: captures learnings from task execution/failure and injects rules directly into the files they govern (worker.yaml, command .md, knowledge files, or CLAUDE.md). Deduplicates via qmd, supports global promotion, event logging.
- **INDEX.md System** — Hierarchical INDEX.md files provide navigable maps of HQ. Auto-updated by `/checkpoint`, `/handoff`, `/reanchor`, `/prd`, `/run-project`, `/newworker`. Spec at `core/knowledge/hq-core/index-md-spec.md`
- **Knowledge Repos** — Knowledge folders can now be independent git repos, symlinked into HQ for versioning and sharing
- **Learning System** — Rules injected directly into source files (worker.yaml, commands, knowledge, CLAUDE.md). `/learn` + `/remember` pipeline with dedup, event logging, and global cap (20 rules)
- **Auto-Learn (Build Activities)** — `/newworker`, `/prd`, new core/knowledge/commands auto-register themselves via `/learn`
- **Search rules** — Formal policy: use qmd for HQ content search, never Grep/Glob for topic search
- `core/knowledge/Ralph/11-team-training-guide.md` — Team training guide for Ralph methodology
- `core/knowledge/hq-core/checkpoint-schema.json` — Checkpoint data format
- `core/knowledge/hq-core/index-md-spec.md` — INDEX.md specification

### Changed
- **`.claude/CLAUDE.md`** — Major rewrite: added INDEX.md System, Knowledge Repos, Learning System, Auto-Learn, Search rules sections. Command count 16 → 17
- **All 14 public commands refreshed** — `/checkpoint` (knowledge repo state), `/cleanup` (INDEX.md audit + knowledge repo checks), `/execute-task` (learnings integration, orchestrator output), `/handoff` (knowledge repo commits, INDEX.md regen), `/metrics`, `/newworker` (auto-learn + INDEX updates), `/prd` (auto-learn + INDEX updates), `/reanchor` (INDEX-based context loading), `/remember` (delegates to /learn), `/run-project` (fresh-context sub-agent pattern, auto-reanchor between tasks), `/run` (learnings loading), `/search-reindex`, `/search`
- `core/workers/registry.yaml` — Version 3.0 → 4.0, dev team count 13 → 12
- `core/knowledge/hq-core/thread-schema.md` — Added knowledge repo tracking
- `core/knowledge/workers/README.md`, `skill-schema.md`, `state-machine.md` — Updated
- `core/knowledge/projects/README.md` — Updated
- `core/workers/dev-team/code-reviewer/skills/review-pr.md` — Generalized E2E checks
- `core/workers/dev-team/frontend-dev/worker.yaml` — Generalized E2E requirements
- `core/workers/dev-team/qa-tester/worker.yaml` — Generalized E2E testing
- `core/workers/dev-team/task-executor/skills/validate-completion.md` — Added E2E manifest validation

### Removed
- `core/knowledge/pure-ralph/` — Removed (pure-ralph patterns merged into Ralph methodology core)

---

## v3.3.0 (2026-01-28)

### Added
- **Auto-Handoff** — Claude now auto-runs `/handoff` when context usage hits 70%, preserving session continuity without manual intervention
- `/setup` and `/exit-plan` now included in starter kit

### Changed
- **Command visibility overhaul** — 16 public commands (down from 29). Content, design, and company-specific commands moved to private
- All 16 public commands refreshed with latest improvements
- `.claude/CLAUDE.md` — Updated command tables, added Auto-Handoff section, count 29 → 16
- `core/workers/registry.yaml` — Paths updated to flat structure (`core/workers/` not `core/workers/public/`)
- Knowledge files PII-scrubbed

### Removed
- `/contentidea`, `/suggestposts`, `/scheduleposts`, `/preview-post`, `/post-now` — moved to private (content pipeline)
- `/humanize` — moved to private (content polish)
- `/generateimage`, `/svg`, `/style-american-industrial`, `/design-iterate` — moved to private (design tools)
- `/publish-kit`, `/pure-ralph` — moved to private
- `/hq-sync` — moved to private

---

## v3.2.0 (2026-01-28)

### Added
- **`/remember`** - Capture learnings when things don't work right. Injects rules directly into relevant files (worker.yaml, commands, CLAUDE.md, skills) instead of a separate database. Supports deduplication via qmd search and Ralph integration for auto-capture on back-pressure failures.
- `core/workers/registry.yaml` - Added `frontend-designer` and `qa-tester` standalone workers

### Changed
- All 28 existing public commands refreshed with latest improvements
- `.claude/CLAUDE.md` - Command count 28 → 29, added `/remember` to session management
- `core/workers/registry.yaml` - Version 2.0 → 3.0

---

## v3.1.0 (2026-01-28)

### Changed
- **`/prd`** - Merged `/newproject` into `/prd`. Single command now handles discovery, PRD generation (prd.json + README.md), orchestrator registration, beads sync, and execution choice
- **`/run-project`** - Strict prd.json validation: hard stop if missing, field validation on load, no README.md fallback
- **`/execute-task`** - Same strict prd.json validation as `/run-project`
- **`/newworker`** - Updated `/newproject` references to `/prd`
- **`/nexttask`** - Updated `/newproject` reference to `/prd`
- **`.claude/CLAUDE.md`** - Command count 29 → 28, removed `/newproject` from project commands

### Removed
- **`/newproject`** - Merged into `/prd`. Use `/prd` for all project planning

### Breaking
- `/newproject` no longer exists. Use `/prd` instead (same discovery flow + now outputs prd.json)
- `/run-project` and `/execute-task` require `prd.json` with `userStories` array (not `features`). Legacy PRDs must be migrated.

---

## v3.0.0 (2026-01-27)

### Added
- **`/humanize`** - Remove AI writing patterns from drafts
- **`/pure-ralph`** - External terminal orchestrator for autonomous PRD execution
- **`/svg`** - Generate minimalist abstract white line SVG graphics
- **`/search-reindex`** - Reindex and re-embed HQ for qmd search
- `core/knowledge/pure-ralph/` - Pure Ralph loop patterns, branch workflow, and learnings
- `core/knowledge/design-styles/ethereal-abstract.md` - Ethereal abstract style guide
- `core/knowledge/design-styles/liminal-portal.md` - Liminal portal style guide
- `core/knowledge/hq/checkpoint-schema.json` - Checkpoint data format
- `core/knowledge/projects/` - Project creation guidelines and templates

### Changed
- **`/search`** - Upgraded to qmd-powered semantic + full-text search (BM25, vector, hybrid modes)
- **`/handoff`** - Added search index update step (`qmd update && qmd embed`)
- **`/run-project`** - Updated orchestration pattern with inline worker pipeline execution
- **`/execute-task`** - Worker names aligned with actual dev-team worker IDs; added `content` task type
- **`.claude/CLAUDE.md`** - Updated command count (22 → 29), added Design section, qmd Search section, new knowledge refs

### Breaking
- `/search` syntax changed to qmd-based queries. Install [qmd](https://github.com/tobi/qmd) or use the built-in grep fallback.

---

## v2.1.0 (2026-01-26)

### Added
- **`/generateimage`** - Generate images via Gemini Nano Banana (gnb)
- **`/post-now`** - Post approved content to X or LinkedIn immediately
- **`/preview-post`** - Preview social drafts, select images, approve for posting
- **`/publish-kit`** - Sync HQ → hq-starter-kit with PII scrubbing

### Changed
- **`/contentidea`** - Enhanced multi-platform workflow with:
  - Image generation per approved style (7 styles)
  - Visual prompt patterns by theme
  - Anti-AI slop rules (humanizer)
  - Preview site sync
- **`/scheduleposts`** - Improved queue management and image generation workflow
- **`/style-american-industrial`** - Expanded monochrome variant with CSS variables
- **`/metrics`** - Updated example worker names
- **`/run`** - Updated example worker names
- **`/search`** - Updated example worker names
- **`/suggestposts`** - Generalized for any user

### Fixed
- Consistent PII scrubbing across all skills

---

## v2.0.0 (2026-01-25)

Major release: Project orchestration, content pipeline, and 18 production workers.

### Project Orchestration
- **`/run-project`** - Execute entire projects via Ralph loop
- **`/execute-task`** - Worker-coordinated task execution
- **`/prd`** - Enhanced PRD generation with HQ context awareness
- `workspace/orchestrator/` - Project state tracking
- `workspace/learnings/` - Captured insights from executions

### Content Pipeline
- **`/contentidea`** - Build raw idea into full content suite (one-liner → post → article)
- **`/suggestposts`** - Research-driven post suggestions aligned with goals
- **`/scheduleposts`** - Smart timing for posting based on content inventory
- `social-content/drafts/` - Platform-specific draft storage (x/, linkedin/)
- `workspace/content-ideas/inbox.jsonl` - Idea capture

### Dev Team (13 workers)
Complete development team for autonomous coding:
- `project-manager` - PRD lifecycle, issue selection
- `task-executor` - Analyze & route to workers
- `architect` - System design, API design
- `backend-dev` - API endpoints, business logic
- `frontend-dev` - React/Next components
- `database-dev` - Schema, migrations
- `qa-tester` - Testing, validation
- `motion-designer` - Animations, polish
- `infra-dev` - CI/CD, deployment
- `code-reviewer` - PR review, quality gates
- `knowledge-curator` - Update knowledge bases
- `product-planner` - Technical specs

### Content Team (5 workers)
Specialized content analysis workers:
- `content-brand` - Voice, messaging, tone
- `content-sales` - Conversion copy, CTAs
- `content-product` - Technical accuracy
- `content-legal` - Compliance, claims
- `content-shared` - Shared utilities (library)

### New Commands
- **`/search`** - Full-text search across threads, checkpoints, PRDs, workers
- **`/design-iterate`** - Design A/B testing with git branches
- **`/metrics`** - Worker execution metrics
- **`/cleanup`** - Audit and clean HQ
- **`/exit-plan`** - Force exit from plan mode

### Auto-Checkpoint
- Sessions auto-save to `workspace/threads/`
- Format: `T-{timestamp}-{slug}.json`
- Triggers: worker completion, git commit, file generation
- Never lose work to context limits

### Knowledge Bases
- `core/knowledge/hq-core/` - Thread schema, workspace patterns
- `core/knowledge/ai-security-framework/` - Security best practices
- `core/knowledge/design-styles/` - Design guidelines + swipes
- `core/knowledge/dev-team/` - Development patterns
- `core/knowledge/loom/` - Agent patterns reference
- Updated `core/knowledge/workers/` with templates

### Registry
- Upgraded to version 2.0 format
- Added team grouping
- Worker type taxonomy (CodeWorker, ContentWorker, SocialWorker, ResearchWorker, OpsWorker, Library)

---

## 2026-01-21

### PRD-First Planning
Added rules to redirect Claude's built-in planning to HQ's PRD system.

**Problem:** Claude Code triggers session-local plan mode for "complex" tasks. These plans live in `.claude/plans/`, are ephemeral, and compete with HQ's persistent PRD workflow.

**Solution:** Skills now redirect to `/newproject` when complex planning is needed. Plans belong in `prd.json` files that persist across sessions and integrate with `/ralph-loop`.

**Changes:**
- All skills: Redirect `EnterPlanMode` → suggest `/newproject` instead
- All skills: Redirect `TodoWrite` → PRD features track tasks

**Result:** Planning happens in the right place (PRD), not session-local files.
