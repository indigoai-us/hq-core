#!/usr/bin/env node
// super-conductor-merge-gate.mjs — a merge from a /super-conductor session
// needs an answered decision row for that repo, PR and head.
//
// A session is gated when it is on a conduct link (workspace/lanes-links/
// by-session/<session id>) whose link has a decision queue
// (workspace/reports/conduct/<link>-decisions.jsonl): the conductor itself and
// every lane it conducts. In a gated session:
//   - `gh pr merge` must name the repo (-R owner/repo, or a PR URL), the PR by
//     number or URL, and the head (--match-head-commit <sha>);
//   - the newest answered or relayed row whose ref is
//     "merge <owner/repo> <pr> <sha>" (sha prefixes of 7+ match) must have a
//     go answer (Merge, Go, Yes, Approve, Ship), not a hold;
//     A row whose ref is "merge-batch <owner/repo> <pr:sha> <pr:sha> ..." is
//     the go for each listed pr:sha pair;
//   - `gh api .../pulls/<n>/merge` is refused (use gh pr merge).
// Sessions on no link, or on a link with no decision queue, are not gated.
//
// Standing merge order (company scoped). When the session's company (from
// workspace/sessions/<session id>/meta.yaml company_slug) has
// companies/<slug>/settings/merge-standing-order.yaml with
//     enabled: true
//     repos: ["owner/*", "owner/repo"]      (globs; * matches within a segment)
// and the merge's repo matches one glob, a clean review on that exact head
// stands in for the go row. It needs both:
//   (a) workspace/merge-reviews/<owner>__<repo>-<pr>-<full head sha>.json with
//       {"repo":"owner/repo","pr":7,"head_sha":"<40 hex>","verdict":"clean",
//        "critical":0,"checks":"green", ...}, written by the reviewing agent;
//       "reviewer_session" names the session that reviewed; it must differ
//       from the merging session;
//   (b) one `gh pr view <pr> -R <repo> --json
//       headRefOid,mergeStateStatus,statusCheckRollup` (5 s timeout) showing
//       the same head, mergeStateStatus CLEAN (so required checks that have
//       not reported count against the merge), and every reported check
//       passed (CheckRun COMPLETED with SUCCESS/NEUTRAL/SKIPPED, StatusContext
//       SUCCESS). Any other state, an empty rollup, another head, or any gh
//       error refuses.
// Holds fail closed: any answered or relayed non-go row whose ref or question
// names the PR is a hold, on any head or none: a repo-less "PR N", "#N" or
// "prN" (every repo), or the repo's short name or a company alias
// (aliases: {word: owner/repo} in merge-standing-order.yaml) with the number
// as a token. Rows are ordered by answered time, not by later relays. A go needs a merge ref for this exact head and
// must be newer than the newest hold. A hold refuses even under a standing
// order. The shim refuses a merge-looking command when the gate itself exits
// non-zero or crashes.
// All gh calls in one hook run share a 7 s budget; running out refuses. Under
// a standing order a command may hold only one merge.
// Trust model: the marker and the company meta are local files that any
// session in this HQ can write, so the standing order trusts the sessions of
// that HQ. The reviewer_session check stops a session from vouching for its
// own merge by accident; it does not stop a session that forges the field.
// GitHub's live head and merge state are the part a session cannot forge.
// No resolvable company, no file, enabled not true, or no matching glob means
// no standing order: the go row is required as before.
//
//   node core/scripts/super-conductor-merge-gate.mjs check --root <hq> --session <id> --command <text>
//     exit 0 allow; exit 3 refuse, with the reason on stdout.
//   node core/scripts/super-conductor-merge-gate.mjs hook [<hq root>]
//     PreToolUse JSON on stdin; prints a deny decision, or nothing to allow.
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { isMain } from './lib/super-conductor-scope.mjs';
import { readRows, fold } from './super-conductor-decisions.mjs';

const SAFE = /^[A-Za-z0-9._-]{1,200}$/;

export function gatedLink(root, sid) {
  if (!SAFE.test(sid || '')) return null;
  let link;
  try { link = fs.readFileSync(path.join(root, 'workspace', 'lanes-links', 'by-session', sid), 'utf8').trim().split(/\s+/)[1]; } catch { return null; }
  if (!SAFE.test(link || '')) return null;
  const queue = path.join(root, 'workspace', 'reports', 'conduct', `${link}-decisions.jsonl`);
  return fs.existsSync(queue) ? { link, queue } : null;
}

const VALUE_FLAGS = new Set(['-R', '--repo', '--match-head-commit', '-b', '--body', '-F', '--body-file', '-t', '--subject', '-A', '--author-email', '-X', '--method', '-H', '--header', '-f', '--raw-field', '--field', '--hostname', '-q', '--jq', '--template']);

// Text-processing commands. The words after one of these are text (a grep
// pattern, a sed script, an echo line), not a command to run. The exemption
// is decided for the whole command, not per segment, and only holds when
// nothing in the command can run or export that text: every segment's
// command word is a text command (or cd), there is no substitution,
// subshell, redirection or brace group anywhere ($ ` ( ) < > { }), no alias,
// function, exec, eval or source word, sed has no e or w flag or command,
// awk has no system, getline or in-place, printf has no -v, and rg has no
// --pre or --pre-glob. Anything
// else — a launcher such as env, sudo, timeout 60, hq secrets exec ... --,
// a pipe into sh, a wrapper this list has never heard of — keeps the gate,
// so unknown shapes fail closed.
const TEXT_COMMANDS = new Set(['grep', 'rg', 'sed', 'awk', 'echo', 'printf', 'cat']);

function splitTokens(seg) {
  // Braces split too, so BEGIN{gh ... (awk) and { gh ...; } expose gh.
  return seg.trim().split(/[\s{}]+/).filter(Boolean).map((t) => t.replace(/^[({`$]+/, '').replace(/[)}`]+$/, '')).filter(Boolean);
}
function commandWord(tok) {
  return tok.find((t) => !/^[A-Za-z_][A-Za-z0-9_]*=/.test(t)) || '';
}
function textOnlyCommand(text, parts) {
  if (/[$`()<>{}]/.test(text)) return false;
  if (/\b(alias|function|exec|eval|source)\b/.test(text)) return false;
  for (let p = 0; p < parts.length; p += 2) {
    const tok = splitTokens(parts[p]);
    if (tok.length === 0) continue;
    const name = path.basename(commandWord(tok));
    if (name === 'cd') continue;
    if (!TEXT_COMMANDS.has(name)) return false;
    if (name === 'sed' && tok.some((t) => /(^|[^a-z])e[a-z]*$/.test(t) || /\/[a-zA-Z0-9#]*[eEwW]/.test(t))) return false;
    if (name === 'awk' && /system|getline|inplace|(^|\s)-i/.test(parts[p])) return false;
    if (name === 'printf' && tok.includes('-v')) return false;
    // rg --pre COMMAND (and --pre-glob, which only works with it) runs
    // COMMAND on every file searched, so the text can be run.
    if (name === 'rg' && tok.some((t) => /^--pre(-glob)?(=|$)/.test(t))) return false;
  }
  return true;
}

// Every `gh ... pr merge` and `gh api .../pulls/<n>/merge` in a command, read
// from a copy with shell quotes and backslashes removed (so g'h' and "pr"
// cannot slip past), split on ; & | and newlines.
export function findMerges(command) {
  const text = String(command || '').replace(/["'\\]/g, '');
  const out = [];
  const parts = text.split(/([;&|\n]+)/);
  const textOnly = textOnlyCommand(text, parts);
  for (let p = 0; p < parts.length; p += 2) {
    const seg = parts[p];
    const tok = splitTokens(seg);
    // No guessing at the subcommand position (a value flag before it, as in
    // gh -R owner/repo pr merge or gh -X PUT api, would shift it). After any
    // gh token: the words "pr merge" in sequence anywhere make it a PR merge;
    // otherwise an "api" word with a /pulls/<n>/merge path makes it an API
    // merge. A false match (the words inside a --body) is refused, never let
    // through.
    const g = tok.findIndex((t) => path.basename(t) === 'gh');
    if (g < 0) continue;
    // In a text-only command, gh is a word in a text command's text, not the
    // command being run.
    if (textOnly && commandWord(tok) !== tok[g]) continue;
    let k = -1;
    for (let i = g + 1; i < tok.length - 1; i++) if (tok[i] === 'pr' && tok[i + 1] === 'merge') { k = i; break; }
    if (k < 0) {
      if (tok.slice(g + 1).includes('api') && /\/pulls\/\d+\/merge\b/.test(tok.slice(g + 1).join(' '))) out.push({ api: true });
      continue;
    }
    // Flags are read from every word after gh (so -R before "pr" counts); the
    // PR is the first plain word after "merge".
    const m = { repo: '', pr: '', sha: '', target: '' };
    for (let i = g + 1; i < tok.length; i++) {
      if (i === k || i === k + 1) continue;
      let t = tok[i];
      let v;
      const eq = t.indexOf('=');
      if (t.startsWith('-') && eq > 0) { v = t.slice(eq + 1); t = t.slice(0, eq); }
      if (VALUE_FLAGS.has(t)) {
        if (v === undefined) v = tok[++i] || '';
        if (t === '-R' || t === '--repo') m.repo = v;
        if (t === '--match-head-commit') m.sha = v;
        continue;
      }
      if (t.startsWith('-')) continue;
      if (i > k + 1 && !m.target) m.target = t;
    }
    const url = /github\.com\/([^/\s]+\/[^/\s]+)\/pull\/(\d+)/.exec(m.target);
    if (url) { m.repo = m.repo || url[1]; m.pr = url[2]; } else if (/^#?\d+$/.test(m.target)) m.pr = m.target.replace('#', '');
    m.repo = m.repo.replace(/^https?:\/\/github\.com\//, '').replace(/\.git$/, '').toLowerCase();
    m.sha = m.sha.toLowerCase();
    out.push(m);
  }
  return out;
}

const GO = /\b(merge|go|yes|approve[ds]?|ship)\b/i;
// Every no-go word from #2069's leading-intent and MERGE_NOGO rules, plus
// never, cancel, abort, nope, nah and pause; any one anywhere is a no-go.
// Stems (hold, wait, stop, skip, paus, cancel, abort) match any ending, so
// "holding", "waiting", "cancelling" and "pausing" are no-gos too.
const NOGO = /\b(?:hold\w*|held|wait\w*|stop\w*|skip\w*|paus\w*|cancel\w*|abort\w*|(?:no|not|don'?t|dont|do not|later|never|nope|nah)\b)/i;
// An answer is a go only when it has a go word and no no-go word anywhere.
// A hold, wait, no, not, don't, skip, stop or later in any clause ("Yes.
// Hold.", "Approve, but hold", "Go. Actually wait", "Yes, merge it, not
// urgent") makes the whole answer a no-go, and such a row counts as a hold.
// Curly apostrophes are normalized, so "Don’t merge" is a no-go.
export function isGo(answer) {
  const a = String(answer || '').replace(/[‘’]/g, "'").trim();
  return GO.test(a) && !NOGO.test(a);
}

const shaMatch = (a, b) => /^[0-9a-f]{7,40}$/.test(a) && /^[0-9a-f]{7,40}$/.test(b) && (a.startsWith(b) || b.startsWith(a));

// Repo, PR and optional sha pairs a row's ref names, in any of these forms
// (case-insensitive): "merge <owner/repo> <pr> [<sha>]",
// "merge-batch <owner/repo> <pr[:sha]> ...", or any ref containing
// github.com/<owner>/<repo>/pull/<n> (optionally followed by a sha).
function refTargets(text) {
  const out = [];
  const norm = (r) => r.replace(/^https?:\/\/github\.com\//i, '').replace(/\.git$/i, '').toLowerCase();
  const hex = (x) => (/^[0-9a-f]{7,40}$/i.test(x || '') ? x.toLowerCase() : '');
  const one = /^merge\s+(\S+)\s+#?(\d+)(?:\s+(\S+))?\s*$/i.exec(text);
  if (one && !/\/pull\//i.test(one[1])) out.push({ repo: norm(one[1]), pr: one[2], sha: hex(one[3]) });
  const batch = /^merge-batch\s+(\S+)\s+(.+)$/i.exec(text);
  if (batch) {
    for (const pair of batch[2].trim().split(/\s+/)) {
      const pr = /^#?(\d+)(?::(\S+))?$/.exec(pair);
      if (pr) out.push({ repo: norm(batch[1]), pr: pr[1], sha: hex(pr[2]) });
    }
  }
  const urlRe = /github\.com\/([^/\s]+\/[^/\s]+)\/pull\/(\d+)(?:\S*\s+([0-9a-f]{7,40})\b)?/gi;
  let u;
  while ((u = urlRe.exec(text))) out.push({ repo: norm(u[1]), pr: u[2], sha: hex(u[3]) });
  return out;
}

// Does this text name this PR? Fail-closed match used for holds. Either:
//   - a repo-less PR marker for this number: "PR N", "PR#N", "prN" (glued),
//     or "#N", case-insensitive; this names the PR in every repo; or
//   - this repo, by its short name (with or without owner, bounded by
//     non-alphanumerics) or by an alias word from the company's
//     merge-standing-order.yaml aliases map, together with the PR number as
//     its own token (non-alphanumeric split, "prN" split into pr + N, 7-40
//     char hex sha tokens ignored, compared numerically so leading zeros
//     match).
// Over-blocking (sibling repos, numbers in dates) is accepted; under-blocking
// is not.
export function namesPR(text, m, aliases = []) {
  const t = String(text || '').toLowerCase();
  const want = Number(m.pr);
  if (!t || !Number.isFinite(want)) return false;
  const marker = /(?:^|[^a-z0-9])(?:pr\s*#?\s*|#)(\d+)(?![0-9])/g;
  let hit;
  while ((hit = marker.exec(t))) if (Number(hit[1]) === want) return true;
  const words = new Set(t.split(/[^a-z0-9]+/).filter(Boolean));
  const short = m.repo.split('/').pop();
  const esc = short.replace(/[.+?^${}()|[\]\\*-]/g, '\\$&');
  const repoNamed = (short && new RegExp(`(^|[^a-z0-9])${esc}([^a-z0-9]|$)`).test(t))
    || aliases.some((a) => a.repo === m.repo && words.has(a.word));
  if (!repoNamed) return false;
  return t.split(/[^a-z0-9]+/).map((tok) => tok.replace(/^pr(?=\d+$)/, '')).some((tok) => /^\d+$/.test(tok) && !/^[0-9a-f]{7,40}$/.test(tok) && Number(tok) === want);
}

// A strict merge go ref: "merge ...", "merge-batch ..." or a PR URL in a ref
// that says merge. A review or approval question is never a merge go.
function isMergeRef(text) {
  return /^merge(-batch)?\s/i.test(text) || (/\/pull\/\d+/i.test(text) && /(^|[^a-z])merge([^a-z]|$)/i.test(text) && !/(^|[^a-z])review([^a-z]|$)/i.test(text));
}

// When each row was answered: the `at` of its last "answered" event (a later
// relay does not move it), else its first `at`. Date.parse; NaN when unreadable.
function answeredTimes(rows) {
  const out = new Map();
  for (const r of rows) {
    if (!r || !r.id) continue;
    if (r.status === 'answered') out.set(r.id, Date.parse(r.at));
    else if (!out.has(r.id)) out.set(r.id, Date.parse(r.at));
  }
  return out;
}

// Latest wins. A hold is any answered or relayed non-go row whose ref or
// question names this PR (namesPR). A go counts only from a merge ref naming
// this repo, PR and exact head (sha prefixes of 7+ match), and only when it
// was answered after the newest hold. Rows are ordered by answered time
// (relays do not move it), then queue position; a hold with no readable time
// is the newest, a go with none the oldest. Returns 'go', 'hold', or ''.
export function verdict(rows, m, aliases = []) {
  const times = answeredTimes(rows);
  let hold = null;
  let go = null;
  const newer = (x, y) => !y || x.at > y.at || (x.at === y.at && x.i > y.i);
  fold(rows).forEach((r, i) => {
    if (!['answered', 'relayed'].includes(r.status)) return;
    const ref = String(r.ref || '').trim();
    const answer = String(r.answer || '');
    const raw = times.get(r.id);
    if (!isGo(answer)) {
      // A hold with no readable time is the newest row for good: only
      // dropping that row lifts it.
      const pos = { at: Number.isFinite(raw) ? raw : Infinity, i };
      if ((namesPR(ref, m, aliases) || namesPR(r.question, m, aliases)) && newer(pos, hold)) hold = pos;
      return;
    }
    if (!isMergeRef(ref)) return;
    const pos = { at: Number.isFinite(raw) ? raw : -Infinity, i };
    const exact = refTargets(ref).some((t) => t.repo === m.repo && Number(t.pr) === Number(m.pr) && t.sha && shaMatch(t.sha, m.sha));
    if (exact && newer(pos, go)) go = pos;
  });
  if (go && newer(go, hold)) return 'go';
  return hold ? 'hold' : '';
}

export function covered(rows, m) { return verdict(rows, m) === 'go'; }
export function held(rows, m) { return verdict(rows, m) === 'hold'; }

export function sessionCompany(root, sid) {
  if (!SAFE.test(sid || '')) return '';
  let text;
  try { text = fs.readFileSync(path.join(root, 'workspace', 'sessions', sid, 'meta.yaml'), 'utf8'); } catch { return ''; }
  const hit = /^company_slug:[ \t]*["']?([A-Za-z0-9_-]+)["']?[ \t]*$/m.exec(text);
  return hit ? hit[1] : '';
}

// The optional aliases map in the company's merge-standing-order.yaml
// ("aliases:" then indented "word: owner/repo" lines). Read whether or not
// the order is enabled, since aliases only widen what a hold names.
export function companyAliases(root, company) {
  if (!SAFE.test(company || '')) return [];
  let text;
  try { text = fs.readFileSync(path.join(root, 'companies', company, 'settings', 'merge-standing-order.yaml'), 'utf8'); } catch { return []; }
  const out = [];
  const lines = text.split('\n');
  for (let i = 0; i < lines.length; i++) {
    if (!/^aliases:[ \t]*$/.test(lines[i])) continue;
    for (let j = i + 1; j < lines.length && /^\s+\S/.test(lines[j]); j++) {
      const kv = /^\s+["']?([A-Za-z0-9_-]+)["']?:\s*["']?([A-Za-z0-9._-]+\/[A-Za-z0-9._-]+)["']?\s*(#.*)?$/.exec(lines[j]);
      if (kv) out.push({ word: kv[1].toLowerCase(), repo: kv[2].toLowerCase() });
    }
  }
  return out;
}

// Reads the small YAML file without a YAML library: enabled: true, and repos
// as an inline ["a/*", ...] list or a block list of "- a/*" lines.
export function standingOrder(root, company) {
  if (!SAFE.test(company || '')) return null;
  let text;
  try { text = fs.readFileSync(path.join(root, 'companies', company, 'settings', 'merge-standing-order.yaml'), 'utf8'); } catch { return null; }
  const en = text.split('\n').filter((l) => /^enabled:/.test(l));
  if (en.length !== 1 || !/^enabled:[ \t]*true[ \t]*$/.test(en[0])) return null;
  const repos = [];
  const lines = text.split('\n');
  const unq = (x) => x.trim().replace(/^["']|["']$/g, '');
  for (let i = 0; i < lines.length; i++) {
    const head = /^repos:[ \t]*(.*)$/.exec(lines[i]);
    if (!head) continue;
    const inline = /^\[(.*)\]/.exec(head[1].trim());
    if (inline) inline[1].split(',').forEach((x) => repos.push(unq(x)));
    else for (let j = i + 1; j < lines.length && /^\s+-\s*/.test(lines[j]); j++) repos.push(unq(lines[j].replace(/^\s+-\s*/, '').replace(/\s+#.*$/, '')));
  }
  const globs = repos.filter((g) => /^[A-Za-z0-9._*-]+\/[A-Za-z0-9._*-]+$/.test(g)).map((g) => g.toLowerCase());
  return globs.length ? { company, globs } : null;
}

export function globMatch(glob, repo) {
  const re = new RegExp(`^${glob.split('*').map((x) => x.replace(/[.+?^${}()|[\]\\]/g, '\\$&')).join('[^/]*')}$`);
  return re.test(repo);
}

// The clean review marker for this repo, PR and head, or the reason there is none.
export function reviewMarker(root, m, sid) {
  const dir = path.join(root, 'workspace', 'merge-reviews');
  const prefix = `${m.repo.replace('/', '__')}-${m.pr}-`;
  let names;
  try { names = fs.readdirSync(dir); } catch { names = []; }
  const name = names.find((n) => n.startsWith(prefix) && n.endsWith('.json') && shaMatch(n.slice(prefix.length, -5), m.sha));
  if (!name) return { why: `there is no review marker workspace/merge-reviews/${prefix}<head sha>.json for this head` };
  let mk;
  try { mk = JSON.parse(fs.readFileSync(path.join(dir, name), 'utf8')); } catch { return { why: `review marker ${name} is not valid JSON` }; }
  const sha = String(mk?.head_sha || '').toLowerCase();
  if (!/^[0-9a-f]{40}$/.test(sha) || !shaMatch(sha, m.sha) || String(mk.repo || '').toLowerCase() !== m.repo || String(mk.pr) !== m.pr) return { why: `review marker ${name} does not name this repo, PR and full head sha` };
  if (mk.verdict !== 'clean' || mk.critical !== 0) return { why: `review marker ${name} is not clean (verdict ${mk.verdict}, critical ${mk.critical})` };
  const reviewer = String(mk.reviewer_session || '');
  if (!SAFE.test(reviewer)) return { why: `review marker ${name} does not name the reviewer_session` };
  if (reviewer === sid) return { why: `review marker ${name} was written by this merging session; a different session must review` };
  if (mk.checks !== 'green') return { why: `review marker ${name} does not record green checks` };
  return { sha };
}

const PASS = new Set(['SUCCESS', 'NEUTRAL', 'SKIPPED']);
// One budget for every gh call in a hook run, well under the 10 s hook
// timeout: the shim allows when the hook times out, so the gate must refuse
// first. HQ_MERGE_GATE_BUDGET_MS lowers it (tests).
const BUDGET_MS = Math.min(7000, Number(process.env.HQ_MERGE_GATE_BUDGET_MS) || 7000);
const STARTED = Date.now();
// '' when GitHub shows the reviewed head with every check passed, else the reason.
export function checksGreen(m, sha) {
  const left = BUDGET_MS - (Date.now() - STARTED);
  if (left < 250) return 'the gate ran out of time to read the PR checks';
  let out;
  try {
    out = execFileSync(process.env.HQ_MERGE_GATE_GH || 'gh', ['pr', 'view', m.pr, '-R', m.repo, '--json', 'headRefOid,mergeStateStatus,statusCheckRollup'], { encoding: 'utf8', timeout: Math.min(5000, left), killSignal: 'SIGKILL', stdio: ['ignore', 'pipe', 'ignore'] });
  } catch { return 'the PR checks could not be read (gh failed or timed out)'; }
  let v;
  try { v = JSON.parse(out); } catch { return 'gh pr view returned no JSON'; }
  if (!v || typeof v !== 'object') return 'gh pr view returned no object';
  if (String(v.headRefOid || '').toLowerCase() !== sha) return `the PR head is ${v?.headRefOid || 'unknown'}, not the reviewed head`;
  if (v.mergeStateStatus !== 'CLEAN') return `GitHub merge state is ${v.mergeStateStatus || 'unknown'}, not CLEAN (a required check may be missing or pending)`;
  const roll = Array.isArray(v.statusCheckRollup) ? v.statusCheckRollup : [];
  if (!roll.length) return 'the PR has no checks on this head';
  if (roll.some((c) => !c || typeof c !== 'object')) return 'the check rollup has an unreadable entry';
  const bad = roll.find((c) => (c.__typename === 'StatusContext' || (c.state && !c.status)) ? c.state !== 'SUCCESS' : (c.status !== 'COMPLETED' || !PASS.has(c.conclusion)));
  return bad ? `check ${bad.name || bad.context || '?'} is not green` : '';
}

// null when no standing order covers the repo; '' when it covers this merge;
// otherwise the reason it does not.
export function standingCovers(root, sid, m) {
  const so = standingOrder(root, sessionCompany(root, sid));
  if (!so || !so.globs.some((g) => globMatch(g, m.repo))) return null;
  const mk = reviewMarker(root, m, sid);
  if (mk.why) return mk.why;
  return checksGreen(m, mk.sha);
}

// Returns '' to allow, or the reason to refuse.
export function check(root, sid, command) {
  const merges = findMerges(command);
  if (!merges.length) return '';
  const g = gatedLink(root, sid);
  if (!g) return '';
  const rows = readRows(g.queue);
  let aliases = [];
  try { aliases = companyAliases(root, sessionCompany(root, sid)); } catch { aliases = []; }
  for (const m of merges) {
    if (m.api) return `super-conductor merge gate (link ${g.link}): merge through gh pr merge with -R and --match-head-commit, not gh api, so the decision row can be checked.`;
    if (!m.repo) return `super-conductor merge gate (link ${g.link}): name the repo with -R <owner/repo> (or merge by PR URL).`;
    if (!m.pr) return `super-conductor merge gate (link ${g.link}): name the PR by number or URL.`;
    if (!/^[0-9a-f]{7,40}$/.test(m.sha)) return `super-conductor merge gate (link ${g.link}): add --match-head-commit <head sha>; a merge is approved for one head.`;
    const v = verdict(rows, m, aliases);
    if (v === 'hold') return `super-conductor merge gate (link ${g.link}): the latest answered row for "merge ${m.repo} ${m.pr} ${m.sha}" is a hold.`;
    if (v === 'go') continue;
    let so;
    try { so = standingCovers(root, sid, m); } catch { so = 'the standing order check failed'; }
    if (so !== null && merges.length > 1) return `super-conductor merge gate (link ${g.link}): under the standing merge order, run one merge per command.`;
    if (so === '') continue;
    if (so) return `super-conductor merge gate (link ${g.link}): the standing merge order covers ${m.repo}, but ${so}. Fix that, or queue a go row "merge ${m.repo} ${m.pr} <full head sha>".`;
    return `super-conductor merge gate (link ${g.link}): no answered owner go for "merge ${m.repo} ${m.pr} ${m.sha}". Queue it with super-conductor-decisions.mjs add --ref "merge ${m.repo} ${m.pr} <full head sha>" and wait for the desk's answer (or a standing rule set with --irreversible).`;
  }
  return '';
}

function main() {
  const [cmd, ...rest] = process.argv.slice(2);
  if (cmd === 'check') {
    const o = {};
    for (let i = 0; i < rest.length; i += 2) o[rest[i].replace(/^--/, '')] = rest[i + 1];
    if (!o.root || o.command === undefined) { process.stderr.write('usage: check --root <hq> --session <id> --command <text>\n'); process.exit(2); }
    const why = check(o.root, o.session || '', o.command);
    if (why) { process.stdout.write(`${why}\n`); process.exit(3); }
    return;
  }
  if (cmd === 'hook') {
    let input;
    try { input = JSON.parse(fs.readFileSync(0, 'utf8')); } catch { return; }
    if (!input || input.tool_name !== 'Bash' || typeof input.tool_input?.command !== 'string') return;
    const root = rest[0] || process.env.CLAUDE_PROJECT_DIR || process.cwd();
    let why;
    try { why = check(root, String(input.session_id || ''), input.tool_input.command); } catch { why = 'super-conductor merge gate: the gate failed; refusing.'; }
    if (why) process.stdout.write(`${JSON.stringify({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: why } })}\n`);
    return;
  }
  process.stderr.write('usage: check|hook\n');
  process.exit(2);
}

if (isMain(import.meta.url)) main();
