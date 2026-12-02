// hq-core: public
import { readFileSync, writeFileSync, mkdirSync, mkdtempSync, rmSync, copyFileSync, realpathSync, existsSync } from 'node:fs';
import { dirname, resolve, join, isAbsolute } from 'node:path';
import { fileURLToPath } from 'node:url';
import { tmpdir, availableParallelism } from 'node:os';
import { spawn, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';

const here = dirname(fileURLToPath(import.meta.url));
const source = resolve(here, '../../..');
const quote = value => "'" + value.replaceAll("'", "'\\''") + "'";
export const payloadHash = payload => createHash('sha256').update(JSON.stringify(payload)).digest('hex');
const helpers = ['.claude/hooks/master-hook.sh', '.claude/hooks/hook-gate.sh',
  '.claude/hooks/hook-timeout-probe.sh', 'core/scripts/resolve-hq-root.sh',
  'core/scripts/lib/hook-adapter-core.sh', 'core/scripts/lib/trigger-fact-text.awk'];
function safePath(root, path) {
  if (isAbsolute(path) || path.includes('\\') || path.split('/').includes('..')) throw new Error('unsafe fixture path');
  return join(root, path);
}
function put(root, path, content) {
  const dest = safePath(root, path);
  mkdirSync(dirname(dest), { recursive: true });
  writeFileSync(dest, content);
}
const maxBuffer = 8 * 1024 * 1024;
// Bash's physical path of a slot directory never changes while the run lasts,
// so it is read once per slot instead of once per engine run.
const shellSlots = new Map();
function shellSlot(slot) {
  if (!shellSlots.has(slot)) {
    const shellPath = spawnSync('bash', ['-c', 'pwd -P'], {cwd: slot, encoding: 'utf8', env: {...process.env, BASH_ENV: '/dev/null'}});
    if (shellPath.status !== 0) throw new Error('Bash unavailable');
    shellSlots.set(slot, shellPath.stdout.trim());
  }
  return shellSlots.get(slot);
}
function execute(command, event, options) {
  return new Promise(done => {
    const out = [], err = [];
    let size = 0, error = null;
    const child = spawn('bash', ['-c', `exec ${command} ${quote(event)}`], {
      cwd: options.cwd, env: options.env, timeout: 30000, stdio: ['pipe', 'pipe', 'pipe'] });
    const collect = into => chunk => {
      size += chunk.length;
      if (size > maxBuffer) { error = error || 'ENOBUFS'; child.kill('SIGTERM'); return; }
      into.push(chunk);
    };
    child.stdout.on('data', collect(out));
    child.stderr.on('data', collect(err));
    child.stdin.on('error', () => {});
    child.on('error', e => { error = error || e.code || 'spawn'; });
    child.on('close', (status, signal) => done({ exit: status,
      stdout: Buffer.concat(out).toString('utf8'), stderr: Buffer.concat(err).toString('utf8'),
      error: error || signal || null }));
    child.stdin.end(options.input);
  });
}
// Each engine run gets a fresh fixture root <slot>/hq and a fresh TMPDIR
// <slot>/tmp, so concurrent slots share no files and engine B never sees
// temporary files engine A left behind.
export function runEngine(command, row, slot) {
  const root = join(slot, 'hq'), temp = join(slot, 'tmp');
  rmSync(root, { recursive: true, force: true });
  rmSync(temp, { recursive: true, force: true });
  mkdirSync(root, { recursive: true });
  mkdirSync(temp, { recursive: true });
  for (const file of helpers) {
    mkdirSync(dirname(join(root, file)), { recursive: true });
    const src = existsSync(join(source, file)) ? join(source, file)
      : join(source, 'core/scripts/tests/fixtures/us027-retired', file);
    copyFileSync(src, join(root, file));
  }
  put(root, 'core/core.yaml', 'version: synthetic\n');
  put(root, '.claude/hooks/hook-registry.json', JSON.stringify(row.registry));
  for (const [path, content] of Object.entries(row.files)) put(root, path, content);
  for (const groups of Object.values(row.registry.hooks)) for (const group of groups) for (const hook of group.hooks) {
    // Only dispatcher selection is under test here. Real hook bodies could
    // send messages or mutate a user's state; deterministic sentinels cannot.
    const output = JSON.stringify({hookSpecificOutput: {additionalContext: 'synthetic:' + hook.id}});
    put(root, hook.script, '#!/usr/bin/env bash\ncat >/dev/null\nprintf "%s\\n" ' + quote(output) + '\n');
  }
  mkdirSync(join(root, 'home'), { recursive: true });
  const shellRoot = shellSlot(slot) + '/hq';
  const env = Object.fromEntries(['PATH', 'SystemRoot', 'WINDIR', 'COMSPEC', 'PATHEXT', 'TMP', 'TEMP']
    .filter(key => process.env[key]).map(key => [key, process.env[key]]));
  Object.assign(env, row.env, { HOME: shellRoot + '/home', BASH_ENV: '/dev/null', HQ_ROOT: shellRoot,
    TMPDIR: shellSlot(slot) + '/tmp',
    HQ_HOOK_TIMEOUT_SENTRY: '0', HQ_HOOK_DEDUPE: '0', HQ_FLAG_HQ_ANYWHERE_RUNTIME: 'false', HQ_HARNESS: 'claude' });
  const input = JSON.stringify(row.payload).replaceAll('$FIXTURE', shellRoot);
  return execute(command, row.event, { cwd: root, env, input });
}
export function compare(a, b) {
  return !a.error && !b.error && a.exit === b.exit && a.stdout === b.stdout && a.stderr === b.stderr;
}
export function selectedCorrectly(row, result) {
  if (result.error || result.exit !== 0) return false;
  if (!row.matching) return result.stdout === '';
  try {
    return JSON.parse(result.stdout).hookSpecificOutput?.additionalContext === 'synthetic:' + row.hook_id;
  } catch { return false; }
}
export function diagnostic(row, kind) {
  // Never include output, errors, input text, command text or environment values.
  return JSON.stringify({hook_id: row.hook_id, rule: row.rule, entry: row.entry,
    runtime: row.runtime, payload_hash: payloadHash(row.payload), mismatch: kind});
}
async function checkRow(options, row, slot) {
  try {
    // Engines A and B run one after the other in the same slot, so both see
    // the same fixture path; only different cases run at the same time.
    const a = await runEngine(options['--engine-a'], row, slot);
    const b = await runEngine(options['--engine-b'], row, slot);
    if (!compare(a, b)) return 'engine';
    if (!selectedCorrectly(row, a) || !selectedCorrectly(row, b)) return 'selection';
    return '';
  } catch { return 'fixture'; }
}
export async function main(args) {
  const options = {};
  for (let i = 0; i < args.length; i += 2) {
    if (!['--engine-a','--engine-b','--corpus','--jobs'].includes(args[i]) || !args[i + 1]) throw new Error('invalid arguments');
    options[args[i]] = args[i + 1];
  }
  if (!options['--engine-a'] || !options['--engine-b']) throw new Error('both engines required');
  if (options['--jobs'] !== undefined && !/^[1-9][0-9]{0,2}$/.test(options['--jobs'])) throw new Error('invalid jobs');
  const corpus = JSON.parse(readFileSync(options['--corpus'] || join(here, 'corpus.json'), 'utf8'));
  if (corpus.schema_version !== 'hq-hook-corpus.v1' || !corpus.cases?.length) throw new Error('invalid corpus');
  const jobs = Math.min(corpus.cases.length, Number(options['--jobs'] || availableParallelism()));
  const tmp = realpathSync(mkdtempSync(join(tmpdir(), 'hq-differential-')));
  const kinds = new Array(corpus.cases.length);
  let next = 0;
  try {
    await Promise.all(Array.from({length: jobs}, async (_, n) => {
      const slot = join(tmp, String(n));
      mkdirSync(slot, { recursive: true });
      while (next < corpus.cases.length) {
        const index = next++;
        kinds[index] = await checkRow(options, corpus.cases[index], slot);
      }
    }));
  } finally { rmSync(tmp, { recursive: true, force: true }); }
  // Report in corpus order, whatever order the cases finished in.
  let mismatches = 0;
  corpus.cases.forEach((row, index) => {
    if (kinds[index]) { console.log(diagnostic(row, kinds[index])); mismatches++; }
  });
  console.log(JSON.stringify({cases: corpus.cases.length, mismatches}));
  return mismatches ? 1 : 0;
}
if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main(process.argv.slice(2)).then(code => { process.exitCode = code; }, () => {
    console.error('Differential runner failed: check arguments, dependencies and corpus schema (details redacted)'); process.exitCode = 2;
  });
}
