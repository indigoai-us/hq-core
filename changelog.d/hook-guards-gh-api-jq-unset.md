The Bash scope and credential-file guards no longer block common read-only commands:
- `gh api` loops whose endpoint carries a loop variable (`for p in a b; do gh api repos/o/$p/hooks; done`);
- jq filters and the `--jq`, `-q` and `--template` programs of `gh` output commands (`select(.base.ref=="main")`);
- JavaScript environment accessors (`process.env`, `import.meta.env`, `Deno.env`, `Bun.env`) inside interpreter code strings;
- a for-loop over literal words when an `unset` elsewhere in the command names other variables (`unset GH_TOKEN; for r in a b; do ...; done`).

What gh reads from a file is still checked: the `gh api` `-F`/`--field` and `--input` values, in any spelling, including bundled short options such as `-iF` read the way gh parses them. Content endpoints (contents, blobs, archives, raw) and endpoint words starting with `@` are also still checked. `--template`, `--jq` and `-q` values are skipped only on built-in gh output commands (list, view, status, checks and similar, `gh search` and `gh api`), and `--jq`/`-q` only with `--json` or on `gh api`. On `gh pr|issue create|new`, on gh aliases and on extensions they keep the check. An `unset` of a name that zsh ties to the loop or assigned variable (`path` and `PATH`, `fpath` and `FPATH`, and the other tied pairs) is treated as changing that variable.
