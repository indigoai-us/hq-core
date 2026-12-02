#!/usr/bin/env node
// Copy Claude desktop session records between accounts on one Mac.
//
// Used by the restart-sessions skill. Shipped as a file so the skill never runs
// inline interpreter blocks (the scope hook rejects their globs).
//
// Subcommands:
//   scan    [--root DIR]                     list account/org folders with counts
//   list    --src DIR                        list sessions (date, state, title)
//   copy    --src DIR --dst DIR [--only open|archived|all] [--ids a,b] [--projects DIR]
//   presets --src-account ID --dst-account ID [--file PATH]
//
// Prints titles, ids, dates and folder paths only, never whole records.
// Copy only: nothing in the source folder is changed.
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const HOME = os.homedir();
const DEFAULT_ROOT = path.join(HOME, 'Library', 'Application Support', 'Claude', 'claude-code-sessions');
const DEFAULT_PRESETS = path.join(HOME, 'Library', 'Application Support', 'Claude', 'ccd-session-presets.json');
const DEFAULT_PROJECTS = path.join(HOME, '.claude', 'projects');

const USAGE = `usage: restart-sessions.mjs {scan,list,copy,presets} ...

  scan    [--root DIR]                     list account/org folders with counts
  list    --src DIR                        list sessions (date, state, title)
  copy    --src DIR --dst DIR [--only open|archived|all] [--ids a,b] [--projects DIR]
  presets --src-account ID --dst-account ID [--file PATH]

Prints titles, ids, dates and folder paths only, never whole records.
Copy only: nothing in the source folder is changed.`;

function usageError(msg) {
  process.stderr.write(`${USAGE}\nrestart-sessions.mjs: error: ${msg}\n`);
  process.exit(2);
}

// os.path.join semantics: no normalization, so printed paths match the input.
function pjoin(...parts) {
  let out = '';
  for (const part of parts) {
    if (part.startsWith('/')) out = part;
    else if (out === '' || out.endsWith('/')) out += part;
    else out += '/' + part;
  }
  return out;
}

const load = (p) => JSON.parse(fs.readFileSync(p, 'utf8'));
const exists = (p) => fs.existsSync(p);
const isDir = (p) => { try { return fs.statSync(p).isDirectory(); } catch { return false; } };
const byName = (a, b) => (a < b ? -1 : a > b ? 1 : 0);

// Visible (non-dot) entries of a folder, sorted, like a shell glob `*`.
function visible(dir) {
  try { return fs.readdirSync(dir).filter((n) => !n.startsWith('.')).sort(byName); } catch { return []; }
}

// String forms that match the Python script's print output.
function pyStr(v) {
  if (v === null || v === undefined) return 'None';
  if (v === true) return 'True';
  if (v === false) return 'False';
  return String(v);
}
function pyRepr(s) {
  const q = s.includes("'") && !s.includes('"') ? '"' : "'";
  let out = q;
  for (const ch of s) {
    const c = ch.codePointAt(0);
    if (ch === '\\') out += '\\\\';
    else if (ch === q) out += '\\' + q;
    else if (ch === '\n') out += '\\n';
    else if (ch === '\r') out += '\\r';
    else if (ch === '\t') out += '\\t';
    else if (c < 0x20 || c === 0x7f) out += '\\x' + c.toString(16).padStart(2, '0');
    else out += ch;
  }
  return out + q;
}
// json.dump with ensure_ascii; compact uses (",", ":"), otherwise (", ", ": ").
function pyJson(v, compact) {
  const [comma, colon] = compact ? [',', ':'] : [', ', ': '];
  const str = (s) => JSON.stringify(s).replace(/[\u007f-￿]/g, (c) => '\\u' + c.charCodeAt(0).toString(16).padStart(4, '0'));
  const enc = (x) => {
    if (x === null || x === undefined) return 'null';
    if (Array.isArray(x)) return '[' + x.map(enc).join(comma) + ']';
    if (typeof x === 'object') return '{' + Object.keys(x).map((k) => str(k) + colon + enc(x[k])).join(comma) + '}';
    if (typeof x === 'string') return str(x);
    return JSON.stringify(x);
  };
  return enc(v);
}
function writeAtomic(file, text) {
  const tmp = file + '.tmp';
  fs.writeFileSync(tmp, text);
  fs.renameSync(tmp, file);
}

function records(folder) {
  return visible(folder)
    .filter((n) => n.startsWith('local_') && n.endsWith('.json'))
    .map((n) => pjoin(folder, n));
}

function archivedIds(folder) {
  const idx = pjoin(folder, 'archived-sessions.idx');
  if (!exists(idx)) return new Set();
  return new Set(load(idx).archived || []);
}

function describe(folder) {
  const arch = archivedIds(folder);
  const out = [];
  for (const p of records(folder)) {
    const file = path.basename(p);
    const name = file.slice(0, -'.json'.length);
    let d;
    try { d = load(p); } catch { continue; }
    out.push({
      file,
      title: d.title || '',
      last: d.lastActivityAt || 0,
      archived: Boolean(d.isArchived) || arch.has(name),
    });
  }
  out.sort((a, b) => (a.last < b.last ? 1 : a.last > b.last ? -1 : 0));
  return out;
}

function cmdScan(a) {
  const folders = [];
  for (const acct of visible(a.root)) {
    for (const org of visible(pjoin(a.root, acct))) folders.push(pjoin(a.root, acct, org));
  }
  for (const folder of folders.sort(byName)) {
    if (!isDir(folder)) continue;
    const rows = describe(folder);
    if (!rows.length) continue;
    const openN = rows.filter((r) => !r.archived).length;
    console.log(`${folder}\ttotal=${rows.length}\topen=${openN}\tnewest=${pyStr(rows[0].last)}\t${pyStr(rows[0].title)}`);
  }
  return 0;
}

function cmdList(a) {
  for (const r of describe(a.src)) {
    console.log(`${pyStr(r.last)}\t${r.archived ? 'archived' : 'open'}\t${r.file}\t${pyStr(r.title)}`);
  }
  return 0;
}

function select(a) {
  let rows = describe(a.src);
  if (a.only === 'open') rows = rows.filter((r) => !r.archived);
  else if (a.only === 'archived') rows = rows.filter((r) => r.archived);
  if (a.ids) {
    const want = new Set(a.ids.split(',').filter((i) => i.trim()).map((i) => {
      const t = i.trim();
      return t.endsWith('.json') ? t.slice(0, -'.json'.length) : t;
    }));
    rows = rows.filter((r) => want.has(r.file.slice(0, -'.json'.length)));
  }
  return rows;
}

function hasConversation(projects, cli) {
  return visible(projects).some((d) => exists(pjoin(projects, d, cli + '.jsonl')));
}

function cmdCopy(a) {
  const { src, dst } = a;
  if (!isDir(src) || !isDir(dst)) {
    process.stderr.write('source or destination folder missing\n');
    return 2;
  }
  const names = select(a).map((r) => r.file);
  let copied = 0, skipped = 0, bad = 0, missing = 0;
  for (const n of names) {
    const dp = pjoin(dst, n);
    if (exists(dp)) { skipped += 1; continue; }
    const sp = pjoin(src, n);
    fs.copyFileSync(sp, dp);
    const st = fs.statSync(sp);
    fs.chmodSync(dp, st.mode & 0o7777);
    fs.utimesSync(dp, st.atime, st.mtime);
    copied += 1;
  }
  const picked = new Set(names.map((n) => n.slice(0, -'.json'.length)));
  const srcArch = [...archivedIds(src)].filter((i) => picked.has(i));
  if (srcArch.length) {
    const di = pjoin(dst, 'archived-sessions.idx');
    const cur = exists(di) ? load(di) : { v: 1, archived: [] };
    cur.archived = [...new Set([...(cur.archived || []), ...srcArch])].sort(byName);
    writeAtomic(di, pyJson(cur, true));
  }
  const sha = (p) => crypto.createHash('sha256').update(fs.readFileSync(p)).digest('hex');
  for (const n of names) {
    const sp = pjoin(src, n);
    const dp = pjoin(dst, n);
    if (sha(sp) !== sha(dp)) bad += 1;
    const rec = load(dp);
    const c = rec.cliSessionId;
    if (c && !hasConversation(a.projects, c)) {
      missing += 1;
      console.log('no conversation file:', pyStr(rec.title));
    }
  }
  console.log(`copied ${copied} already there ${skipped} differ from source ${bad} missing conversation ${missing}`);
  return 0;
}

function cmdPresets(a) {
  if (!exists(a.file)) {
    console.log('no presets file; skipped');
    return 0;
  }
  const p = load(a.file);
  p.byAccount ??= {};
  const b = p.byAccount;
  const o = b[a.src_account] || {};
  b[a.dst_account] ??= {};
  const n = b[a.dst_account];
  n.presets ??= [];
  n.builtIns ??= {};
  const have = new Set([...n.presets.map((x) => x.id), ...n.presets.map((x) => x.name)]);
  const added = (o.presets || []).filter((x) => !have.has(x.id) && !have.has(x.name));
  n.presets.push(...JSON.parse(JSON.stringify(added)));
  for (const [k, v] of Object.entries(o.builtIns || {})) {
    if (!(k in n.builtIns)) n.builtIns[k] = JSON.parse(JSON.stringify(v));
  }
  writeAtomic(a.file, pyJson(p, false));
  console.log('presets added:', '[' + added.map((x) => pyRepr(pyStr(x.name))).join(', ') + ']');
  return 0;
}

const SPECS = {
  scan: { fn: cmdScan, opts: { root: { def: DEFAULT_ROOT } } },
  list: { fn: cmdList, opts: { src: { req: true } } },
  copy: {
    fn: cmdCopy,
    opts: {
      src: { req: true },
      dst: { req: true },
      projects: { def: DEFAULT_PROJECTS },
      only: { def: 'open', choices: ['open', 'archived', 'all'] },
      ids: { def: '' },
    },
  },
  presets: {
    fn: cmdPresets,
    opts: { 'src-account': { req: true }, 'dst-account': { req: true }, file: { def: DEFAULT_PRESETS } },
  },
};

function parse(argv) {
  if (!argv.length) usageError('the following arguments are required: cmd');
  if (argv[0] === '-h' || argv[0] === '--help') { console.log(USAGE); process.exit(0); }
  const spec = SPECS[argv[0]];
  if (!spec) usageError(`argument cmd: invalid choice: '${argv[0]}' (choose from 'scan', 'list', 'copy', 'presets')`);
  const names = Object.keys(spec.opts);
  const vals = {};
  const extra = [];
  for (let i = 1; i < argv.length; i++) {
    const tok = argv[i];
    if (tok === '-h' || tok === '--help') { console.log(USAGE); process.exit(0); }
    if (!tok.startsWith('--')) { extra.push(tok); continue; }
    const eq = tok.indexOf('=');
    const key = tok.slice(2, eq === -1 ? undefined : eq);
    let name = names.includes(key) ? key : null;
    if (!name) {
      const hits = names.filter((n) => n.startsWith(key));
      if (hits.length > 1) usageError(`ambiguous option: --${key} could match ${hits.map((h) => '--' + h).join(', ')}`);
      if (hits.length === 1) name = hits[0];
    }
    if (!name) { extra.push(tok); continue; }
    let val;
    if (eq !== -1) val = tok.slice(eq + 1);
    else if (i + 1 < argv.length && !(argv[i + 1].startsWith('-') && argv[i + 1] !== '-')) val = argv[++i];
    else usageError(`argument --${name}: expected one argument`);
    const ch = spec.opts[name].choices;
    if (ch && !ch.includes(val)) {
      usageError(`argument --${name}: invalid choice: '${val}' (choose from ${ch.map((c) => `'${c}'`).join(', ')})`);
    }
    vals[name] = val;
  }
  const missingReq = names.filter((n) => spec.opts[n].req && !(n in vals));
  if (missingReq.length) usageError(`the following arguments are required: ${missingReq.map((n) => '--' + n).join(', ')}`);
  if (extra.length) usageError(`unrecognized arguments: ${extra.join(' ')}`);
  const a = {};
  for (const n of names) a[n.replace(/-/g, '_')] = n in vals ? vals[n] : spec.opts[n].def;
  return { fn: spec.fn, a };
}

const { fn, a } = parse(process.argv.slice(2));
process.exitCode = fn(a);
