// hq-core: public
// Accepted company jobs. Node >=22.13 (built-in SQLite); no npm dependencies.
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import crypto from 'node:crypto';
import { spawn, spawnSync } from 'node:child_process';
import { DatabaseSync } from 'node:sqlite';
import { pathToFileURL } from 'node:url';
import { createRequire } from 'node:module';
import { StringDecoder } from 'node:string_decoder';

const digest = value => crypto.createHash('sha256').update(value).digest('hex');
const iso = ms => new Date(ms).toISOString();
const safe = (s, pattern = /^[A-Za-z0-9_-]+$/) => typeof s === 'string' && pattern.test(s);
const canonical = value => Array.isArray(value) ? `[${value.map(canonical).join(',')}]` :
  value && typeof value === 'object' ? `{${Object.entries(value).filter(([,v]) => v !== undefined).sort(([a],[b]) => a.localeCompare(b)).map(([k,v]) => `${JSON.stringify(k)}:${canonical(v)}`).join(',')}}` : JSON.stringify(value);
export const contentDigest = j => digest(canonical({prompt:j.prompt, script:j.script, context:j.context, schedule:j.schedule}));
export class Refusal extends Error { constructor(code) { super(code); this.code = code; } }
function requireThat(condition, code) { if (!condition) throw new Refusal(code); }
const ADDITIONAL_OUTPOST_ID = /^opc_[0-9A-HJKMNP-TV-Z]{26}$/;
export function validateConfig(c) {
  requireThat(safe(c.companyUid, /^cmp_[A-Za-z0-9]+$/) && safe(c.companySlug) && safe(c.machineUid, /^out_[A-Za-z0-9]+$/), 'invalid_company_binding');
  requireThat((c.outpostId === `outpost_${c.companyUid}` || (typeof c.outpostId === 'string' && ADDITIONAL_OUTPOST_ID.test(c.outpostId))) && safe(c.instanceId) && safe(c.attemptId), 'invalid_host_binding');
  for (const key of ['hqRoot', 'stateDir', 'unitDir', 'machineCredsFile', 'cloudModule']) requireThat(typeof c[key] === 'string' && path.isAbsolute(c[key]) && !/[\r\n]/.test(c[key]), `invalid_${key}`);
  requireThat(new URL(c.apiUrl).protocol === 'https:', 'https_required');
  requireThat(['claude','codex','grok'].includes(c.provider), 'invalid_provider');
  requireThat(c.providerSecret === undefined || ({claude:'ANTHROPIC_API_KEY',codex:'CODEX_API_KEY',grok:'XAI_API_KEY'})[c.provider] === c.providerSecret, 'invalid_provider_secret');
  return c;
}
export function machineEnvironment(c) {
  // Runner only. Do not inherit human tokens, AWS credentials, provider overrides or NODE_OPTIONS.
  return { PATH: '/usr/local/bin:/usr/bin:/bin', HOME: c.runnerHome ?? os.homedir(), LANG:'C.UTF-8',
    HQ_ROOT:c.hqRoot, HQ_AGENT_WORKDIR:c.hqRoot, HQ_MACHINE_AUTH_REQUIRED:'1', HQ_REQUIRE_MACHINE_IDENTITY:'1',
    HQ_COMPANY_UID:c.companyUid, HQ_COMPANY_OUTPOST_ID:c.outpostId, HQ_COMPANY_OUTPOST_ATTEMPT:c.attemptId,
    HQ_MACHINE_CREDS_FILE:c.machineCredsFile, HQ_MACHINE_TOKEN_STATE_DIR:'/run/hq-company-jobs/tokens' };
}
// The job process gets allowlisted secret values and nothing that locates credentials or the ledger.
export function jobEnvironment(c, secrets = {}) {
  const env = { PATH: '/usr/local/bin:/usr/bin:/bin', HOME: c.jobHome ?? '/var/lib/hq-company-jobs', LANG:'C.UTF-8',
    HQ_ROOT:c.hqRoot, HQ_AGENT_WORKDIR:c.hqRoot,
    HQ_COMPANY_UID:c.companyUid, HQ_COMPANY_OUTPOST_ID:c.outpostId, HQ_COMPANY_OUTPOST_ATTEMPT:c.attemptId };
  for (const [name, value] of Object.entries(secrets)) env[name] = value;
  return env;
}
// HQ sign-in inside the job. The job never sees the machine credentials: the
// runner mints the Outpost's tokens and hands the job a delegated session file
// (tokens and identity bindings only) that the hq CLI accepts through
// HQ_MACHINE_SESSION_FILE. The runner rewrites the file while the job runs so a
// four-hour job outlives the one-hour tokens. Every path component the runner
// writes through is root-owned: the file lives under the session runtime root
// (default /run/hq-company-jobs-sessions, root 0711) in a per-run directory
// (root:<job group> 0710) as a root:<job group> 0640 file, so the job account
// can read it but can neither replace the directory with a symlink between
// refreshes nor write the file. The per-run directory is removed with the run.
export const MACHINE_SESSION_REFRESH_MS = 600000;
export const MACHINE_SESSION_MIN_VALIDITY_SECONDS = 1500;
export const MACHINE_SESSION_FILE = 'machine-session.json';
export const MACHINE_SESSION_TOKEN_STATE = '.hq/machine-tokens';
export function sessionRuntimeDirectory(c = {}) {
  const dir = c.sessionRuntimeDir || '/run/hq-company-jobs-sessions';
  requireThat(typeof dir === 'string' && path.isAbsolute(dir) && !/[\r\n]/.test(dir), 'invalid_session_runtime');
  if (typeof c.stateDir === 'string' && path.resolve(dir) === path.resolve(c.stateDir)) throw new Refusal('session_runtime_persistent');
  return dir;
}
export function machineSessionEnvironment(sessionDir, runHome) {
  requireThat(typeof sessionDir === 'string' && path.isAbsolute(sessionDir) && typeof runHome === 'string' && path.isAbsolute(runHome), 'invalid_run_home');
  return { HQ_MACHINE_SESSION_FILE: path.join(sessionDir, MACHINE_SESSION_FILE), HQ_MACHINE_TOKEN_STATE_DIR: path.join(runHome, MACHINE_SESSION_TOKEN_STATE),
    HQ_MACHINE_AUTH_REQUIRED: '1', HQ_REQUIRE_MACHINE_IDENTITY: '1' };
}
// Root-owned chain, no symlinks, group-traversable only. Created once per runner process.
export function prepareSessionRoot(dir) {
  let current = path.parse(dir).root;
  for (const part of dir.slice(current.length).split(path.sep).filter(Boolean)) {
    current = path.join(current, part);
    const stat = lstatOrNull(current);
    if (stat?.isSymbolicLink()) throw new Refusal('session_runtime_symlink');
  }
  fs.mkdirSync(dir, {recursive: true, mode: 0o711});
  const stat = fs.lstatSync(dir);
  requireThat(stat.isDirectory() && stat.uid === process.getuid() && (stat.mode & 0o022) === 0, 'unsafe_session_runtime');
  ownNoFollow(dir, 0o711, null);
  return dir;
}
export function prepareSessionDir(root, runId, account) {
  requireThat(safe(runId), 'invalid_run_home');
  const dir = path.join(root, runId);
  if (lstatOrNull(dir)) throw new Refusal('session_dir_exists');
  fs.mkdirSync(dir, {mode: 0o710});
  ownNoFollow(dir, 0o710, process.getuid() === 0 && account ? {uid: process.getuid(), gid: account.gid} : null);
  return dir;
}
export function removeSessionDir(root, dir) {
  const target = path.resolve(dir);
  if (target !== path.join(path.resolve(root), path.basename(target))) throw new Refusal('invalid_session_dir');
  const stat = lstatOrNull(target);
  if (!stat) return;
  // A link planted in the root-owned directory is removed as a link; its target is never entered.
  if (stat.isSymbolicLink() || !stat.isDirectory()) { fs.unlinkSync(target); return; }
  fs.rmSync(target, {recursive: true, force: true});
}
export function sweepStaleSessionDirs(root, unitAlive = runnerUnitAlive) {
  const stat = lstatOrNull(root);
  if (!stat) return [];
  if (stat.isSymbolicLink() || !stat.isDirectory()) throw new Refusal('session_runtime_symlink');
  const removed = [];
  for (const name of fs.readdirSync(root)) {
    if (!safe(name)) continue;
    const child = lstatOrNull(path.join(root, name));
    if (!child || child.isSymbolicLink() || !child.isDirectory()) continue;
    let live;
    try { live = unitAlive(`hq-company-job-run-${name}.service`) !== false || unitAlive(`hq-company-job-run-${name}-pre.service`) !== false; }
    catch { live = true; }
    if (live) continue;
    removeSessionDir(root, path.join(root, name));
    removed.push(name);
  }
  return removed;
}
// Only named fields are copied: an identity object that carries the machine secret never reaches the file.
export function machineSessionDocument(identity, tokens, now = Date.now()) {
  requireThat(identity?.entityType === 'company-outpost' && safe(identity.entityUid, /^out_[A-Za-z0-9]+$/), 'machine_session_identity');
  for (const key of ['username', 'clientId', 'region']) requireThat(typeof identity[key] === 'string' && identity[key].length > 0 && !/[\0\r\n]/.test(identity[key]), 'machine_session_identity');
  for (const key of ['idToken', 'accessToken']) requireThat(typeof tokens?.[key] === 'string' && tokens[key].length > 0 && !/[\s]/.test(tokens[key]), 'machine_session_tokens');
  const expiresAt = typeof tokens.expiresAt === 'number' ? tokens.expiresAt : Date.parse(tokens.expiresAt);
  requireThat(Number.isFinite(expiresAt), 'machine_session_tokens');
  return { version: 1, entityType: 'company-outpost', entityUid: identity.entityUid, username: identity.username, clientId: identity.clientId, region: identity.region,
    idToken: tokens.idToken, accessToken: tokens.accessToken, expiresAt, issuedAt: now };
}
export function writeMachineSessionFile(sessionDir, document, account) {
  const stat = lstatOrNull(sessionDir);
  if (!stat || stat.isSymbolicLink() || !stat.isDirectory() || stat.uid !== process.getuid()) throw new Refusal('session_runtime_symlink');
  const file = path.join(sessionDir, MACHINE_SESSION_FILE);
  const temp = `${file}.${crypto.randomUUID()}.tmp`;
  const fd = fs.openSync(temp, fs.constants.O_CREAT | fs.constants.O_EXCL | fs.constants.O_WRONLY | fs.constants.O_NOFOLLOW, 0o640);
  try {
    fs.writeFileSync(fd, JSON.stringify(document) + '\n');
    if (process.getuid() === 0 && account) fs.fchownSync(fd, process.getuid(), account.gid);
    // The runner units run under UMask=0077; the job group must still read the file.
    fs.fchmodSync(fd, 0o640);
  } finally { fs.closeSync(fd); }
  fs.renameSync(temp, file);
  return file;
}
// Appended to every company job prompt. hq-agent-session parses this envelope
// for channel "job" whatever the provider (session-reply-contract.sh).
export const JOB_OUTCOME_INSTRUCTION = [
  'Scheduled job outcome (required): end your final answer with exactly one JSON object on its own line:',
  '{"action":"reply","text":"<what you did>","outcome":"complete"} when every requested step ran and its effect happened;',
  '{"action":"reply","text":"<what happened>","outcome":"blocked","reason":"<short reason>"} when a step could not run (missing file, login, secret, tool or permission);',
  '{"action":"reply","text":"<what happened>","outcome":"needs_input","reason":"<short reason>"} when you need a person to decide or supply something.',
  'Report "complete" only for work that actually ran. A run without "complete" is recorded as failed.',
].join('\n');
export const JOB_REASON_MAX = 500;
function boundReason(text, secrets = []) {
  if (typeof text !== 'string') return '';
  let out = text;
  for (const value of secrets) if (typeof value === 'string' && value.length >= 4) out = out.split(value).join('[REDACTED]');
  out = out.replace(/[\u0000-\u0008\u000b-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim();
  return out.length > JOB_REASON_MAX ? out.slice(0, JOB_REASON_MAX - 1) + '…' : out;
}
// Decide a run's outcome from the hq-agent-session response of a process that
// exited 0. Only an explicit outcome "complete" is success.
export function classifySessionResponse(response, secrets = []) {
  if (!response || typeof response !== 'object' || response.disposition !== 'reply') {
    return {outcome:'failed', errorCode:'session_not_successful', reason:boundReason(typeof response?.text === 'string' ? response.text : '', secrets)};
  }
  const outcome = response.outcome;
  if (outcome === 'complete') return {outcome:'succeeded'};
  const why = typeof response.outcomeReason === 'string' && response.outcomeReason.trim() ? response.outcomeReason : response.text;
  if (outcome === 'blocked' || outcome === 'failed') return {outcome:'failed', errorCode:'session_blocked', reason:boundReason(why, secrets)};
  if (outcome === 'needs_input') return {outcome:'failed', errorCode:'session_needs_input', reason:boundReason(why, secrets)};
  return {outcome:'failed', errorCode:'session_outcome_missing', reason:boundReason(response.text, secrets)};
}
// Process output can carry credentials the runner never granted. Token-like runs are cut too.
// A run of 32+ token characters that contains "/" is either a file path or a standard base64
// token. Base64 never has "-", "_" or an inner ".", which almost every path has. A slash run
// without them is a token, removed whole, when it has "+" or "=", or when a piece between
// slashes of 16+ characters mixes upper case, lower case and digits. Every other run is read
// as text or a path, and only its 32+ character pieces are cut (so each JWT part goes too).
const TOKEN_RUN = /[A-Za-z0-9+/_=.-]{32,}/g;
const TOKEN_PIECE = /[A-Za-z0-9+_=-]{32,}/g;
const BASE64_STRETCH = /[A-Za-z0-9+/=]{32,}/g;
const mixedPiece = piece => piece.length >= 16 && /[A-Z]/.test(piece) && /[a-z]/.test(piece) && /[0-9]/.test(piece);
// Base64 signals, judged per piece between slashes: "=" only as end padding on a 12+ piece after the
// first (padding ends a token; a first piece such as "--configuration=" is a flag before a path),
// "+" only in a 12+ piece that mixes upper and lower case (paths such as c++ or socket+ops are lower case).
const base64Signal = text => text.split('/').some((piece, index) => (index > 0 && /^[A-Za-z0-9+]{12,}={1,2}$/.test(piece))
  || (piece.includes('+') && piece.length >= 12 && /[A-Z]/.test(piece) && /[a-z]/.test(piece)));
function base64Run(run) {
  const core = run.replace(/\.+$/, '');
  return core.includes('/') && !/[-_.]/.test(core) && (base64Signal(core) || core.split('/').some(mixedPiece));
}
// A KEY= prefix (AWS_SECRET_ACCESS_KEY=, --api_token=) is judged apart from its value: the key stays, a base64 value goes.
const KEY_PREFIX = /^([A-Za-z0-9_.-]*[A-Za-z0-9_]=)(.+)$/;
function scrubTokens(text) {
  return text.replace(TOKEN_RUN, run => {
    if (base64Run(run)) return '[REDACTED]';
    const keyed = KEY_PREFIX.exec(run);
    if (keyed && base64Run(keyed[2])) return keyed[1] + '[REDACTED]';
    // Inside a path-like run, a 32+ stretch without "-", "_" or "." that has "/" and a base64 signal is a joined token (api-key-<t>, <t>.json).
    return run.replace(BASE64_STRETCH, part => part.includes('/') && base64Signal(part) ? '[REDACTED]' : part).replace(TOKEN_PIECE, '[REDACTED]');
  });
}
function lastLine(text) {
  const lines = typeof text === 'string' ? text.split(/\r?\n/).map(line => line.trim()).filter(Boolean) : [];
  return lines.at(-1) ?? '';
}
// hq-agent-session puts a provider limit line it found at the end of stderr first, then the
// start of stderr without that line. When the run is not usage-limited, join them back in
// stderr order so the reason reads as it did before: prefix, start of stderr, limit line.
function sessionFailureDetail(text) {
  const m = /^(hq-agent-session: provider failed \(exit \d+\): )(.*)$/s.exec(text.trim());
  if (!m || !m[2].includes('\n')) return lastLine(text);
  const [first, ...rest] = m[2].split(/\r?\n/).map(line => line.trim()).filter(Boolean);
  return m[1] + [...rest, first].join(' ');
}
export function processFailureReason(label, result, budgetSeconds, secrets = []) {
  if (result?.code === 124) return `${label} exceeded its ${budgetSeconds}s time limit.`;
  let detail = '';
  try { const reply = JSON.parse(result?.text ?? ''); if (typeof reply?.text === 'string') detail = sessionFailureDetail(reply.text); } catch { /* not a session reply */ }
  if (!detail) detail = lastLine(result?.stderr) || lastLine(result?.text);
  const head = `${label} exited with status ${result?.code}`;
  if (!detail) return `${head}.`;
  for (const value of secrets) if (typeof value === 'string' && value.length >= 4) detail = detail.split(value).join('[REDACTED]');
  return boundReason(`${head}: ${scrubTokens(detail)}`, secrets);
}
// Provider usage and spend limits. hq-agent-session reports a failed provider as
// "hq-agent-session: provider failed (exit N): <detail>", where detail is the provider's
// limit line (found at the end of stderr, or as claude's one stdout error line) or its
// stderr. Only that detail is read. Each of its last three lines is matched on its own,
// and a line counts only when the whole line is one of the provider CLIs' own refusal
// sentences below, with nothing before it but "Error:" / "ERROR:" and nothing after it
// but a reset time. A quoted copy, a mid-line copy or another service's limit line
// ("You've hit your Mailchimp contact limit", "daily limit exceeded: ... API quota")
// stays session_failed.
const PROVIDER_FAILURE = /^hq-agent-session: provider failed \(exit \d+\): (.+)$/s;
const APOS = "['’]";
// "12am", "Monday 9am", "Nov 24th, 2026 3:15 PM", optionally "(UTC)" / "(Asia/Dhaka)".
const TIME = "[0-9A-Za-z:,. ]{1,40}?(?: \\((?:[A-Z]{2,5}|UTC[+-]\\d{1,2}|[A-Za-z]+(?:/[A-Za-z_+-]+)+)\\))?";
const CLAUDE_RESET = `(?:\\s*[·∙|]\\s*resets? (?:at |on )?${TIME})?`;
const END = "[.!]?\\s*$";
const CODEX_MORE = "(?: (?:Switch to another model now,|To get more access now, send a request to your admin|Upgrade to Plus to continue using Codex \\(\\[link\\]\\),|Upgrade to Pro \\(\\[link\\]\\), visit \\[link\\] to purchase more credits|Visit \\[link\\] to purchase more credits))?";
// "... or try again at 3:15 PM.", "Try again in 2 days.", or with no time "Try again later."
const CODEX_RETRY = `(?: (?:or )?[Tt]ry again (?:(?:at|in) ${TIME}|later))?`;
const LIMIT_SENTENCES = [
  // Claude Code
  `You${APOS}ve hit your (?:(?:session|weekly|5-hour|usage|monthly spend|spend) )?limit${CLAUDE_RESET}${END}`,
  `Claude (?:AI )?usage limit reached(?:\\|\\d{9,11}|\\. Your limit will reset at ${TIME}|${CLAUDE_RESET})${END}`,
  `(?:[Uu]sage|[Ss]ession|[Ww]eekly|5-hour) limit reached${CLAUDE_RESET}${END}`,
  `Spending cap reached${CLAUDE_RESET}${END}`,
  `You${APOS}re out of (?:extra |included )?usage${CLAUDE_RESET}${END}`,
  // Codex CLI
  `You${APOS}ve hit your usage limit(?: for [\\w.-]+)?\\.${CODEX_MORE}${CODEX_RETRY}${END}`,
  `(?:Usage limit reached\\. )?You${APOS}ve reached your usage limit\\.(?: Increase your limits to continue using codex\\.)?${END}`,
];
// Codex reports a limit hit while compacting behind "Error running remote compact task: ".
const LIMIT_LINE = new RegExp(`^(?:(?:API )?Error: |ERROR: )?(?:Error running remote compact task: )?(?:${LIMIT_SENTENCES.join('|')})`);
const LIMIT_LINE_MAX = 240;
const SPEND_LIMIT = /\bspend limit\b|^(?:(?:API )?Error: |ERROR: )?Spending cap reached\b/;
const LIMIT_RESET = new RegExp(`(?:\\bresets?(?: at| on)?|\\breset at|\\b[Tt]ry again (?:at|in)) (${TIME})(?:\\s*[·∙|]|${END})`);
// The older Claude CLI wrote "Claude AI usage limit reached|<epoch seconds>".
const LIMIT_RESET_EPOCH = /usage limit reached\|(\d{9,11})\s*$/;
// Same shape as hq-agent-session's scrub: each URL becomes [link].
const withLinks = text => text.replace(/\b[a-z][a-z0-9+.-]*:\/\/[^\s\]|()<>"]*/gi, '[link]');
function limitLine(raw) {
  const line = withLinks(raw.replace(/\r/g, '')).trim();
  if (!line || line.length > LIMIT_LINE_MAX || !LIMIT_LINE.test(line)) return null;
  if (SPEND_LIMIT.test(line)) return {kind:'spend', line};
  let resetsAt;
  const epoch = LIMIT_RESET_EPOCH.exec(line);
  if (epoch) resetsAt = new Date(Number(epoch[1]) * 1000).toISOString();
  else resetsAt = LIMIT_RESET.exec(line)?.[1]?.trim().slice(0, 60) || undefined;
  return {kind:'usage', line, ...(resetsAt ? {resetsAt} : {})};
}
// The provider's usage or spend limit refusal, or null. A spend limit never carries a reset:
// it lifts when someone raises it, not at a window's reset.
export function usageLimitRefusal(sessionText) {
  const failure = typeof sessionText === 'string' ? PROVIDER_FAILURE.exec(sessionText.trim()) : null;
  if (!failure) return null;
  // One line: stderr or claude's stdout error line. Two lines: hq-agent-session's cleaned
  // limit line, then the start of stderr. Only the limit line is matched; a provider-looking
  // sentence at the start of stderr is not the provider's last word.
  const [first] = failure[1].split('\n').filter(line => line.trim());
  return first ? limitLine(first) : null;
}
const PROVIDER_NAMES = {claude:'Claude', codex:'Codex', grok:'Grok'};
export function usageLimitReason(refusal, provider, secrets = []) {
  const who = PROVIDER_NAMES[provider] ?? 'Provider';
  const said = scrubTokens(refusal.line).replace(/[.!\s]+$/, '');
  if (refusal.kind === 'spend') {
    return boundReason(`${who} spend limit reached: ${said}. Raise the spend limit for the Outpost's ${who} account, then run the job again. Waiting does not clear a spend limit.`, secrets);
  }
  const when = refusal.resetsAt ? `The limit resets ${refusal.resetsAt}` : 'The limit resets at a time the provider did not give';
  return boundReason(`${who} usage limit reached: ${said}. ${when}; the job runs again at its next scheduled time after the reset. To run sooner, add usage to the Outpost's ${who} account.`, secrets);
}
// The secret broker's answer, by class: a 403 is a denial; any other status, a token
// failure or a network error is the broker being unavailable. No error message is kept.
export function secretFailure(name, error) {
  const status = Number.isInteger(error?.status) ? error.status : null;
  let refusal, why;
  if (status === 403) { refusal = new Refusal('secret_denied'); why = 'the secret broker denied access (HTTP 403)'; }
  else if (status !== null) { refusal = new Refusal('secret_unavailable'); why = `the secret broker returned HTTP ${status}${typeof error.apiCode === 'string' && /^[a-z0-9_]{1,64}$/.test(error.apiCode) ? ` (${error.apiCode})` : ''}`; }
  else {
    refusal = new Refusal('secret_unavailable');
    const cause = typeof error?.cause?.code === 'string' && /^[A-Z0-9_]{1,40}$/.test(error.cause.code) ? ` ${error.cause.code}` : '';
    const kind = error instanceof Refusal && /^[a-z0-9_]{1,64}$/.test(error.code) ? error.code
      : typeof error?.name === 'string' && /^[A-Za-z]{1,40}$/.test(error.name) ? `${error.name}${cause}` : 'unknown_error';
    why = `the secret broker could not be reached (${kind})`;
  }
  refusal.reason = `Secret ${name} was not released: ${why}.`;
  return refusal;
}
// The hq-hook engine for a job run.
//
// HQ's Claude hooks run "$HOME/.hq/bin/hq-hook/stable/hq-hook" and refuse the
// tool call when it is missing. A run's HOME is a new, empty folder (see
// prepareRunHome), and `hq reindex`, the only command that links the engine,
// never runs for it. So the runner hands each run a pointer to the one engine
// the box already has: the package the root-installed hq-cli ships. The engine
// binary stays owned by root: the job account runs it and cannot change it.
// The pointer lives in the run's HOME, which is the job account's own, as it
// is in any HQ install; it is not a barrier against the account itself.
export const HOOK_ENGINE_STABLE = '.hq/bin/hq-hook/stable';
const HOOK_ENGINE_VERSION = /^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$/;
function hookEngineRefusal(why) {
  const error = new Refusal('hook_engine_missing');
  error.reason = `The job was not started: ${why}. HQ's guard hooks need the hq-hook engine and refuse every tool call without it. Refresh this Outpost (hq outposts refresh-config, which also brings its hq-cli to the pinned version), then run the job again.`;
  return error;
}
// True when this HQ root's Claude hooks call the engine. A root with no Claude
// settings has no such hooks. Settings that exist and cannot be read are not
// proof either way, so the run is refused.
export function hookEngineRequired(hqRoot) {
  let text;
  try { text = fs.readFileSync(path.join(hqRoot, '.claude', 'settings.json'), 'utf8'); }
  catch (error) {
    if (error.code === 'ENOENT' || error.code === 'ENOTDIR') return false;
    throw hookEngineRefusal(`the Claude settings of this HQ root could not be read (${safe(error.code) ? error.code : 'error'})`);
  }
  return text.includes(HOOK_ENGINE_STABLE);
}
// Finds the engine the installed hq-cli ships, the way hq-cli finds it: Node's
// own lookup of the platform package, here from the hq-cloud module the config
// names (hq-cloud is installed inside hq-cli, next to the engine package).
// Refuses an engine the job account could have written or cannot run.
export function resolveHookEngine(c, {platform = process.platform, arch = process.arch, uid = process.getuid()} = {}) {
  requireThat(safe(platform) && safe(arch), 'invalid_platform');
  const name = `@indigoai-us/hq-hook-${platform}-${arch}`;
  if (!(typeof c.cloudModule === 'string' && path.isAbsolute(c.cloudModule))) throw hookEngineRefusal('the runner config does not say where hq-cli is installed');
  let manifest;
  try { manifest = fs.realpathSync(createRequire(c.cloudModule).resolve(`${name}/package.json`)); }
  catch { throw hookEngineRefusal(`the hq-cli installed on this Outpost has no ${name} package`); }
  let version = null;
  try { version = JSON.parse(fs.readFileSync(manifest, 'utf8')).version; } catch { /* refused below */ }
  if (!safe(version, HOOK_ENGINE_VERSION)) throw hookEngineRefusal(`the ${name} package has no readable version`);
  const dir = path.dirname(manifest), binary = path.join(dir, 'bin', 'hq-hook');
  for (const target of [dir, path.join(dir, 'bin'), binary]) {
    let stat = null;
    try { stat = fs.lstatSync(target); } catch { /* refused below */ }
    const kind = target === binary ? stat?.isFile() : stat?.isDirectory();
    if (!stat || stat.isSymbolicLink() || !kind) throw hookEngineRefusal(`the ${name} package has no bin/hq-hook`);
    // Installed by root (or, off a real box, by whoever runs the runner) and writable by no one else.
    if ((stat.uid !== 0 && stat.uid !== uid) || (stat.mode & 0o022) !== 0) throw hookEngineRefusal(`the ${name} package is not a root-owned install that only root can change`);
    if ((stat.mode & 0o005) !== 0o005) throw hookEngineRefusal(`the ${name} package cannot be read and run by the job account`);
  }
  // Every folder above the package, up to the filesystem root: none that another
  // account could use to swap the package for its own (a sticky folder such as
  // /tmp is safe, only an entry's owner can rename it there), and, on a real
  // box, none the job account cannot pass through.
  for (let above = path.dirname(dir); ; above = path.dirname(above)) {
    let stat = null;
    try { stat = fs.lstatSync(above); } catch { /* refused below */ }
    if (!stat || !stat.isDirectory()) throw hookEngineRefusal(`a folder above the ${name} package could not be checked`);
    if ((stat.uid !== 0 && stat.uid !== uid) || ((stat.mode & 0o022) !== 0 && (stat.mode & 0o1000) === 0)) throw hookEngineRefusal(`the ${name} package sits in a folder that an account other than root can change`);
    if (uid === 0 && (stat.mode & 0o001) === 0) throw hookEngineRefusal(`the ${name} package sits in a folder the job account cannot enter`);
    if (above === path.dirname(above)) break;
  }
  return {name, version, binary};
}
// Lays the engine out in a run home as `hq reindex` lays it out in a user's
// home: <version>/hq-hook and a `stable` link to <version>. Here hq-hook is a
// link to the box's one engine, never a copy. Called while the run home is
// still root's and nobody else can write in it.
function linkHookEngine(runHome, engine, owner) {
  let current = runHome;
  for (const part of ['.hq', 'bin', 'hq-hook', engine.version]) {
    current = path.join(current, part);
    fs.mkdirSync(current, {mode: 0o700});
    ownNoFollow(current, 0o700, owner);
  }
  const link = path.join(current, 'hq-hook'), stable = path.join(path.dirname(current), 'stable');
  fs.symlinkSync(engine.binary, link);
  fs.symlinkSync(engine.version, stable);
  if (owner) for (const made of [link, stable]) fs.lchownSync(made, owner.uid, owner.gid);
}
export function resolveJobAccount(c = {}) {
  const user = c.jobUser ?? 'hq-jobs';
  if (Number.isInteger(c.jobUid)) {
    requireThat(c.jobUid > 0, 'job_account_required');
    return {uid:c.jobUid, gid:Number.isInteger(c.jobGid) ? c.jobGid : c.jobUid, user};
  }
  const id = spawnSync('/usr/bin/id', ['-u', user], {encoding:'utf8', timeout:1000});
  if (id.status !== 0) return null;
  const uid = Number(id.stdout.trim());
  const group = spawnSync('/usr/bin/id', ['-g', user], {encoding:'utf8', timeout:1000});
  const gid = group.status === 0 ? Number(group.stdout.trim()) : uid;
  requireThat(Number.isInteger(uid) && uid > 0 && Number.isInteger(gid) && gid >= 0, 'job_account_required');
  return {uid, gid, user};
}
// Each company API call refreshes the machine token, then makes one HTTP request.
export const MACHINE_TOKEN_BUDGET_MS = 15000;
export const COMPANY_API_BUDGET_MS = 15000;
const CALL_BUDGET_MS = MACHINE_TOKEN_BUDGET_MS + COMPANY_API_BUDGET_MS;
// Above the 14400s job cap plus per-call token and HTTP budgets. Env-tunable.
export function runLockTtlMs(c = {}, env = process.env) {
  if (Number.isInteger(c.lockTtlMs) && c.lockTtlMs > 0) return c.lockTtlMs;
  const configured = Number(env.HQ_COMPANY_JOBS_LOCK_TTL_SECONDS);
  if (Number.isInteger(configured) && configured > 0) return configured * 1000;
  return 21600 * 1000;
}
export function serviceTimeoutSeconds(timeoutSeconds, secretCount = 0) {
  const secrets = Number.isInteger(secretCount) && secretCount > 0 ? secretCount : 0;
  const callSeconds = CALL_BUDGET_MS / 1000;
  // Lock wait has its own copy of the job timeout so waiting does not shrink RuntimeMaxSec.
  // Then reconcile, the delivery call, one call per secret, 30s to write the receipt, and the freshness report call.
  return timeoutSeconds + timeoutSeconds + (3 + secrets) * callSeconds + 30;
}
export function processStatus(action, result) {
  if (action === 'reconcile' && Number(result?.errors) > 0) return 1;
  if (['failed', 'blocked', 'timeout', 'uncertain'].includes(result?.outcome)) return 1;
  return 0;
}
function withDeadline(promise, budgetMs, code) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Refusal(code)), budgetMs);
    Promise.resolve(promise).then(value => { clearTimeout(timer); resolve(value); }, error => { clearTimeout(timer); reject(error); });
  });
}
export function refreshMachineTokens(cloud, creds, budgetMs = MACHINE_TOKEN_BUDGET_MS) {
  return withDeadline(cloud.getValidMachineTokens({region:creds.region, clientId:creds.clientId, userPoolDomain:''}), budgetMs, 'machine_token_timeout');
}
// runuser lives in /usr/sbin on Amazon Linux 2023, outside the service PATH.
// Spawn it by absolute path, resolved from a fixed list.
export const RUNUSER_CANDIDATES = ['/usr/sbin/runuser', '/sbin/runuser', '/usr/bin/runuser'];
export function runuserPath({exists = fs.existsSync} = {}) {
  const found = RUNUSER_CANDIDATES.find(candidate => exists(candidate));
  if (!found) throw new Refusal('runuser_missing');
  return found;
}

export async function apiClient(c) {
  Object.assign(process.env, machineEnvironment(c));
  const cloud = await import(pathToFileURL(c.cloudModule).href);
  const creds = cloud.loadMachineCreds();
  requireThat(creds?.entityType === 'company-outpost' && creds.entityUid === c.machineUid, 'company_machine_required');
  const api = async (operation, body = {}) => {
    const tokens = await refreshMachineTokens(cloud, creds);
    const response = await fetch(`${c.apiUrl.replace(/\/$/,'')}/outpost/company/${operation}`, {
      method:'POST', redirect:'error', signal:AbortSignal.timeout(15000),
      headers:{authorization:`Bearer ${tokens.idToken}`, 'content-type':'application/json'},
      body:JSON.stringify({...body, companyUid:c.companyUid}),
    });
    if (!response.ok) {
      const error = new Refusal(`company_api_${response.status}`); error.status = response.status;
      // Keep the server's machine-readable code only. Other body text is never reflected.
      try { const body = await response.json(); if (typeof body?.code === 'string' && /^[a-z0-9_]{1,64}$/.test(body.code)) error.apiCode = body.code; } catch { /* no usable code */ }
      throw error;
    }
    return response.json();
  };
  // Same identity, same cache, bounded like every other machine-token call. The job gets the tokens, never `creds`.
  api.machineTokens = minValiditySeconds => withDeadline(cloud.getValidMachineTokens({region:creds.region, clientId:creds.clientId, userPoolDomain:''}, Number.isFinite(minValiditySeconds) ? {minValiditySeconds} : {}), MACHINE_TOKEN_BUDGET_MS, 'machine_token_timeout');
  api.machineIdentity = () => ({username:creds.username, clientId:creds.clientId, region:creds.region, entityType:creds.entityType, entityUid:creds.entityUid});
  return api;
}
export function acceptedJob(c, j) {
  requireThat(j?.ownerKind === 'company-outpost' && j.companyUid === c.companyUid && typeof j.agentUid === 'string' && j.agentUid === c.outpostId && j.status === 'active' && !j.deleted, 'not_accepted');
  requireThat(safe(j.jobId, /^job_[A-Za-z0-9]+$/) && safe(j.acceptedRevision) && j.contentDigest === contentDigest(j), 'invalid_revision');
  for (const k of ['machineUid','outpostId','instanceId','attemptId']) requireThat(j.target?.[k] === c[k], 'wrong_target');
  requireThat(Number.isFinite(Date.parse(j.acceptedAt)), 'invalid_acceptance_time');
  calendars(j.schedule); // reject unsupported schedules before writing units
  options(j);
  return j;
}
export function options(j) {
  const o = j.context?.companyJob ?? {};
  requireThat(o && typeof o === 'object' && !Array.isArray(o), 'invalid_execution_options');
  const timeout = o.timeoutSeconds ?? 600;
  requireThat(Number.isInteger(timeout) && timeout >= 1 && timeout <= 14400, 'invalid_timeout');
  const secrets = o.secrets ?? [];
  requireThat(Array.isArray(secrets) && secrets.length <= 50 && secrets.every(s => safe(s, /^[A-Z][A-Z0-9_]*$/)) && new Set(secrets).size === secrets.length, 'invalid_secret_names');
  requireThat(secrets.every(s => !/^(HQ_|AWS_|NODE_|HOME$|PATH$|LD_|BASH_|ENV$)/.test(s)), 'reserved_secret_name');
  return {timeout, secrets};
}
function numeric(field, min, max) {
  const values = [];
  const expand = part => {
    if (part === '*') { for (let n = min; n <= max; n++) values.push(n); return; }
    const stepped = /^(\*|\d+-\d+)\/(\d+)$/.exec(part);
    if (stepped) {
      const every = Number(stepped[2]);
      requireThat(every > 0, 'unsupported_cron');
      let start = min, end = max;
      if (stepped[1] !== '*') { const pair = stepped[1].split('-').map(Number); start = pair[0]; end = pair[1]; }
      requireThat(start >= min && end <= max && start <= end, 'unsupported_cron');
      for (let n = start; n <= end; n += every) values.push(n);
      return;
    }
    const range = /^(\d+)-(\d+)$/.exec(part);
    if (range) {
      const start = Number(range[1]), end = Number(range[2]);
      requireThat(start >= min && end <= max && start <= end, 'unsupported_cron');
      for (let n = start; n <= end; n++) values.push(n);
      return;
    }
    requireThat(/^\d+$/.test(part), 'unsupported_cron');
    const n = Number(part);
    requireThat(n >= min && n <= max, 'unsupported_cron');
    values.push(n);
  };
  requireThat(typeof field === 'string' && field.length > 0, 'unsupported_cron');
  for (const part of field.split(',')) expand(part);
  requireThat(values.length > 0, 'unsupported_cron');
  return [...new Set(values)];
}
const WEEKDAYS = ['SUN','MON','TUE','WED','THU','FRI','SAT'];
function weekdaySet(dow) {
  const days = new Set();
  if (dow === '*' || dow === '?') { WEEKDAYS.forEach(name => days.add(name)); return days; }
  for (const part of String(dow).toUpperCase().split(',')) {
    const named = /^([A-Z]{3})(?:-([A-Z]{3}))?$/.exec(part);
    if (named) {
      const start = WEEKDAYS.indexOf(named[1]), end = WEEKDAYS.indexOf(named[2] ?? named[1]);
      requireThat(start >= 0 && end >= start, 'unsupported_weekday');
      WEEKDAYS.slice(start, end + 1).forEach(name => days.add(name));
      continue;
    }
    // EventBridge numbers: 1=SUN … 7=SAT. The server's name form stays accepted.
    const numbered = /^([1-7])(?:-([1-7]))?$/.exec(part);
    requireThat(numbered, 'unsupported_weekday');
    const start = Number(numbered[1]) - 1, end = Number(numbered[2] ?? numbered[1]) - 1;
    requireThat(end >= start, 'unsupported_weekday');
    WEEKDAYS.slice(start, end + 1).forEach(name => days.add(name));
  }
  requireThat(days.size > 0, 'unsupported_weekday');
  return days;
}
function cronFields(expression) {
  const match=/^cron\((.+)\)$/.exec((expression??'').trim());
  requireThat(match,'unsupported_cron');
  return match[1].trim().split(/\s+/);
}
function rateInterval(expression) {
  const rate=/^rate\(\s*(\d+)\s+(minute|hour|day)s?\s*\)$/i.exec((expression??'').trim());
  if(!rate)return null;
  const every=Number(rate[1])*({minute:60000,hour:3600000,day:86400000}[rate[2].toLowerCase()]);
  requireThat(Number.isFinite(every)&&every>0,'invalid_rate');return every;
}
export function calendars(s) {
  requireThat(s && typeof s.timezone === 'string' && /^[A-Za-z0-9_+/-]+$/.test(s.timezone), 'invalid_timezone');
  new Intl.DateTimeFormat('en-US',{timeZone:s.timezone}).format();
  if (s.kind === 'once') { requireThat(Number.isFinite(Date.parse(s.at)), 'invalid_once'); return [iso(Date.parse(s.at)).replace('T',' ').replace(/\.\d+Z$/,' UTC')]; }
  requireThat(s.kind === 'recurring', 'invalid_schedule');
  if (rateInterval(s.cron)!==null) return ['*-*-* *:*:00 UTC'];
  const [m,h,dom,month,dow,year,...extra] = cronFields(s.cron);
  requireThat(!extra.length && ['*','?'].includes(dom) && month==='*' && year==='*', 'unsupported_cron');
  const days = weekdaySet(dow);
  const prefix = days.size===7 ? '' : [...days].map(n=>n[0]+n.slice(1).toLowerCase()).join(',')+' ';
  // Split fixed hour lists so twice-daily jobs have two independent timers.
  return numeric(h,0,23).map(hour=>`${prefix}*-*-* ${String(hour).padStart(2,'0')}:${numeric(m,0,59).map(n=>String(n).padStart(2,'0')).join(',')}:00 ${s.timezone}`);
}
export function occurrencesSince(j, after, through) {
  const s=j.schedule;
  if (s.kind==='once') return Date.parse(s.at)>after && Date.parse(s.at)<=through ? 1 : 0;
  const every=rateInterval(s.cron);
  if (every!==null) { const anchor=Date.parse(j.acceptedAt); return Math.max(0,Math.floor((through-anchor)/every)-Math.max(0,Math.floor((after-anchor)/every))); }
  const [m,h,,,dow]=cronFields(s.cron), mins=numeric(m,0,59), hours=numeric(h,0,23), days=weekdaySet(dow);
  const format=new Intl.DateTimeFormat('en-US',{timeZone:s.timezone,hourCycle:'h23',hour:'numeric',minute:'numeric',weekday:'short'});
  let count=0;
  // Only the distinction 0 / 1 / multiple is needed; bound scan to eight days.
  for(let t=Math.max(Math.floor(after/60000)*60000+60000,through-8*86400000);t<=through;t+=60000){
    const parts=Object.fromEntries(format.formatToParts(t).map(p=>[p.type,p.value]));
    const day=parts.weekday.toUpperCase();
    if(days.has(day)&&mins.includes(Number(parts.minute))&&hours.includes(Number(parts.hour))&&++count>=2)return count;
  }
  return count;
}
// systemd expands % specifiers and $$ to a single dollar in ExecStart.
const quote = s => '"'+String(s).replace(/\\/g,'\\\\').replace(/%/g,'%%').replace(/"/g,'\\"').replace(/\$/g,'$$$$')+'"';
function missingUnit(error){return /Unit( file)? [\s\S]*(does not exist|not found)|not loaded/i.test(`${error?.detail??''}\n${error?.message??''}`);}
function atomic(file, value) { const tmp=`${file}.${crypto.randomUUID()}`; fs.writeFileSync(tmp,value,{mode:0o600}); fs.renameSync(tmp,file); }
export function privateDirectory(dir) {
  requireThat(path.isAbsolute(dir),'absolute_directory_required');
  let current=path.parse(dir).root;
  for(const part of dir.slice(current.length).split(path.sep).filter(Boolean)){
    current=path.join(current,part);
    if(fs.existsSync(current))requireThat(!fs.lstatSync(current).isSymbolicLink(),'symlink_directory');
  }
  fs.mkdirSync(dir,{recursive:true,mode:0o700});
  const stat=fs.statSync(dir);
  requireThat(stat.uid===process.getuid()&&(stat.mode&0o077)===0,'unsafe_private_directory');
}
export function processIdentity(pid) {
  if(process.platform==='linux'){
    try {const stat=fs.readFileSync(`/proc/${pid}/stat`,'utf8');return fs.readFileSync('/proc/sys/kernel/random/boot_id','utf8').trim()+':'+stat.slice(stat.lastIndexOf(')')+2).split(' ')[19];}
    catch(e){if(e.code==='ENOENT')return null;throw e;}
  }
  const result=spawnSync('/bin/ps',['-p',String(pid),'-o','lstart='],{encoding:'utf8',timeout:1000});
  if(result.status===1&&!result.stdout.trim())return null;
  requireThat(result.status===0,'process_identity_unavailable');return result.stdout.trim();
}
export class Ledger {
  constructor(dir) {
    privateDirectory(dir);
    const dbPath=path.join(dir,'runs.sqlite');
    for(const suffix of ['', '-wal','-shm'])if(fs.existsSync(dbPath+suffix))requireThat(!fs.lstatSync(dbPath+suffix).isSymbolicLink(),'unsafe_ledger');
    const fd=fs.openSync(dbPath,fs.constants.O_CREAT|fs.constants.O_RDWR|fs.constants.O_NOFOLLOW,0o600);fs.closeSync(fd);
    this.db=new DatabaseSync(dbPath);
    this.db.exec('PRAGMA journal_mode=WAL; PRAGMA busy_timeout=5000; PRAGMA synchronous=FULL; CREATE TABLE IF NOT EXISTS runs (key TEXT PRIMARY KEY, run_id TEXT UNIQUE, job TEXT, revision TEXT, scheduled TEXT, state TEXT, since INTEGER, expires INTEGER, owner INTEGER, receipt TEXT);');
    const columns=this.db.prepare('PRAGMA table_info(runs)').all().map(c=>c.name);
    for(const col of ['owner_identity','token'])if(!columns.includes(col))this.db.exec(`ALTER TABLE runs ADD COLUMN ${col} TEXT`);
    this.db.exec('CREATE TABLE IF NOT EXISTS run_lock (id INTEGER PRIMARY KEY CHECK (id = 1), since INTEGER NOT NULL, ttl INTEGER NOT NULL, token TEXT NOT NULL, run_id TEXT NOT NULL, owner INTEGER NOT NULL)');
    const lockColumns=this.db.prepare('PRAGMA table_info(run_lock)').all().map(c=>c.name);
    if(!lockColumns.includes('runner_unit'))this.db.exec('ALTER TABLE run_lock ADD COLUMN runner_unit TEXT');
  }
  close(){this.db.close();}
  completed(runId){return this.db.prepare("SELECT 1 FROM runs WHERE run_id=? AND state='done'").get(runId)!==undefined;}
  pending(){return this.db.prepare("SELECT run_id AS runId,job AS jobId,revision FROM runs WHERE state!='done'").all();}
  last(job){return this.db.prepare("SELECT scheduled FROM runs WHERE job=? AND state='done' AND json_extract(receipt,'$.requestedAt') IS NULL ORDER BY scheduled DESC LIMIT 1").get(job)?.scheduled;}
  claim(d,ttl,now=Date.now()) {
    const key=digest(`${d.companyUid}:${d.jobId}:${d.requestedAt ? 'manual:'+d.runId : d.firedAt}`),token=crypto.randomUUID();
    this.db.exec('BEGIN IMMEDIATE');
    try {
      const row=this.db.prepare('SELECT * FROM runs WHERE key=? OR run_id=?').get(key,d.runId);
      // These refusals occur before executing() and before any job code. Older
      // runners persisted them as done, permanently consuming the occurrence.
      // Reopen only that exact delivery; successful/failed/uncertain effects
      // retain their terminal claim, even after expiry or a provider sign-in.
      let retrySignIn=false;
      if(row?.state==='done' && row.run_id===d.runId && row.revision===d.acceptedRevision){
        try{const receipt=JSON.parse(row.receipt);retrySignIn=receipt?.outcome==='blocked' && ['provider_not_signed_in','provider_token_expiring','provider_credential_unsafe','hook_engine_missing'].includes(receipt.errorCode);}catch{}
      }
      if(row && !retrySignIn && (row.state==='done'||row.expires>now)){this.db.exec('COMMIT');return null;}
      if(row && !retrySignIn && row.owner_identity && processIdentity(row.owner)===row.owner_identity)throw new Refusal('expired_claim_owner_alive');
      const uncertain=row?.state==='executing';
      // Execution admission is monotonic, including a crash during recovery.
      const since=retrySignIn?now:row?.since??now;
      this.db.prepare('INSERT OR REPLACE INTO runs VALUES (?,?,?,?,?,?,?,?,?,?,?,?)').run(key,d.runId,d.jobId,d.acceptedRevision,d.firedAt,uncertain?'executing':'running',since,now+ttl,process.pid,retrySignIn?null:row?.receipt??null,processIdentity(process.pid),token);
      this.db.exec('COMMIT'); return {key,token,uncertain,since};
    } catch(e){this.db.exec('ROLLBACK');throw e;}
  }
  executing(claim){const result=this.db.prepare("UPDATE runs SET state='executing' WHERE key=? AND token=? AND state='running'").run(claim.key,claim.token);requireThat(result.changes===1,'claim_fenced');}
  finish(claim,receipt){const result=this.db.prepare("UPDATE runs SET state='done',receipt=? WHERE key=? AND token=?").run(JSON.stringify(receipt),claim.key,claim.token);requireThat(result.changes===1,'claim_fenced');}
  // A dead holder is reclaimed immediately when no job-run unit is active.
  // An unknown holder stays alive and keeps the ttl. A live job-run unit blocks reclaim even after ttl.
  // The unit probe stays outside the write transaction so systemctl cannot pin the ledger.
  acquireRunLock({runId, ttlMs, now = Date.now(), owner = process.pid, unitsActive = false, runnerUnit = null, holderAlive, unitAlive, unitProbe} = {}) {
    requireThat(Number.isInteger(ttlMs) && ttlMs > 0, 'invalid_lock_ttl');
    const peek = this.db.prepare('SELECT since, ttl, runner_unit, owner FROM run_lock WHERE id=1').get();
    let probedAlive = true;
    if (peek) probedAlive = holderAliveNow(peek.runner_unit, holderAlive, unitAlive, peek.owner, unitProbe);
    this.db.exec('BEGIN IMMEDIATE');
    try {
      const row = this.db.prepare('SELECT since, ttl, runner_unit, owner FROM run_lock WHERE id=1').get();
      if (row) {
        const same = peek && row.since === peek.since && row.ttl === peek.ttl && row.runner_unit === peek.runner_unit && row.owner === peek.owner;
        const alive = same ? probedAlive : true;
        if (unitsActive || (alive && now < row.since + row.ttl)) { this.db.exec('COMMIT'); return null; }
      }
      const token = crypto.randomUUID();
      this.db.prepare('INSERT OR REPLACE INTO run_lock (id, since, ttl, token, run_id, owner, runner_unit) VALUES (1,?,?,?,?,?,?)').run(now, ttlMs, token, runId, owner, runnerUnit ?? null);
      this.db.exec('COMMIT');
      return {token, since: now, reclaimed: Boolean(row)};
    } catch (error) { this.db.exec('ROLLBACK'); throw error; }
  }
  releaseRunLock(lock) {
    if (!lock?.token) return false;
    return this.db.prepare('DELETE FROM run_lock WHERE id=1 AND token=?').run(lock.token).changes === 1;
  }
}
let systemdRunCached;
function canEnterScope() {
  if (systemdRunCached !== undefined) return systemdRunCached;
  const result = spawnSync('systemd-run', ['--version'], {timeout: 2000, stdio: 'ignore'});
  systemdRunCached = result.status === 0;
  return systemdRunCached;
}
export function jobRunUnitsActive(run = spawnSync) {
  const result = run('systemctl', ['list-units', 'hq-company-job-run-*.service', '--state=active,activating', '--no-legend', '--plain'], {encoding:'utf8', timeout:5000});
  if (result?.error?.code === 'ENOENT') return false;
  if (!result || result.status !== 0) return true;
  return result.stdout.trim().length > 0;
}
const RUNNER_ALIVE = new Set(['active', 'activating', 'deactivating', 'reloading']);
// No unit, or systemctl we cannot trust, is alive. Only a loaded inactive unit is dead.
// LoadState=not-found is not a confirmed stop: systemd reports that for a unit that
// was never started and for one --collect already dropped.
export function probeRunnerUnit(unit, run = spawnSync) {
  if (!unit) return {alive: true, missing: false};
  const result = run('systemctl', ['show', '-p', 'ActiveState', '-p', 'LoadState', unit], {encoding:'utf8', timeout:5000});
  if (!result || result.error?.code === 'ENOENT' || result.status !== 0) return {alive: true, missing: false};
  const text = String(result.stdout ?? '');
  let state = /^ActiveState=(.*)$/m.exec(text)?.[1]?.trim();
  let load = /^LoadState=(.*)$/m.exec(text)?.[1]?.trim() ?? '';
  if (state === undefined && !text.includes('=')) {
    const lines = text.split(/\r?\n/).map(line => line.trim()).filter(Boolean);
    state = lines[0] ?? '';
    load = lines[1] ?? '';
  }
  if (!state) return {alive: true, missing: false};
  if (load === 'not-found') return {alive: true, missing: true};
  return {alive: RUNNER_ALIVE.has(state), missing: false};
}
export function runnerUnitAlive(unit, run = spawnSync) {
  return probeRunnerUnit(unit, run).alive;
}
// is-active is false while activating. show would report that state as alive; this must not.
export function serviceUnitActive(unit, run = spawnSync) {
  if (!unit) return false;
  const result = run('systemctl', ['is-active', unit], {encoding:'utf8', timeout:5000});
  if (result?.error?.code === 'ENOENT') return false;
  return result?.status === 0 && String(result.stdout ?? '').trim() === 'active';
}
// Type=simple is active at fork, before LoadCredential copies the source files.
// Type=exec is active only after execve, which is after that copy.
export function secretSourcesReady(unit, run = spawnSync) {
  if (!unit) return false;
  const result = run('systemctl', ['show', '-p', 'ActiveState', '-p', 'Type', unit], {encoding:'utf8', timeout:5000});
  if (!result || result.error?.code === 'ENOENT' || result.status !== 0) return false;
  const text = String(result.stdout ?? '');
  const state = /^ActiveState=(.*)$/m.exec(text)?.[1]?.trim();
  const type = /^Type=(.*)$/m.exec(text)?.[1]?.trim();
  return state === 'active' && type === 'exec';
}
function processAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return true;
  try { return processIdentity(pid) !== null; }
  catch { return true; }
}
function holderAliveNow(unit, holderAlive, unitAlive, owner, probe) {
  if (typeof holderAlive === 'boolean') return holderAlive;
  if (typeof unitAlive === 'function') return unitAlive(unit) !== false;
  const seen = probe ?? probeRunnerUnit(unit);
  if (!seen.alive) return false;
  // --collect removes the per-run unit after a crash. The owner pid distinguishes that from a live holder whose unit has not started.
  if (seen.missing && !processAlive(owner)) return false;
  return true;
}
// A transient service stays in the runner's stop set. A scope would not.
export function transientCommand(command, args, {unit, user = 'hq-jobs', runtimeSec, runnerUnit, envFile, workingDirectory, credentials = [], wrapper} = {}) {
  const prefix = [
    `--unit=${unit}`,
    `--property=Type=exec`,
    `--property=User=${user}`,
    `--property=RuntimeMaxSec=${runtimeSec}`,
    '--property=KillMode=control-group',
    '--property=SendSIGKILL=yes',
    `--property=PartOf=${runnerUnit}`,
    `--property=BindsTo=${runnerUnit}`,
    '--collect', '--pipe', '--wait', '--quiet',
  ];
  if (envFile) prefix.push(`--property=EnvironmentFile=${envFile}`);
  for (const cred of credentials) {
    requireThat(safe(cred?.id, /^[A-Za-z0-9_]+$/), 'invalid_credential_id');
    requireThat(typeof cred.path === 'string' && path.isAbsolute(cred.path) && !/[\r\n]/.test(cred.path), 'invalid_credential_path');
    prefix.push(`--property=LoadCredential=${cred.id}:${cred.path}`);
  }
  if (workingDirectory) {
    requireThat(typeof workingDirectory === 'string' && path.isAbsolute(workingDirectory) && !/[\r\n]/.test(workingDirectory), 'invalid_working_directory');
    prefix.push(`--working-directory=${workingDirectory}`);
  }
  const commandArgs = credentials.length ? [wrapper, command, ...args] : [command, ...args];
  if (credentials.length) requireThat(typeof wrapper === 'string' && wrapper.length > 0 && !/[\r\n]/.test(wrapper), 'credential_wrapper_required');
  return {command: 'systemd-run', args: [...prefix, '--', ...commandArgs]};
}
export function writeServiceEnvironment(dir, runId, env) {
  requireThat(safe(runId), 'invalid_env_file');
  const file = path.join(dir, `env-${runId}`);
  const lines = [];
  for (const [key, value] of Object.entries(env)) {
    requireThat(/^[A-Za-z_][A-Za-z0-9_]*$/.test(key), 'invalid_env_name');
    requireThat(typeof value === 'string' && !/[\0\n\r]/.test(value), 'invalid_env_value');
    const escaped = value.replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/\$/g, '\\$').replace(/`/g, '\\`');
    lines.push(`${key}="${escaped}"`);
  }
  const fd = fs.openSync(file, fs.constants.O_CREAT | fs.constants.O_EXCL | fs.constants.O_WRONLY | fs.constants.O_NOFOLLOW, 0o600);
  try { fs.writeFileSync(fd, `${lines.join('\n')}\n`); }
  finally { fs.closeSync(fd); }
  return file;
}
export function secretRuntimeDirectory(c = {}) {
  const dir = c.secretRuntimeDir || '/run/hq-company-jobs';
  requireThat(typeof dir === 'string' && path.isAbsolute(dir) && !/[\r\n]/.test(dir), 'invalid_secret_runtime');
  if (typeof c.stateDir === 'string' && path.resolve(dir) === path.resolve(c.stateDir)) throw new Refusal('secret_runtime_persistent');
  return dir;
}
const liveSecretDirs = new Set();
let secretExitHook = false;
function trackSecretDir(dir) {
  liveSecretDirs.add(dir);
  if (secretExitHook) return;
  secretExitHook = true;
  process.on('exit', () => {
    for (const live of [...liveSecretDirs]) {
      try { dropSecretDir(live); } catch { /* exit still removes the rest */ }
    }
  });
}
function dropSecretDir(dir) {
  if (!dir) return;
  liveSecretDirs.delete(dir);
  let stat;
  try { stat = fs.lstatSync(dir); }
  catch (error) { if (error.code === 'ENOENT') return; throw error; }
  if (stat.isSymbolicLink()) { fs.unlinkSync(dir); return; }
  if (stat.isDirectory()) fs.rmSync(dir, {recursive: true, force: true});
}
function writeCredentialFile(dir, name, value) {
  const file = path.join(dir, name);
  const fd = fs.openSync(file, fs.constants.O_CREAT | fs.constants.O_EXCL | fs.constants.O_WRONLY | fs.constants.O_NOFOLLOW, 0o600);
  try { fs.writeFileSync(fd, value); }
  finally { fs.closeSync(fd); }
  return file;
}
// Non-secret values stay in an EnvironmentFile. Secrets are raw credential files so PEM and JSON keep their newlines.
export function prepareServiceMaterial(envFileDir, leaf, env, secretNames = []) {
  const id = String(leaf ?? '').replace(/\.service$/, '');
  requireThat(safe(id), 'invalid_env_file');
  requireThat(typeof envFileDir === 'string' && path.isAbsolute(envFileDir) && !/[\r\n]/.test(envFileDir), 'invalid_secret_runtime');
  const secrets = new Set(secretNames);
  for (const name of secrets) requireThat(safe(name, /^[A-Z][A-Z0-9_]*$/), 'invalid_secret_names');
  const base = {};
  const secretValues = [];
  for (const [key, value] of Object.entries(env ?? {})) {
    requireThat(typeof value === 'string' && !value.includes('\0'), 'invalid_env_value');
    if (secrets.has(key)) secretValues.push([key, value]);
    else base[key] = value;
  }
  privateDirectory(envFileDir);
  const dir = path.join(envFileDir, id);
  const existing = lstatOrNull(dir);
  if (existing?.isSymbolicLink()) throw new Refusal('secret_runtime_symlink');
  if (existing) throw new Refusal('secret_runtime_exists');
  fs.mkdirSync(dir, {mode: 0o700});
  trackSecretDir(dir);
  try {
    const dirFd = fs.openSync(dir, fs.constants.O_RDONLY | fs.constants.O_DIRECTORY | fs.constants.O_NOFOLLOW);
    try { fs.fchmodSync(dirFd, 0o700); }
    finally { fs.closeSync(dirFd); }
    const credentials = secretValues.map(([key, value]) => ({id: key, path: writeCredentialFile(dir, key, value)}));
    const envFile = writeServiceEnvironment(dir, 'base', base);
    if (credentials.length) {
      credentials.push({id: 'names', path: writeCredentialFile(dir, 'names', `${credentials.map(item => item.id).join('\n')}\n`)});
    }
    return {dir, envFile, credentials};
  } catch (error) {
    dropSecretDir(dir);
    throw error;
  }
}
export function sweepStaleSecretDirs(dir, unitAlive = runnerUnitAlive) {
  if (typeof dir !== 'string' || !path.isAbsolute(dir) || /[\r\n]/.test(dir)) return [];
  const root = lstatOrNull(dir);
  if (!root) return [];
  if (root.isSymbolicLink() || !root.isDirectory()) throw new Refusal('secret_runtime_symlink');
  const removed = [];
  for (const name of fs.readdirSync(dir)) {
    if (name === 'tokens' || !safe(name)) continue;
    const child = path.join(dir, name);
    const stat = lstatOrNull(child);
    if (!stat || stat.isSymbolicLink() || !stat.isDirectory()) continue;
    const live = [`hq-company-job-run-${name}.service`, `hq-company-job-run-${name}-pre.service`].some(unit => {
      try { return unitAlive(unit) !== false; }
      catch { return true; }
    });
    if (live) continue;
    dropSecretDir(child);
    removed.push(name);
  }
  return removed;
}
export async function releaseSecretsAfterActive(dir, isActive, {intervalMs = 50, budgetMs = 10000} = {}) {
  const started = Date.now();
  for (;;) {
    let active = false;
    try { active = isActive() === true; }
    catch { active = false; }
    if (active) { dropSecretDir(dir); return 'released'; }
    if (Date.now() - started >= budgetMs) return 'pending';
    await new Promise(resolve => setTimeout(resolve, intervalMs));
  }
}
function stopJobUnit(scope, systemctl) {
  if (!scope) return;
  const ctl = systemctl ?? (ctlArgs => {
    const result = spawnSync('systemctl', ctlArgs, {encoding: 'utf8', timeout: 15000});
    if (result.error) throw result.error;
    if (result.status !== 0) {
      const error = new Error(`${result.stderr ?? ''}\n${result.stdout ?? ''}`.trim());
      error.detail = error.message;
      throw error;
    }
  });
  for (const ctlArgs of [['kill', scope, '--kill-whom=all', '--signal=SIGKILL'], ['stop', scope]]) {
    try { ctl(ctlArgs); }
    catch (error) { if (error?.code !== 'ENOENT' && !missingUnit(error)) continue; }
  }
}
export function bounded(command,args,{env,cwd,input='',timeout=600000,output,redactions=[],uid,gid,scope,unit,systemctl,enterScope,enterService,serviceUser,runnerUnit,envFileDir,runId,runtimeSec,secretNames}={}) {
  return new Promise((resolve,reject)=>{
    let settled = false, timedOut = false, drain, timer, releaseTimer, child, reaped = false, secretDir;
    const finish = value => { if (settled) return; settled = true; clearTimeout(timer); clearTimeout(drain); clearTimeout(releaseTimer); dropSecretDir(secretDir); resolve(value); };
    const fail = error => { if (settled) return; settled = true; clearTimeout(timer); clearTimeout(drain); clearTimeout(releaseTimer); dropSecretDir(secretDir); reject(error); };
    let cmd = command, cmdArgs = args, dropUid = uid, dropGid = gid, spawnEnv = env;
    const useService = enterService === true && unit && canEnterScope();
    if (enterService === true && !canEnterScope()) { fail(new Refusal('job_not_isolated')); return; }
    if (useService) {
      try {
        const material = prepareServiceMaterial(envFileDir, runId || unit, env ?? {}, secretNames ?? []);
        secretDir = material.dir;
        const wrapped = transientCommand(command, args, {
          unit,
          user: serviceUser || 'hq-jobs',
          runtimeSec: runtimeSec ?? Math.max(1, Math.ceil(timeout / 1000)),
          runnerUnit,
          envFile: material.envFile,
          workingDirectory: cwd,
          credentials: material.credentials,
          wrapper: material.credentials.length ? path.join(cwd, 'core/scripts/company-job-with-credentials.sh') : undefined,
        });
        cmd = wrapped.command; cmdArgs = wrapped.args; dropUid = undefined; dropGid = undefined;
        spawnEnv = {PATH:'/usr/local/bin:/usr/bin:/bin', LANG:'C.UTF-8'};
      } catch (error) { fail(error); return; }
    }
    const spawnOptions = {env: spawnEnv, cwd, detached: !useService, stdio:['pipe','pipe','pipe']};
    if (Number.isInteger(dropUid)) spawnOptions.uid = dropUid;
    if (Number.isInteger(dropGid)) spawnOptions.gid = dropGid;
    try { child = spawn(cmd, cmdArgs, spawnOptions); }
    catch (error) { fail(error); return; }
    // Delete sources only once Type=exec is active. Simple is active before the credential copy.
    if (secretDir) {
      const started = Date.now();
      const poll = () => {
        if (settled) return;
        let ready = false;
        try { ready = secretSourcesReady(unit); }
        catch { ready = false; }
        if (ready) { try { dropSecretDir(secretDir); } catch (error) { fail(error); } return; }
        if (Date.now() - started >= 10000) return;
        releaseTimer = setTimeout(poll, 50);
      };
      releaseTimer = setTimeout(poll, 50);
    }
    // Hold a tail so secrets split across pipe chunks cannot leak.
    const retain=Math.max(1,...redactions.map(s=>s.length));
    const capture=()=>{
      const decoder=new StringDecoder('utf8');let pending='',text='',bytes=0;
      const emit=s=>{for(const secret of redactions)s=s.split(secret).join('[REDACTED]');bytes+=Buffer.byteLength(s);if(bytes<=1024*1024){text+=s;output?.(s);}};
      return {consume(chunk){pending+=decoder.write(chunk);if(pending.length>retain*2){const end=pending.length-retain;let cut=end;for(const s of redactions){const i=pending.lastIndexOf(s,end);if(i>=0&&i+s.length>end)cut=Math.min(cut,i);}emit(pending.slice(0,cut));pending=pending.slice(cut);}},finish(){emit(pending+decoder.end());return text;}};
    };
    // The session reply is a stdout protocol. Diagnostics must never corrupt it.
    const stdout=capture(),stderr=capture();
    // Stop the transient service. Never signal a stored PID, and never signal after reap.
    // The direct process group is only the macOS fallback, where no service exists.
    const endUnit = () => stopJobUnit(unit || scope, systemctl);
    const killLiveGroup = () => {
      if (useService || reaped || !child.pid) return;
      try { process.kill(-child.pid, 'SIGKILL'); } catch (error) { if (error.code !== 'ESRCH') fail(error); }
    };
    timer=setTimeout(()=>{timedOut=true;endUnit();killLiveGroup();},timeout);
    child.stdout.on('data',chunk=>stdout.consume(chunk));child.stderr.on('data',chunk=>stderr.consume(chunk));
    child.on('error',error=>{fail(error);});
    // A grandchild can hold the pipes after the direct child exits. Drain; do not signal.
    child.on('exit',()=>{ reaped = true; endUnit(); drain=setTimeout(()=>{ child.stdout.destroy(); child.stderr.destroy(); }, 500); });
    child.on('close',code=>{ clearTimeout(drain); finish({code:timedOut?124:(code??1),text:stdout.finish(),stderr:stderr.finish()}); });
    child.stdin.on('error',error=>{if(error.code!=='EPIPE')fail(error);}); child.stdin.end(input);
  });
}
function ensureUnitDirectory(dir) {
  if (fs.existsSync(dir) && fs.realpathSync(dir) === '/etc/systemd/system') {
    const stat = fs.statSync(dir);
    requireThat(stat.isDirectory() && !fs.lstatSync(dir).isSymbolicLink() && stat.uid === 0 && (stat.mode & 0o022) === 0, 'unsafe_unit_directory');
    return;
  }
  privateDirectory(dir);
}
export class CompanyRunner {
  constructor(config,api,{systemctl,execute,clock=Date.now,warn,machineTokens,machineIdentity}={}){this.c=config;this.api=api;this.machineTokens=machineTokens??api?.machineTokens;this.machineIdentity=machineIdentity??api?.machineIdentity;this.clock=clock;this.warn=warn??(line=>console.error(line));this.ledger=new Ledger(config.stateDir);this.systemctl=systemctl??(args=>{const r=spawnSync('systemctl',args,{encoding:'utf8',timeout:15000});if(r.status!==0){const error=new Refusal('systemctl_failed');error.detail=`${r.stderr??''}\n${r.stdout??''}`.trim();throw error;}});this.execute=execute??bounded;}
  close(){this.ledger.close();}
  // Freshness signals feed `hq outposts status` and missed-run alerts. A failed post is
  // logged to stderr (journald) and never changes the run or reconcile result.
  async heartbeat(){
    try{await this.api('jobs',{action:'heartbeat'});return true;}
    catch(error){this.warn(JSON.stringify({service:'company-jobs',event:'heartbeat_post_failed',code:error instanceof Refusal?error.code:'heartbeat_error',status:error?.status??null}));return false;}
  }
  async report(receipt){
    const body={action:'report',jobId:receipt.jobId,revision:receipt.revision,runId:receipt.runId,scheduledAt:receipt.scheduledAt,endedAt:receipt.endedAt,outcome:receipt.outcome};
    if(Number.isFinite(receipt.exitCode))body.exitCode=receipt.exitCode;
    if(typeof receipt.coalesced==='boolean')body.coalesced=receipt.coalesced;
    if(typeof receipt.errorCode==='string')body.errorCode=receipt.errorCode;
    if(typeof receipt.reason==='string'&&receipt.reason)body.reason=receipt.reason;
    try{await this.api('jobs',body);return true;}
    catch(error){this.warn(JSON.stringify({service:'company-jobs',event:'report_post_failed',jobId:receipt.jobId,runId:receipt.runId,outcome:receipt.outcome,code:error instanceof Refusal?error.code:'report_error',status:error?.status??null}));return false;}
  }
  async reconcile(){
    await this.heartbeat();
    const data=await this.api('jobs',{action:'reconcile'});
    requireThat(Array.isArray(data.jobs)&&Array.isArray(data.pending)&&Array.isArray(data.recoverable),'invalid_reconcile');
    const jobs=[], rejected=[];
    for (const raw of data.jobs) {
      try { jobs.push(acceptedJob(this.c, raw)); }
      catch (error) { rejected.push({jobId: typeof raw?.jobId === 'string' ? raw.jobId : null, code: error instanceof Refusal ? error.code : 'invalid_job'}); }
    }
    ensureUnitDirectory(this.c.unitDir);
    const desired=new Map();
    for(const j of jobs){
      const base=`hq-company-job-${j.jobId}`;
      const opt=options(j);
      const cmd=[process.execPath,path.join(this.c.hqRoot,'core/scripts/lib/company-jobs.mjs'),'run',this.c.configPath,j.jobId,j.acceptedRevision].map(quote).join(' ');
      const limit=serviceTimeoutSeconds(opt.timeout, opt.secrets.length + this.providerCallSlots());
      desired.set(`${base}.service`,`[Unit]\nDescription=Accepted company job ${j.jobId}\n[Service]\nType=oneshot\nUser=root\nEnvironment=HQ_RUNNER_UNIT=%n\nExecStart=${cmd}\nTimeoutStartSec=${limit}\nTimeoutStopSec=5\nKillMode=control-group\nSendSIGKILL=yes\nUMask=0077\n`);
      calendars(j.schedule).forEach((cal,i)=>desired.set(`${base}-${i}.timer`,`[Unit]\nDescription=Company job ${j.jobId}\n[Timer]\nOnCalendar=${cal}\nPersistent=true\nAccuracySec=1s\nUnit=${base}.service\n[Install]\nWantedBy=timers.target\n`));
    }
    // Manual runs use separate service instances, including recovery after queue expiry.
    // US-004 uses UUIDs for manual run IDs, SHA-256 for scheduled IDs.
    const manual = new Map([...data.pending,...data.recoverable.filter(r=>/^[0-9a-f]{8}-[0-9a-f-]{27}$/i.test(r.runId)),...this.ledger.pending()].map(r=>[r.runId,r]));
    for(const r of manual.values()){
      // Run ids become unit filenames. Reject anything that can leave unitDir.
      if(!safe(r?.runId))continue;
      if(this.ledger.completed(r.runId))continue;
      const j=jobs.find(j=>j.jobId===r.jobId&&j.acceptedRevision===r.revision);if(!j)continue;
      const body=desired.get(`hq-company-job-${j.jobId}.service`);
      desired.set(`hq-company-job-${j.jobId}-${r.runId}.service`,body.replace('\nTimeoutStartSec=',` ${quote(r.runId)}\nTimeoutStartSec=`));
    }
    for(const file of fs.readdirSync(this.c.unitDir).filter(f=>/^hq-company-job-.*\.(timer|service)$/.test(f))){
      if(!desired.has(file)){try{this.systemctl(['disable','--now',file]);}catch(error){if(!missingUnit(error))throw error;}fs.unlinkSync(path.join(this.c.unitDir,file));}
    }
    for(const [file,body]of desired)atomic(path.join(this.c.unitDir,file),body);
    this.systemctl(['daemon-reload']);
    for(const file of desired.keys())if(file.endsWith('.timer'))this.systemctl(['enable','--now',file]);
    // Workers have independent bounded cgroups; reconciliation never waits for model work.
    for(const file of desired.keys())if(file.endsWith('.service'))this.systemctl(['start','--no-block',file]);
    const errors = rejected.length;
    return {jobs:jobs.length,timers:[...desired.keys()].filter(f=>f.endsWith('.timer')).length,rejected,errors};
  }
  async waitForRunLock(runId, timeoutSeconds) {
    // One hq-jobs uid can read another job's /proc environ. Hold one run at a time.
    // DynamicUser is not used: provider CLI auth and the mode-700 workspace belong to hq-jobs.
    const ttlMs = runLockTtlMs(this.c);
    const poll = Number.isInteger(this.c.lockPollMs) && this.c.lockPollMs > 0 ? this.c.lockPollMs : 1000;
    const waitMs = Number.isInteger(this.c.lockWaitMs) && this.c.lockWaitMs > 0 ? this.c.lockWaitMs : timeoutSeconds * 1000;
    const waitUntil = this.clock() + waitMs;
    const spins = Math.max(1, Math.ceil(waitMs / poll));
    for (let attempt = 0; ; attempt++) {
      const unitsActive = this.unitsActive ? this.unitsActive() : jobRunUnitsActive();
      // The scheduled unit is shared and reconcile restarts it, so it looks alive to the next tick.
      // The per-run unit is unique; a crash leaves that unit inactive.
      const lock = this.ledger.acquireRunLock({runId, ttlMs, now: this.clock(), unitsActive, runnerUnit: safe(runId) ? `hq-company-job-run-${runId}.service` : null, holderAlive: this.holderAlive, unitAlive: this.runnerAlive});
      if (lock) return lock;
      if (this.clock() >= waitUntil || attempt >= spins) return null;
      await new Promise(resolve => setTimeout(resolve, poll));
    }
  }
  // `engine` (resolveHookEngine) is linked into the new home before the home is
  // handed to the job account, so no process of that account can be in the way.
  prepareRunHome(runId, account, engine = null) {
    requireThat(safe(runId), 'invalid_run_home');
    const parent = path.resolve(this.c.jobHome ? path.join(this.c.jobHome, 'runs') : path.join(this.c.hqRoot, 'job-homes'));
    const runHome = path.join(parent, runId);
    requireThat(runHome === path.join(parent, runId), 'invalid_run_home');
    ensureRootOwnedChain(parent, process.getuid());
    const existing = lstatOrNull(runHome);
    if (existing) {
      if (existing.isSymbolicLink()) throw new Refusal('run_home_symlink');
      throw new Refusal('run_home_exists');
    }
    fs.mkdirSync(runHome, {mode: 0o700});
    const owner = process.getuid() === 0 && account ? account : null;
    if (engine) {
      // Still the runner's own 0700 folder: a half-made one is removed, so the same run id can be prepared again.
      try { linkHookEngine(runHome, engine, owner); }
      catch (error) { fs.rmSync(runHome, {recursive: true, force: true}); throw error; }
    }
    ownNoFollow(runHome, 0o700, owner);
    return {parent, runHome};
  }
  async scheduled(j){
    let d;
    try{d=await this.api('jobs',{action:'scheduled',jobId:j.jobId,revision:j.acceptedRevision});}
    catch(e){if(e.status===409)return {outcome:'not_due_or_changed'};throw e;}
    return this.runDelivery(j,d);
  }
  /** Budget slots for provider auth (one broker call, or a sign-in read plus a bounded CLI refresh) plus the job's machine session mint. */
  providerCallSlots(){return (this.c.providerSecret?1:this.c.provider==='claude'?3:0)+1;}
  sessionRoot(){return prepareSessionRoot(sessionRuntimeDirectory(this.c));}
  /** Mint the Outpost's tokens into the per-run session directory and keep them fresh until stop(). Tokens only; the machine secret stays with the runner. */
  async issueMachineSession(sessionDir,account,log,redactions=[]){
    requireThat(typeof this.machineTokens==='function'&&typeof this.machineIdentity==='function','machine_session_source_required');
    const identity=this.machineIdentity();
    let stopped=false,refreshing=null,timer=null;
    const issue=async()=>{
      const tokens=await this.machineTokens(MACHINE_SESSION_MIN_VALIDITY_SECONDS);
      if(stopped)return null;
      const document=machineSessionDocument(identity,tokens,this.clock());
      for(const value of [document.idToken,document.accessToken])if(!redactions.includes(value))redactions.push(value);
      writeMachineSessionFile(sessionDir,document,account);
      return document;
    };
    let document;
    try{document=await issue();}
    catch(e){const error=new Refusal('machine_session_unavailable');error.detail=e instanceof Refusal?e.code:'mint_failed';throw error;}
    const every=Number(this.c.machineSessionRefreshMs)>0?Number(this.c.machineSessionRefreshMs):MACHINE_SESSION_REFRESH_MS;
    // One refresh at a time, rescheduled after each attempt; a failure is logged without token text and the job keeps its current tokens.
    const note=code=>{if(stopped)return;try{log('\n'+JSON.stringify({machineSession:'refresh_failed',code})+'\n');}catch{}};
    const schedule=()=>{if(stopped)return;timer=setTimeout(()=>{timer=null;refreshing=issue().then(()=>{refreshing=null;},e=>{refreshing=null;note(e instanceof Refusal?e.code:'mint_failed');}).then(schedule,()=>{});},every);timer.unref?.();};
    schedule();
    // stop() does not wait for an in-flight mint: once stopped, issue() discards its result, and the run's budget is spent.
    return {document,redactions,stop:()=>{stopped=true;if(timer)clearTimeout(timer);timer=null;}};
  }
  /** Box sign-in token env for the session unit, or null when a broker provider secret is configured. */
  async providerSignIn(jobMs){
    const signin=this.signin??await import('./company-signin.mjs');
    if(!signin.usesBoxSignIn(this.c))return null;
    const token=signin.claudeAccessToken({file:this.c.providerAuthFile??signin.credentialFile(),uid:this.c.providerAuthUid,needUntil:this.clock()+jobMs,now:this.clock});
    return {env:{[signin.TOKEN_ENV]:token}};
  }
  async run(jobId,revision,runId){
    const data=await this.api('jobs',{action:'reconcile'});
    const j=data.jobs.find(j=>j.jobId===jobId&&j.acceptedRevision===revision);
    requireThat(j,'revision_not_current');acceptedJob(this.c,j);
    const opt=options(j);
    this.deadlineAt=this.clock()+(1+opt.secrets.length+this.providerCallSlots())*CALL_BUDGET_MS+opt.timeout*1000;
    if(runId){
      const action=data.pending.some(r=>r.runId===runId&&r.jobId===jobId&&r.revision===revision)?'dispatch':'recover';
      const d=await this.api('jobs',{action,jobId,revision,runId});
      requireThat(d.runId===runId && (typeof d.requestedAt==='string'||this.ledger.pending().some(r=>r.runId===runId)),'recovery_delivery_required');
      return this.runDelivery(j,d);
    }
    return this.scheduled(j);
  }
  async runDelivery(j,d){
    acceptedJob(this.c,j);
    requireThat(d.companyUid===this.c.companyUid&&d.jobId===j.jobId&&d.acceptedRevision===j.acceptedRevision&&d.agentUid===this.c.machineUid&&safe(d.runId)&&d.contentDigest===j.contentDigest&&Number.isFinite(Date.parse(d.firedAt)), 'invalid_delivery');
    for(const k of ['machineUid','outpostId','instanceId','attemptId'])requireThat(d.target?.[k]===this.c[k],'wrong_delivery_target');
    requireThat(contentDigest({...d,schedule:j.schedule})===j.contentDigest,'delivery_content_changed');
    const {timeout,secrets}=options(d);
    const ttl=Math.max(timeout*1000+120000,Number(this.c.claimTtlMs??0));
    requireThat(Number.isFinite(ttl),'invalid_claim_ttl');
    const lock=await this.waitForRunLock(d.runId, timeout);
    if(!lock){
      const skipped={companyUid:this.c.companyUid,jobId:j.jobId,revision:d.acceptedRevision,runId:d.runId,scheduledAt:d.firedAt,outcome:'skipped_lock_busy',endedAt:iso(this.clock())};
      atomic(path.join(this.c.stateDir,`${digest(d.runId)}.json`),JSON.stringify(skipped,null,2)+'\n');
      await this.report(skipped);
      return skipped;
    }
    let releaseResult=null;
    const release=()=>{if(releaseResult!==null)return releaseResult;releaseResult=this.ledger.releaseRunLock(lock);return releaseResult;};
    try {
    const key=this.ledger.claim(d,ttl,this.clock());
    if(!key){if(!release())throw new Refusal('run_lock_lost');return {outcome:'duplicate'};}
    const previous=this.ledger.last(j.jobId)??j.acceptedAt;
    const coalesced=!d.requestedAt&&occurrencesSince(j,Date.parse(previous),Date.parse(d.firedAt))>1;
    const fingerprint={companyUid:this.c.companyUid,jobId:j.jobId,revision:d.acceptedRevision,runId:d.runId,scheduledAt:d.firedAt,executionPrincipal:this.c.machineUid,machine:this.c.instanceId,outpostId:this.c.outpostId,attemptId:this.c.attemptId,contentDigest:d.contentDigest,registeredBy:j.registeredBy,registeredAt:j.registeredAt,latestEditor:j.latestEditor,sessionFingerprint:j.sessionFingerprint,latestEditorSessionFingerprint:j.latestEditorSessionFingerprint,requestedBy:d.requestedBy,requestedAt:d.requestedAt};
    const outputLocation=path.join(this.c.stateDir,`${digest(d.runId)}.log`);
    const receipt={...fingerprint,startedAt:iso(key.since),endedAt:null,coalesced,outcome:'failed',outputLocation};
    const outputFd=fs.openSync(outputLocation,fs.constants.O_WRONLY|fs.constants.O_CREAT|fs.constants.O_APPEND|fs.constants.O_NOFOLLOW,0o600);
    const outputStat=fs.fstatSync(outputFd);
    requireThat(outputStat.isFile()&&outputStat.uid===process.getuid()&&outputStat.nlink===1,'unsafe_output_file');
    const log=s=>fs.writeSync(outputFd,s);
    log(JSON.stringify({executionFingerprint:fingerprint})+'\n');
    const values=[], granted={};
    const account=Number.isInteger(this.c.jobUid)?resolveJobAccount(this.c):null;
    let homes,session=null,sessionDir=null;
    try{
      if(account)requireThat(account.uid!==process.getuid(),'job_not_isolated');
      if(key.uncertain){receipt.outcome='uncertain';receipt.errorCode='supervisor_lost_after_admission';return receipt;}
      // The guard hooks of this HQ root call the hq-hook engine from the run's HOME. No engine: no run.
      const engine=hookEngineRequired(this.c.hqRoot)?resolveHookEngine(this.c):null;
      homes=this.prepareRunHome(d.runId,account,engine);
      const budgetAnchor=this.clock();
      for(const name of new Set([...secrets,...(this.c.providerSecret?[this.c.providerSecret]:[])])){
        const request={secretName:name};
        // The live broker accepts only companyUid and secretName. Scope further only when it says it can.
        if(this.c.brokerSecretScope===true){request.jobId=j.jobId;request.runId=d.runId;}
        let result;try{result=await this.api('secret',request);}catch(error){receipt.blockedSecret=name;throw secretFailure(name,error);}
        if(!(typeof result?.value==='string'&&result.value.length>0)){receipt.blockedSecret=name;const error=new Refusal('invalid_secret');error.reason=`Secret ${name} was not released: the secret broker returned no value.`;throw error;}
        granted[name]=result.value;values.push(result.value);
      }
      const env=jobEnvironment({...this.c,jobHome:homes.runHome},granted);
      // HQ sign-in for the job: issued before any job code runs; both the precondition and the session unit get it.
      sessionDir=prepareSessionDir(this.sessionRoot(),d.runId,account);
      session=await this.issueMachineSession(sessionDir,account,log,values);
      Object.assign(env,machineSessionEnvironment(sessionDir,homes.runHome));
      const jobMs=Math.max(1,timeout*1000-Math.max(0,this.clock()-budgetAnchor));
      const runnerUnit=process.env.HQ_RUNNER_UNIT||`hq-company-job-${j.jobId}.service`;
      // Box sign-in: resolved before any job code runs. Only the claude session unit receives the token.
      const signin=await this.providerSignIn(jobMs);
      const launch=extra=>({env,cwd:this.c.hqRoot,redactions:values,output:log,enterService:true,systemctl:ctlArgs=>this.systemctl(ctlArgs),serviceUser:account?.user||this.c.jobUser||'hq-jobs',runnerUnit,envFileDir:secretRuntimeDirectory(this.c),secretNames:Object.keys(granted),runId:d.runId,runtimeSec:Math.max(1,Math.ceil(jobMs/1000)),...extra,...(account?{uid:account.uid,gid:account.gid}:{})});
      this.ledger.executing(key);
      const request={contractVersion:1,agentUid:this.c.machineUid,companySlug:this.c.companySlug,companySlugs:[this.c.companySlug],channel:'job',convKey:`company-job:${d.runId}`,messageText:d.prompt,provider:this.c.provider,sender:{verified:true}};
      if(d.script){
        const preBudget=Math.max(1,Math.min(240000,jobMs));
        const pre=await this.execute('/bin/bash',['-c',d.script],launch({unit:`hq-company-job-run-${d.runId}-pre.service`,timeout:preBudget,runtimeSec:Math.max(1,Math.ceil(preBudget/1000))}));
        if(pre.code!==0){const error=new Refusal(pre.code===124?'timeout':'precondition_failed');error.reason=processFailureReason('Precondition script',pre,Math.ceil(preBudget/1000),values);throw error;}
        if(!pre.text.trim()){receipt.outcome='skipped-precondition';return receipt;}
        request.messageText+='\n\nPrecondition output:\n'+pre.text;
      }
      request.messageText+='\n\n'+JOB_OUTCOME_INSTRUCTION;
      request.messageText+='\n\nExecution fingerprint:\n'+JSON.stringify(fingerprint);
      // One live redaction list for the session unit: tokens the runner mints after launch join it too.
      if(signin)for(const value of Object.values(signin.env))if(!values.includes(value))values.push(value);
      const result=await this.execute('/bin/bash',[path.join(this.c.hqRoot,'core/scripts/hq-agent-session.sh')],launch({unit:`hq-company-job-run-${d.runId}.service`,input:JSON.stringify(request),timeout:jobMs,runtimeSec:Math.max(1,Math.ceil(jobMs/1000)),...(signin?{env:{...env,...signin.env},secretNames:[...Object.keys(granted),...Object.keys(signin.env)],redactions:values}:{})}));
      receipt.exitCode=result.code;receipt.outcome=result.code===0?'succeeded':result.code===124?'timeout':'failed';
      if(result.code!==0){receipt.errorCode=result.code===124?'timeout':'session_failed';receipt.reason=processFailureReason('Job session',result,Math.ceil(jobMs/1000),values);
        // A provider usage or spend limit is not a broken job: name it, keep the reset, say what to do.
        let limit=null;if(result.code!==124){try{const reply=JSON.parse(result.text);if(reply?.disposition==='error')limit=usageLimitRefusal(reply.text);}catch{/* not a session reply */}}
        if(limit){receipt.errorCode='usage_limit';receipt.usageLimitKind=limit.kind;if(limit.resetsAt)receipt.usageLimitReset=boundReason(limit.resetsAt,values);receipt.reason=usageLimitReason(limit,this.c.provider,values);}}
      if(result.code===0){
        let response;try{response=JSON.parse(result.text);}catch{throw new Refusal('invalid_session_response');}
        // Exit 0 only says the session process ended cleanly. A run counts as
        // succeeded only when the agent reports outcome "complete"; anything
        // else (no outcome, blocked, needs_input) is recorded with its reason.
        const verdict=classifySessionResponse(response,[...values,...(signin?Object.values(signin.env):[])]);
        receipt.outcome=verdict.outcome;
        if(verdict.errorCode)receipt.errorCode=verdict.errorCode;
        if(verdict.reason)receipt.reason=verdict.reason;
      }
    }catch(e){if(e instanceof Refusal&&typeof e.reason==='string'&&e.reason)receipt.reason=boundReason(e.reason,values);receipt.outcome=['secret_denied','secret_unavailable','provider_not_signed_in','provider_token_expiring','provider_credential_unsafe','machine_session_unavailable','hook_engine_missing'].includes(e.code)?'blocked':e.code==='timeout'?'timeout':'failed';receipt.errorCode=e instanceof Refusal?e.code:'execution_error';}
    finally{
      if(session)session.stop();
      if(sessionDir)removeSessionDir(this.sessionRoot(),sessionDir);
      if(homes)removeRunHome(homes.parent,homes.runHome,account);
      const released=release();
      if(!released)receipt.lockRelease='lost';
      receipt.endedAt=iso(this.clock());log('\n'+JSON.stringify(receipt)+'\n');fs.closeSync(outputFd);this.ledger.finish(key,receipt);atomic(path.join(this.c.stateDir,`${digest(d.runId)}.json`),JSON.stringify(receipt,null,2)+'\n');
      await this.report(receipt);
      if(!released)throw new Refusal('run_lock_lost');
    }
    return receipt;
    } finally { if(releaseResult===null&&!release())throw new Refusal('run_lock_lost'); }
  }
}
function lstatOrNull(target) {
  try { return fs.lstatSync(target); }
  catch (error) { if (error.code === 'ENOENT') return null; throw error; }
}
function ownNoFollow(target, mode, owner) {
  let fd;
  try { fd = fs.openSync(target, fs.constants.O_RDONLY | fs.constants.O_DIRECTORY | fs.constants.O_NOFOLLOW); }
  catch (error) { if (error.code === 'ELOOP' || error.code === 'ENOTDIR') throw new Refusal('run_home_symlink'); throw error; }
  try {
    fs.fchmodSync(fd, mode);
    if (owner) fs.fchownSync(fd, owner.uid, owner.gid);
  } finally { fs.closeSync(fd); }
}
function ensureRootOwnedChain(dir, uid) {
  // Refuse a symlink at the run-home parent or the directory we would create it in.
  // Do not walk host prefixes such as /var: on macOS those are symlinks, and the job cannot replace them.
  const missing = [];
  let current = path.resolve(dir);
  while (!lstatOrNull(current)) {
    missing.push(current);
    const up = path.dirname(current);
    if (up === current) throw new Refusal('run_home_not_directory');
    current = up;
  }
  const stat = fs.lstatSync(current);
  if (stat.isSymbolicLink()) throw new Refusal('run_home_symlink');
  if (!stat.isDirectory()) throw new Refusal('run_home_not_directory');
  if (uid === 0 && (stat.uid !== 0 || (stat.mode & 0o022) !== 0)) throw new Refusal('run_home_not_root_owned');
  for (const created of missing.reverse()) {
    fs.mkdirSync(created, {mode: 0o755});
    ownNoFollow(created, 0o755, uid === 0 ? {uid: 0, gid: 0} : null);
  }
}
function removeRunHome(parent, runHome, account) {
  const dir = path.resolve(parent);
  const target = path.resolve(runHome);
  if (target !== path.join(dir, path.basename(target)) || !target.startsWith(dir + path.sep)) throw new Refusal('invalid_run_home');
  const stat = lstatOrNull(target);
  if (!stat) return;
  if (stat.isSymbolicLink()) throw new Refusal('run_home_symlink');
  if (!stat.isDirectory()) throw new Refusal('run_home_not_directory');
  const rmArgv = ['-rf', '--', target];
  if (process.getuid() === 0 && account) {
    let bin;
    try { bin = runuserPath(); } catch { bin = 'runuser'; } // ENOENT below falls back to /bin/rm as the account
    const runuser = spawnSync(bin, ['-u', account.user || 'hq-jobs', '--', 'rm', ...rmArgv], {timeout: 20000});
    if (runuser.error?.code === 'ENOENT') {
      const direct = spawnSync('/bin/rm', rmArgv, {uid: account.uid, gid: account.gid, timeout: 20000});
      if (direct.error) throw direct.error;
    }
  } else {
    const direct = spawnSync('/bin/rm', rmArgv, {timeout: 20000});
    if (direct.error) throw direct.error;
  }
  const after = lstatOrNull(target);
  if (!after) return;
  if (after.isSymbolicLink() || !after.isDirectory()) throw new Refusal('run_home_symlink');
  try { fs.rmdirSync(target); }
  catch (error) { if (!['ENOENT', 'ENOTEMPTY', 'EEXIST'].includes(error.code)) throw error; }
}
export async function main(args){
  const [action,configPath,jobId,revision,runId]=args;
  requireThat(['reconcile','run'].includes(action),'invalid_action');
  const stat=fs.statSync(configPath);requireThat(stat.uid===0&&(stat.mode&0o022)===0,'config_must_be_root_owned');
  requireThat(process.getuid()===0,'runner_must_be_root');
  const c=validateConfig({...JSON.parse(fs.readFileSync(configPath,'utf8')),configPath});
  const account=resolveJobAccount(c);
  requireThat(account&&account.uid>0,'job_account_required');
  c.jobUid=account.uid;c.jobGid=account.gid;
  sweepStaleSecretDirs(secretRuntimeDirectory(c));
  sweepStaleSessionDirs(prepareSessionRoot(sessionRuntimeDirectory(c)));
  const runner=new CompanyRunner(c,await apiClient(c));
  try{
    const result=action==='reconcile'?await runner.reconcile():await runner.run(jobId,revision,runId);
    console.log(JSON.stringify(result));
    if(action==='reconcile'&&result.errors>0)console.error(`company jobs reconcile rejected ${result.errors}`);
    const status=processStatus(action,result);
    if(status!==0)process.exitCode=status;
  }finally{runner.close();}
}
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href)main(process.argv.slice(2)).catch(e=>{console.error(JSON.stringify({outcome:'blocked',code:e instanceof Refusal?e.code:'company_runner_error'}));process.exitCode=1;});
