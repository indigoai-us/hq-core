#!/usr/bin/env node
// skill-inventory.mjs — read-only inventory of HQ skills and slash commands.
//
// One generated source feeds two outputs: the command reference page
// (core/docs/hq/COMMANDS.md) and the command palette data
// (core/docs/hq/commands.json). Each JSON skill entry carries the same field
// names as the desktop SkillEntry (name, description, scope, tags,
// searchTerms, invoke, skillUid) plus group, source, hash, and duplicates.
//
// Entry point: core/scripts/skill-inventory.sh (see --help there).
// The script only reads the tree. It writes nothing unless --out is given,
// and then only to that one path.

import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const GENERATED_BY = 'core/scripts/skill-inventory.sh';
const JSON_PATH = 'core/docs/hq/commands.json';
const MD_PATH = 'core/docs/hq/COMMANDS.md';
const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
const COLLISIONS_REL_PATH = path.join('core', 'settings', 'runtime-builtin-collisions.json');
const FALLBACK_COLLISIONS_PATH = path.resolve(SCRIPT_DIR, '..', 'settings', 'runtime-builtin-collisions.json');
export const DEFAULT_RUNTIMES = ['claude', 'codex', 'grok', 'antigravity'];

// Near-duplicate rule: Jaccard similarity of description token sets.
// Tokens are lowercase [a-z0-9]+ runs of 3+ characters minus STOPWORDS.
// A pair is flagged when both sets have at least NEAR_MIN_TOKENS tokens and
// the similarity is at least NEAR_THRESHOLD.
export const NEAR_THRESHOLD = 0.5;
export const NEAR_MIN_TOKENS = 4;
const STOPWORDS = new Set(
  ('the and for with from into that this then than when use uses using used ' +
    'run runs its are was were will can not any all one per via your you our ' +
    'also only each such over under out off before after through').split(' '),
);

// Job groups. A skill takes the first group whose keywords match a token of
// its name; when no name token matches, the first group whose keywords match
// a description token; otherwise "other". Order matters.
export const GROUPS = [
  ['session state', ['handoff', 'checkpoint', 'resume', 'resumework', 'startwork', 'journal', 'session', 'sessions', 'recover', 'pin', 'compact', 'conduct']],
  ['sync', ['sync', 'conflict', 'conflicts', 'update', 'promote', 'backmerge']],
  ['share', ['share', 'dm', 'broadcast', 'message', 'messages', 'invite', 'delegate', 'publish', 'slack', 'access', 'grant', 'grants']],
  ['ship', ['land', 'ship', 'deploy', 'release', 'execute', 'pipeline', 'review', 'quality', 'tdd', 'test', 'tests', 'merge', 'commit', 'worktree', 'investigate', 'diagnose', 'pr']],
  ['plan', ['plan', 'prd', 'brainstorm', 'strategize', 'ideate', 'idea', 'grill', 'grilling', 'architect', 'design', 'wayfinder', 'estimate', 'goals', 'tickets', 'roadmap']],
  ['capture', ['capture', 'learn', 'meeting', 'notes', 'signals', 'record', 'import', 'discover', 'ontology', 'knowledge', 'interview']],
];
const GROUP_ORDER = [...GROUPS.map((g) => g[0]), 'other'];

function usage() {
  return `Usage: skill-inventory.sh [--root <hq>] [--scope all|shipped] (--json|--markdown|--findings|--check) [--out <path>]

Read-only inventory of HQ skills and slash commands.

  --root <hq>     HQ root to scan (default: current directory)
  --scope S       all (default): .claude/skills, personal/skills,
                  companies/<slug>/skills, core/skills, core/packages,
                  packages, .claude/commands.
                  shipped: release-shipped sources only (.claude/skills
                  without personal:/company prefixes, core/skills,
                  core/packages, .claude/commands).
  --json          command palette data (${JSON_PATH})
  --markdown      command reference page grouped by job (${MD_PATH})
  --findings      duplicate report: exact dupes, drifted copies, near-dupes
  --check         exit 1 when the checked-in ${JSON_PATH} and ${MD_PATH}
                  under --root differ from a fresh shipped-scope render
  --out <path>    write the output to this one file instead of stdout
`;
}

function parseArgs(argv) {
  const o = { root: process.cwd(), scope: 'all', mode: '', out: '' };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    const need = () => {
      if (i + 1 >= argv.length) fail(`${a} requires a value`);
      return argv[++i];
    };
    if (a === '--root') o.root = need();
    else if (a === '--scope') o.scope = need();
    else if (a === '--out') o.out = need();
    else if (['--json', '--markdown', '--findings', '--check'].includes(a)) {
      if (o.mode) fail('choose one of --json, --markdown, --findings, --check');
      o.mode = a.slice(2);
    } else if (a === '-h' || a === '--help') {
      process.stdout.write(usage());
      process.exit(0);
    } else fail(`unknown argument: ${a}`);
  }
  if (!o.mode) fail('one of --json, --markdown, --findings, --check is required');
  if (!['all', 'shipped'].includes(o.scope)) fail(`--scope must be all or shipped`);
  if (o.mode === 'check' && o.out) fail('--check does not take --out');
  if (o.mode === 'check') o.scope = 'shipped';
  return o;
}

function fail(msg) {
  process.stderr.write(`skill-inventory: ${msg}\n\n${usage()}`);
  process.exit(64);
}

// ── Frontmatter ───────────────────────────────────────────────────────────

function unquote(v) {
  v = v.trim();
  if (v.length >= 2 && ((v[0] === '"' && v.endsWith('"')) || (v[0] === "'" && v.endsWith("'")))) {
    return v.slice(1, -1);
  }
  return v;
}

function inlineList(v) {
  const inner = v.trim().slice(1, -1).trim();
  if (!inner) return [];
  return inner.split(',').map(unquote).filter(Boolean);
}

// Minimal YAML subset: top-level scalars, quoted scalars, folded (>, >-) and
// literal (|, |-) blocks, inline [a, b] lists, "- item" block lists, and
// one-level nested flat string maps (e.g. agentskills.io `metadata:`).
export function parseFrontmatter(text) {
  const lines = text.split(/\r?\n/);
  if (lines[0] !== '---') return { front: {}, body: text };
  let end = lines.indexOf('---', 1);
  if (end < 0) return { front: {}, body: text };
  const front = {};
  const fm = lines.slice(1, end);
  for (let i = 0; i < fm.length; i++) {
    const m = /^([A-Za-z0-9_-]+):(.*)$/.exec(fm[i]);
    if (!m) continue;
    const key = m[1];
    const rest = m[2].trim();
    if (/^[>|][+-]?$/.test(rest)) {
      const block = [];
      while (i + 1 < fm.length && (/^\s/.test(fm[i + 1]) || fm[i + 1] === '')) block.push(fm[++i].trim());
      front[key] = rest[0] === '>' ? block.filter(Boolean).join(' ') : block.join('\n').trim();
    } else if (rest === '') {
      let nextIdx = i + 1;
      while (nextIdx < fm.length && fm[nextIdx].trim() === '') nextIdx++;
      if (nextIdx < fm.length && /^\s*-\s+/.test(fm[nextIdx])) {
        const items = [];
        while (i + 1 < fm.length && (/^\s*-\s+/.test(fm[i + 1]) || fm[i + 1].trim() === '')) {
          i++;
          if (/^\s*-\s+/.test(fm[i])) items.push(unquote(fm[i].replace(/^\s*-\s+/, '')));
        }
        front[key] = items.length ? items : '';
      } else if (nextIdx < fm.length && /^\s+[A-Za-z0-9_-]+:(.*)$/.test(fm[nextIdx])) {
        const map = {};
        while (i + 1 < fm.length && (/^\s/.test(fm[i + 1]) || fm[i + 1].trim() === '')) {
          i++;
          const nm = /^\s+([A-Za-z0-9_-]+):(.*)$/.exec(fm[i]);
          if (!nm) continue;
          const nKey = nm[1];
          const nRest = nm[2].trim();
          if (/^[>|][+-]?$/.test(nRest)) {
            const baseIndent = fm[i].match(/^(\s+)/)[1].length;
            const block = [];
            while (i + 1 < fm.length) {
              const next = fm[i + 1];
              if (next.trim() === '') {
                block.push('');
                i++;
                continue;
              }
              const ind = (next.match(/^(\s+)/) || ['', ''])[1].length;
              if (ind <= baseIndent) break;
              block.push(next.trim());
              i++;
            }
            map[nKey] = nRest[0] === '>' ? block.filter(Boolean).join(' ') : block.join('\n').trim();
          } else {
            map[nKey] = unquote(nRest);
          }
        }
        front[key] = map;
      } else {
        front[key] = '';
      }
    } else if (rest === '{}') {
      front[key] = {};
    } else if (rest.startsWith('[') && rest.endsWith(']')) {
      front[key] = inlineList(rest);
    } else {
      front[key] = unquote(rest);
    }
  }
  return { front, body: lines.slice(end + 1).join('\n') };
}

function firstParagraph(body) {
  const para = [];
  for (const raw of body.split(/\r?\n/)) {
    const line = raw.trim();
    if (!line) {
      if (para.length) break;
      continue;
    }
    if (line.startsWith('#')) {
      if (para.length) break;
      continue;
    }
    para.push(line);
  }
  return para.join(' ');
}

const asList = (v) => (Array.isArray(v) ? v : typeof v === 'string' && v ? [v] : []);
const dedupe = (xs) => xs.filter((x, i) => x && xs.indexOf(x) === i);
const csvList = (v) => {
  const parts = [];
  for (const item of asList(v)) {
    for (const part of String(item).split(',')) {
      const trimmed = part.trim();
      if (trimmed) parts.push(trimmed);
    }
  }
  return dedupe(parts);
};

// ── Collision registry & runtime compatibility ────────────────────────────

export function loadCollisionRegistry(root) {
  const localPath = path.join(root, COLLISIONS_REL_PATH);
  const filePath = isFile(localPath) ? localPath : isFile(FALLBACK_COLLISIONS_PATH) ? FALLBACK_COLLISIONS_PATH : null;
  if (!filePath) return { version: 1, runtimes: {} };
  const raw = JSON.parse(fs.readFileSync(filePath, 'utf8'));
  const runtimes = {};
  for (const [rt, cfg] of Object.entries(raw.runtimes || {})) {
    const key = rt.toLowerCase();
    runtimes[key] = {
      label: typeof cfg?.label === 'string' ? cfg.label : rt,
      version: typeof cfg?.version === 'string' ? cfg.version : null,
      commands: new Set(asList(cfg?.commands).map((c) => String(c).replace(/^\//, '').toLowerCase())),
    };
  }
  return { version: raw.version || 1, runtimes };
}

function parseDeclaredCollisions(raw, bareName) {
  const declared = new Map();
  for (const entry of csvList(raw)) {
    const idx = entry.indexOf(':');
    let runtime;
    let cmd;
    if (idx >= 0) {
      runtime = entry.slice(0, idx).trim().toLowerCase();
      cmd = entry.slice(idx + 1).trim().replace(/^\//, '').toLowerCase();
    } else {
      runtime = entry.toLowerCase();
      cmd = bareName.toLowerCase();
    }
    if (!runtime || !cmd) continue;
    declared.set(`${runtime}\0${cmd}`, { runtime, command: `/${cmd}` });
  }
  return declared;
}

function resolveRuntimeMetadata(front, invokeName, registry) {
  const bare = invokeName.slice(invokeName.lastIndexOf(':') + 1);
  const compatibility =
    typeof front.compatibility === 'string' && front.compatibility.trim() ? front.compatibility.trim() : null;
  const meta =
    front.metadata && typeof front.metadata === 'object' && !Array.isArray(front.metadata) ? front.metadata : {};

  const requires = csvList(meta.hq_requires);
  const rawRuntimes = csvList(meta.hq_runtimes).map((r) => r.toLowerCase());
  let runtimes;
  if (rawRuntimes.length > 0) {
    const expanded = [];
    for (const rt of rawRuntimes) {
      if (rt === 'all') expanded.push(...DEFAULT_RUNTIMES);
      else expanded.push(rt);
    }
    runtimes = dedupe(expanded);
  } else if (requires.some((req) => /^mcp__ccd_/i.test(req))) {
    runtimes = ['claude-desktop'];
  } else {
    runtimes = [...DEFAULT_RUNTIMES];
  }

  const declared = parseDeclaredCollisions(meta.hq_collisions, bare);
  const collisions = [];
  const seen = new Set();

  if (!invokeName.includes(':')) {
    const bareLower = bare.toLowerCase();
    for (const rt of Object.keys(registry.runtimes).sort()) {
      const cfg = registry.runtimes[rt];
      if (!cfg.commands.has(bareLower)) continue;
      const key = `${rt}\0${bareLower}`;
      seen.add(key);
      collisions.push({
        runtime: rt,
        version: cfg.version,
        command: `/${bare}`,
        declared: declared.has(key),
      });
    }
  }

  for (const [key, item] of declared.entries()) {
    if (seen.has(key)) continue;
    const cfg = registry.runtimes[item.runtime];
    collisions.push({
      runtime: item.runtime,
      version: cfg ? cfg.version : null,
      command: item.command,
      declared: true,
    });
  }

  collisions.sort((a, b) => a.runtime.localeCompare(b.runtime) || a.command.localeCompare(b.command));

  return { compatibility, runtimes, requires, collisions };
}

// ── Discovery ─────────────────────────────────────────────────────────────

function isDir(p) {
  try {
    return fs.statSync(p).isDirectory();
  } catch {
    return false;
  }
}

function isFile(p) {
  try {
    return fs.statSync(p).isFile();
  } catch {
    return false;
  }
}

function listDirs(p) {
  if (!isDir(p)) return [];
  return fs
    .readdirSync(p)
    .filter((n) => !n.startsWith('.') && !n.startsWith('_') && !/sync-conflict/i.test(n) && isDir(path.join(p, n)))
    .sort();
}

export function manifestSlugs(root) {
  const file = path.join(root, 'companies', 'manifest.yaml');
  if (!isFile(file)) return new Set();
  const slugs = new Set();
  let inside = false;
  for (const line of fs.readFileSync(file, 'utf8').split(/\r?\n/)) {
    if (/^companies:\s*$/.test(line)) {
      inside = true;
      continue;
    }
    if (inside && /^\S/.test(line) && !line.startsWith('#')) inside = false;
    const m = inside && /^ {2}([A-Za-z0-9_.-]+):\s*(#.*)?$/.exec(line);
    if (m) slugs.add(m[1]);
  }
  return slugs;
}

// Same rule as the desktop scope_for_dir: no prefix → core, personal: →
// personal, a manifest company slug → company:<slug>, anything else → package.
function scopeFor(dirName, slugs) {
  const idx = dirName.indexOf(':');
  if (idx < 0) return 'core';
  const prefix = dirName.slice(0, idx);
  if (prefix === 'personal') return 'personal';
  if (slugs.has(prefix)) return `company:${prefix}`;
  return 'package';
}

function makeEntry(root, file, invokeName, scope, kind, registry) {
  const raw = fs.readFileSync(file);
  const { front, body } = parseFrontmatter(raw.toString('utf8'));
  const bare = invokeName.slice(invokeName.lastIndexOf(':') + 1);
  const name = (typeof front.name === 'string' && front.name.trim()) || bare;
  const description = (typeof front.description === 'string' && front.description.trim()) || firstParagraph(body);
  const uid = typeof front.skill_uid === 'string' ? front.skill_uid.trim() : '';
  const { compatibility, runtimes, requires, collisions } = resolveRuntimeMetadata(front, invokeName, registry);
  return {
    name,
    description,
    scope,
    tags: dedupe(asList(front.tags).map(String)),
    searchTerms: dedupe(asList(front.triggers).map(String)),
    invoke: `/${invokeName}`,
    skillUid: uid || null,
    group: groupFor(name, description),
    source: path.relative(root, file).split(path.sep).join('/'),
    hash: `sha256:${createHash('sha256').update(raw).digest('hex')}`,
    duplicates: { exact: [], drifted: [], near: [] },
    compatibility,
    runtimes,
    requires,
    collisions,
    kind,
  };
}

export function discover(root, scopeMode) {
  const slugs = manifestSlugs(root);
  const registry = loadCollisionRegistry(root);
  const shipped = scopeMode === 'shipped';
  const skills = [];
  const add = (file, invokeName, scope) => {
    if (isFile(file)) skills.push(makeEntry(root, file, invokeName, scope, 'skill', registry));
  };

  for (const dir of listDirs(path.join(root, '.claude', 'skills'))) {
    const scope = scopeFor(dir, slugs);
    if (shipped && (scope === 'personal' || scope.startsWith('company:'))) continue;
    add(path.join(root, '.claude', 'skills', dir, 'SKILL.md'), dir, scope);
  }
  for (const dir of listDirs(path.join(root, 'core', 'skills'))) {
    add(path.join(root, 'core', 'skills', dir, 'SKILL.md'), `core:${dir}`, 'package');
  }
  for (const base of shipped ? [['core', 'packages']] : [['core', 'packages'], ['packages']]) {
    for (const pkg of listDirs(path.join(root, ...base))) {
      for (const dir of listDirs(path.join(root, ...base, pkg, 'skills'))) {
        add(path.join(root, ...base, pkg, 'skills', dir, 'SKILL.md'), `${pkg}:${dir}`, 'package');
      }
    }
  }
  if (!shipped) {
    for (const dir of listDirs(path.join(root, 'personal', 'skills'))) {
      add(path.join(root, 'personal', 'skills', dir, 'SKILL.md'), `personal:${dir}`, 'personal');
    }
    for (const slug of listDirs(path.join(root, 'companies'))) {
      for (const dir of listDirs(path.join(root, 'companies', slug, 'skills'))) {
        add(path.join(root, 'companies', slug, 'skills', dir, 'SKILL.md'), `${slug}:${dir}`, `company:${slug}`);
      }
    }
  }

  const commands = [];
  const cmdDir = path.join(root, '.claude', 'commands');
  if (isDir(cmdDir)) {
    for (const f of fs.readdirSync(cmdDir).filter((n) => n.endsWith('.md') && !n.startsWith('.')).sort()) {
      const stem = f.slice(0, -3);
      const scope = scopeFor(stem, slugs);
      if (shipped && (scope === 'personal' || scope.startsWith('company:'))) continue;
      commands.push(makeEntry(root, path.join(cmdDir, f), stem, scope, 'command', registry));
    }
  }
  return { skills, commands };
}

// ── Grouping ──────────────────────────────────────────────────────────────

const words = (s) => (s.toLowerCase().match(/[a-z0-9]+/g) || []);

export function groupFor(name, description) {
  for (const source of [words(name), words(description)]) {
    const set = new Set(source);
    for (const [group, keys] of GROUPS) if (keys.some((k) => set.has(k))) return group;
  }
  return 'other';
}

// ── Duplicates ────────────────────────────────────────────────────────────

export function tokens(s) {
  return new Set(words(s).filter((w) => w.length >= 3 && !STOPWORDS.has(w)));
}

export function jaccard(a, b) {
  let inter = 0;
  for (const t of a) if (b.has(t)) inter++;
  const union = a.size + b.size - inter;
  return union ? inter / union : 0;
}

// Copies of one skill under the same invoke with identical bytes (for example
// a personal/skills source and its .claude/skills/personal:x mirror) collapse
// to one entry before name matching; if the bytes differ they are reported as
// a drifted copy.
export function analyze(entries) {
  const seen = new Set();
  const distinct = [];
  for (const e of entries) {
    const key = `${e.invoke}\0${e.hash}`;
    if (!seen.has(key)) distinct.push(e);
    seen.add(key);
  }
  const logical = [];
  const invokes = new Set();
  for (const e of distinct) {
    if (!invokes.has(e.invoke)) logical.push(e);
    invokes.add(e.invoke);
  }

  const byName = new Map();
  for (const e of distinct) {
    const key = e.name.toLowerCase();
    if (!byName.has(key)) byName.set(key, []);
    byName.get(key).push(e);
  }

  const exactDuplicates = [];
  const driftedCopies = [];
  for (const [name, list] of [...byName].sort((a, b) => a[0].localeCompare(b[0]))) {
    if (list.length < 2) continue;
    const ref = (e) => ({ invoke: e.invoke, source: e.source, hash: e.hash });
    const hashes = new Set(list.map((e) => e.hash));
    if (hashes.size === 1) exactDuplicates.push({ name, hash: list[0].hash, entries: list.map(ref) });
    else driftedCopies.push({ name, entries: list.map(ref) });
  }

  const nearDuplicates = [];
  const tok = logical.map((e) => tokens(e.description));
  for (let i = 0; i < logical.length; i++) {
    for (let j = i + 1; j < logical.length; j++) {
      const a = logical[i];
      const b = logical[j];
      if (a.name.toLowerCase() === b.name.toLowerCase()) continue;
      if (tok[i].size < NEAR_MIN_TOKENS || tok[j].size < NEAR_MIN_TOKENS) continue;
      const score = jaccard(tok[i], tok[j]);
      if (score >= NEAR_THRESHOLD) {
        nearDuplicates.push({ a: a.invoke, b: b.invoke, score: Math.round(score * 1000) / 1000 });
      }
    }
  }
  nearDuplicates.sort((x, y) => y.score - x.score || x.a.localeCompare(y.a) || x.b.localeCompare(y.b));

  for (const e of entries) {
    const same = byName.get(e.name.toLowerCase()).filter((o) => o.invoke !== e.invoke || o.hash !== e.hash);
    e.duplicates = {
      exact: same.filter((o) => o.hash === e.hash).map((o) => o.source),
      drifted: same.filter((o) => o.hash !== e.hash).map((o) => o.source),
      near: nearDuplicates
        .filter((n) => n.a === e.invoke || n.b === e.invoke)
        .map((n) => ({ invoke: n.a === e.invoke ? n.b : n.a, score: n.score })),
    };
  }

  return {
    rule: {
      exactDuplicates: 'same name (case-insensitive), identical SKILL.md bytes, different source path',
      driftedCopies: 'same name (case-insensitive), different SKILL.md bytes',
      nearDuplicates: `different names, description token Jaccard >= ${NEAR_THRESHOLD} (tokens: lowercase [a-z0-9]+ of 3+ chars minus stopwords; both sets >= ${NEAR_MIN_TOKENS} tokens)`,
    },
    counts: {
      exactDuplicates: exactDuplicates.length,
      driftedCopies: driftedCopies.length,
      nearDuplicates: nearDuplicates.length,
    },
    exactDuplicates,
    driftedCopies,
    nearDuplicates,
  };
}

// ── Render ────────────────────────────────────────────────────────────────

export function build(root, scopeMode) {
  const { skills, commands } = discover(root, scopeMode);
  const findings = analyze([...skills, ...commands]);
  const strip = (e) => {
    const { kind, ...rest } = e;
    void kind;
    return rest;
  };
  return {
    version: 1,
    generatedBy: GENERATED_BY,
    scope: scopeMode,
    skills: skills.map(strip),
    commands: commands.map(strip),
    findings,
  };
}

export function renderJson(doc) {
  return `${JSON.stringify(doc, null, 2)}\n`;
}

const cell = (s) => String(s).replace(/\\/g, '\\\\').replace(/\|/g, '\\|').replace(/\s+/g, ' ').trim();

function formatCompatibility(e) {
  const rts = Array.isArray(e.runtimes) ? e.runtimes : DEFAULT_RUNTIMES;
  let base;
  if (rts.length === DEFAULT_RUNTIMES.length && DEFAULT_RUNTIMES.every((r) => rts.includes(r))) {
    base = 'All runtimes';
  } else if (rts.length === 1 && rts[0] === 'claude-desktop') {
    base = 'Claude Desktop only';
  } else {
    base = rts.join(', ');
  }
  if (Array.isArray(e.requires) && e.requires.length > 0) {
    base += ` (${e.requires.map((r) => `\`${r}\``).join(', ')})`;
  }
  if (Array.isArray(e.collisions) && e.collisions.length > 0) {
    base += `; collides: ${e.collisions.map((c) => c.runtime).join(', ')}`;
  }
  return base;
}

export function renderMarkdown(doc) {
  const out = [];
  out.push('# HQ Commands');
  out.push('');
  out.push(`<!-- Generated by ${GENERATED_BY} --markdown --scope ${doc.scope}. Do not edit by hand. -->`);
  out.push('');
  out.push('Every release-shipped HQ skill and slash command, grouped by the job it does.');
  out.push(`The same data is published as [commands.json](commands.json) for the desktop command palette.`);
  out.push('Runtime compatibility and built-in slash collision rules are documented in [CROSS-RUNTIME-COMMANDS.md](CROSS-RUNTIME-COMMANDS.md).');
  out.push('Regenerate both files with `bash core/scripts/skill-inventory.sh --json --scope shipped --out core/docs/hq/commands.json`');
  out.push('and `bash core/scripts/skill-inventory.sh --markdown --scope shipped --out core/docs/hq/COMMANDS.md`.');
  out.push('');
  out.push('Grouping rule: a skill takes the first group below whose keywords match a word in its name;');
  out.push('if none match, the first group whose keywords match a word in its description; otherwise "other".');
  out.push('');
  for (const [g, keys] of GROUPS) out.push(`- **${g}**: ${keys.join(', ')}`);
  out.push('');
  const all = [...doc.skills, ...doc.commands];
  for (const g of GROUP_ORDER) {
    const rows = all.filter((e) => e.group === g).sort((a, b) => a.invoke.localeCompare(b.invoke));
    if (!rows.length) continue;
    out.push(`## ${g[0].toUpperCase()}${g.slice(1)}`);
    out.push('');
    out.push('| Command | Scope | Compatibility | Description |');
    out.push('| --- | --- | --- | --- |');
    for (const e of rows) {
      out.push(`| \`${e.invoke}\` | ${e.scope} | ${cell(formatCompatibility(e))} | ${cell(e.description) || '—'} |`);
    }
    out.push('');
  }
  const colliding = all
    .filter((e) => Array.isArray(e.collisions) && e.collisions.length > 0)
    .sort((a, b) => a.invoke.localeCompare(b.invoke));
  out.push('## Built-in slash collisions');
  out.push('');
  if (!colliding.length) {
    out.push('- None detected.');
  } else {
    for (const e of colliding) {
      const notes = e.collisions.map((c) => {
        const ver = c.version ? ` ${c.version}` : '';
        return `${c.runtime}${ver} (\`${c.command}\`, ${c.declared ? 'declared' : 'undeclared'})`;
      });
      out.push(`- \`${e.invoke}\`: ${notes.join('; ')}`);
    }
  }
  out.push('');
  const c = doc.findings.counts;
  out.push('## Duplicate findings');
  out.push('');
  out.push(`- Exact duplicates (${doc.findings.rule.exactDuplicates}): ${c.exactDuplicates}`);
  out.push(`- Drifted copies (${doc.findings.rule.driftedCopies}): ${c.driftedCopies}`);
  out.push(`- Near-duplicate descriptions (${doc.findings.rule.nearDuplicates}): ${c.nearDuplicates}`);
  out.push('');
  out.push('Details are in `findings` in commands.json, or run `bash core/scripts/skill-inventory.sh --findings`.');
  out.push('');
  return out.join('\n');
}

export function renderFindings(doc) {
  const f = doc.findings;
  const out = [];
  out.push(`Skills: ${doc.skills.length}  Commands: ${doc.commands.length}  Scope: ${doc.scope}`);
  out.push(`Exact duplicates: ${f.counts.exactDuplicates}`);
  for (const d of f.exactDuplicates) out.push(`  ${d.name}: ${d.entries.map((e) => e.source).join(', ')}`);
  out.push(`Drifted copies: ${f.counts.driftedCopies}`);
  for (const d of f.driftedCopies) out.push(`  ${d.name}: ${d.entries.map((e) => e.source).join(', ')}`);
  out.push(`Near-duplicate descriptions: ${f.counts.nearDuplicates}`);
  for (const n of f.nearDuplicates) out.push(`  ${n.a} ~ ${n.b} (${n.score})`);
  return `${out.join('\n')}\n`;
}

function main() {
  const o = parseArgs(process.argv.slice(2));
  if (!isDir(o.root)) fail(`--root is not a directory: ${o.root}`);
  const root = fs.realpathSync(o.root);
  const doc = build(root, o.scope);

  if (o.mode === 'check') {
    const stale = [];
    for (const [rel, want] of [
      [JSON_PATH, renderJson(doc)],
      [MD_PATH, renderMarkdown(doc)],
    ]) {
      const file = path.join(root, rel);
      const have = isFile(file) ? fs.readFileSync(file, 'utf8') : null;
      if (have !== want) stale.push(rel);
    }
    if (stale.length) {
      process.stderr.write(
        `skill-inventory: stale generated files: ${stale.join(', ')}\n` +
          'Regenerate with --json/--markdown --scope shipped --out <file>.\n',
      );
      process.exit(1);
    }
    process.stdout.write('skill-inventory: generated files are current\n');
    return;
  }

  const text = o.mode === 'json' ? renderJson(doc) : o.mode === 'markdown' ? renderMarkdown(doc) : renderFindings(doc);
  if (o.out) fs.writeFileSync(o.out, text);
  else process.stdout.write(text);
}

main();
