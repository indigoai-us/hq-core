#!/usr/bin/env node
// US-044 install migration: safely rewrite unambiguous by-path shell calls to
// deleted core/scripts/<name>.sh helpers under personal/ and companies/*/ to
// `hq core <command>`, and report any form that cannot be rewritten safely as
// "needs manual change".
//
// Usage:
//   node core/scripts/migrate-retired-core-callers.mjs --check [--root <hq>]
//   node core/scripts/migrate-retired-core-callers.mjs --apply [--root <hq>] [--backup-dir <dir>]
//
// --check prints each planned rewrite (`would rewrite <rel>:<line>: ...`) and
//         each form that cannot be rewritten safely
//         (`needs manual change <rel>:<line>: ...`). Exits 1 if any rewrite or
//         manual change is needed, 0 only when both counts are 0.
// --apply backs up each file before changing it (default:
//         ~/.hq/backups/update-hq-retired-core-callers-<UTC>/), rewrites only
//         safe forms atomically, prints `backup: <dir>`, prints any remaining
//         `needs manual change` lines, and exits 0 on success (1 on write/backup
//         error).
//
// Scope: scans ONLY shell files (`.sh`, `.bash`, and extensionless files with a
// `sh`/`bash` shebang) under `personal/` and `companies/*/`. Never touches
// `.js`/`.mjs`/`.cjs`/`.ts`, markdown, docs, knowledge notes, threads, journal,
// meetings, workspace, history, symlinks, paths escaping the physical HQ root,
// binary files, or non-UTF-8 files.

import {
  chmodSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, extname, join, relative, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";

// Retired US-044 core/scripts/*.sh entries and their native `hq core` targets.
// `live` commands accept `--hq-root`; `cwd` commands derive root from cwd / args.
export const RETIRED_CALLERS = Object.freeze({
  "archive-old-threads.sh": { command: "archive-old-threads", root: "live" },
  "audit-log.sh": { command: "audit-log", root: "live" },
  "clean-worktree-reconcile-handoff.sh": { command: "clean-worktree-reconcile-handoff", root: "cwd" },
  "codex-skill-bridge.sh": { command: "codex-skill-bridge", root: "live" },
  "detect-stale-core-policy-mirror.sh": { command: "detect-stale-core-policy-mirror", root: "live" },
  "generate-workers-registry.sh": { command: "generate-workers-registry", root: "live" },
  "git-pack-extension-check.sh": { command: "git-pack-extension-check", root: "cwd" },
  "hq-dm-bind.sh": { command: "dm-bind", root: "live" },
  "hq-job-notify.sh": { command: "job notify", root: "live" },
  "hq-job-run.sh": { command: "job run", root: "live" },
  "hq-pin.sh": { command: "pin", root: "live" },
  "hq-status-summary.sh": { command: "hq-status-summary", root: "cwd" },
  "ontology-readme-drift.sh": { command: "ontology-readme-drift", root: "live" },
  "policy-age-report.sh": { command: "policy age-report", root: "live" },
  "qmd-reindex-after-sync.sh": { command: "qmd-reindex-after-sync", root: "cwd" },
  "read-policy-frontmatter.sh": { command: "policy frontmatter", root: "cwd" },
  "rebuild-all-indexes.sh": { command: "rebuild-index all", root: "live" },
  "rebuild-company-knowledge-index.sh": { command: "rebuild-index company-knowledge", root: "live" },
  "rebuild-orchestrator-index.sh": { command: "rebuild-index orchestrator", root: "live" },
  "rebuild-social-drafts-index.sh": { command: "rebuild-index social-drafts", root: "live" },
  "rebuild-threads-index.sh": { command: "rebuild-index threads", root: "live" },
  "scan-packages.sh": { command: "scan-packages", root: "live" },
  "token-usage-report.sh": { command: "token-usage-report", root: "cwd" },
});

const escapeRegExp = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
const RETIRED_NAMES = Object.keys(RETIRED_CALLERS);
const NAME = `(${RETIRED_NAMES.map(escapeRegExp).join("|")})`;
const END = String.raw`(?=$|[\s;&|)\x60])`;
const SHELL_EXTS = new Set([".sh", ".bash"]);
const SHELL_SHEBANG_RE = /^#![ \t]*(?:\/usr\/bin\/env[ \t]+(?:-S[ \t]+)?(?:ba)?sh(?=[ \t\r\n]|$)|(?:\/usr)?\/bin\/(?:ba)?sh(?=[ \t\r\n]|$))/;
const SKIP_DIRS = new Set([
  ".git",
  "node_modules",
  "repos",
  "tests",
  "__tests__",
  "fixtures",
  "__fixtures__",
  "_archive",
  "knowledge",
  "docs",
  "threads",
  "journal",
  "meetings",
  "workspace",
]);
const MAX_FILE_BYTES = 2 * 1024 * 1024;
const UTF8_DECODER = new TextDecoder("utf-8", { fatal: true });

// Broad catch-all for any remaining mention of a retired core/scripts/<name>.sh
// on a shell code line (excluding longer filenames such as `<name>.sh.bak`).
const RETIRED_MENTION_RE = new RegExp(
  String.raw`(?:^|[^A-Za-z0-9_.-])(?:[^\s"'\x60;|&()]*\/)?core\/scripts\/(?<helper>${NAME})(?=$|[^A-Za-z0-9_.-])`,
  "g",
);

// Unambiguous shell invocation forms that are safe to rewrite automatically.
const FORMS = [
  {
    // Standalone single-condition existence guard:
    //   [[ -f core/scripts/x.sh ]]   [ -x "$HQ_ROOT/core/scripts/x.sh" ]   [[ -r ./core/scripts/x.sh ]]
    // Compound guards (`&&`, `||`, `-a`, `-o`), negated guards (`!`), `$HOME`,
    // and `${VAR:-...}` do not match and are reported as needing manual change.
    name: "file-guard",
    regex: new RegExp(
      String.raw`(?<lead>^|[\s;&|(])(?:\[\[\s+-[efrx]\s+(?<open1>"?)(?:(?:\$\{(?<varBrace1>[A-Za-z_][A-Za-z0-9_]*)\}|\$(?<varBare1>[A-Za-z_][A-Za-z0-9_]*))(?<mid1>"?)\/)?(?:\.\/)?core\/scripts\/(?<helper1>${NAME})(?<close1>"?)\s+\]\]|\[\s+-[efrx]\s+(?<open2>"?)(?:(?:\$\{(?<varBrace2>[A-Za-z_][A-Za-z0-9_]*)\}|\$(?<varBare2>[A-Za-z_][A-Za-z0-9_]*))(?<mid2>"?)\/)?(?:\.\/)?core\/scripts\/(?<helper2>${NAME})(?<close2>"?)\s+\])(?=$|[\s;&|)])`,
      "g",
    ),
    build(groups) {
      const open = groups.open1 ?? groups.open2 ?? "";
      const mid = groups.mid1 ?? groups.mid2 ?? "";
      const close = groups.close1 ?? groups.close2 ?? "";
      const variable = groups.varBrace1 ?? groups.varBare1 ?? groups.varBrace2 ?? groups.varBare2;
      if (variable === "HOME") return undefined;
      if (!variable && (open || mid || close)) return undefined;
      if (variable && (open ? !(mid === "" ? close === '"' : close === "") : (mid || close))) return undefined;
      return `${groups.lead}command -v hq >/dev/null 2>&1`;
    },
  },
  {
    // bash "$ROOT/core/scripts/x.sh"   exec "${ROOT}/core/scripts/x.sh"
    // Excludes $HOME and runner flags (e.g. `bash -x`).
    name: "root-var",
    regex: new RegExp(
      String.raw`(?<lead>^|[\s;&|(\x60])(?<runner>(?:bash|sh|exec)\s+)(?<open>"?)(?:\$\{(?<varBrace>[A-Za-z_][A-Za-z0-9_]*)\}|\$(?<varBare>[A-Za-z_][A-Za-z0-9_]*))(?<mid>"?)\/core\/scripts\/(?<helper>${NAME})(?<close>"?)${END}`,
      "g",
    ),
    build(groups, entry) {
      const { lead, runner, open, mid, close } = groups;
      const variable = groups.varBrace ?? groups.varBare;
      if (!variable || variable === "HOME") return undefined;
      if (open ? !(mid === "" ? close === '"' : close === "") : (mid || close)) return undefined;
      const exec = /^exec\s/.test(runner) ? "exec " : "";
      const rootFlag = entry.root === "live" ? ` --hq-root "$${variable}"` : "";
      return `${lead}${exec}hq core${rootFlag} ${entry.command}`;
    },
  },
  {
    // bash core/scripts/x.sh   sh ./core/scripts/x.sh   exec core/scripts/x.sh
    // Quoted paths and runner flags do not match and are reported as manual.
    name: "relative",
    regex: new RegExp(
      String.raw`(?<lead>^|[\s;&|(\x60])(?<runner>(?:bash|sh|exec)\s+)(?:\.\/)?core\/scripts\/(?<helper>${NAME})${END}`,
      "g",
    ),
    build(groups, entry) {
      const exec = /^exec\s/.test(groups.runner) ? "exec " : "";
      return `${groups.lead}${exec}hq core ${entry.command}`;
    },
  },
  {
    // core/scripts/x.sh --flag   ./core/scripts/x.sh
    name: "bare",
    regex: new RegExp(String.raw`^(?<lead>\s*)(?:\.\/)?core\/scripts\/(?<helper>${NAME})(?=$|\s)`, "g"),
    build(groups, entry) {
      return `${groups.lead}hq core ${entry.command}`;
    },
  },
];

export function isShellPath(file, content = "") {
  const ext = extname(file).toLowerCase();
  if (SHELL_EXTS.has(ext)) return true;
  if (ext !== "") return false;
  return SHELL_SHEBANG_RE.test(content);
}

function splitShellComment(line) {
  let inSingle = false;
  let inDouble = false;
  let escaped = false;
  for (let i = 0; i < line.length; i += 1) {
    const ch = line[i];
    if (escaped) {
      escaped = false;
      continue;
    }
    if (inSingle) {
      if (ch === "'") inSingle = false;
      continue;
    }
    if (ch === "\\") {
      escaped = true;
      continue;
    }
    if (inDouble) {
      if (ch === '"') inDouble = false;
      continue;
    }
    if (ch === "'") {
      inSingle = true;
      continue;
    }
    if (ch === '"') {
      inDouble = true;
      continue;
    }
    if (ch === "#" && (i === 0 || /[\s;|&(]/.test(line[i - 1]))) {
      return { code: line.slice(0, i), comment: line.slice(i) };
    }
  }
  return { code: line, comment: "" };
}

function classifyManualReason(code, helper) {
  const escapedHelper = escapeRegExp(helper);
  if (new RegExp(String.raw`(?:^|[;&|(\x60])\s*(?:\.|source)\s+[^\n;|&]*core\/scripts\/${escapedHelper}`).test(code)) {
    return "sourced script";
  }
  if (new RegExp(String.raw`\[\[?[^\]]*core\/scripts\/${escapedHelper}[^\]]*\]\]?`).test(code) ||
      new RegExp(String.raw`(?:^|[;&|(\s])test\s+[^\n;|&]*core\/scripts\/${escapedHelper}`).test(code)) {
    return "existence check combined with other conditions";
  }
  if (new RegExp(String.raw`\$\{[^}]*[:=?+-][^}]*\}\/core\/scripts\/${escapedHelper}`).test(code)) {
    return "parameter expansion path";
  }
  if (new RegExp(String.raw`(?:\$HOME|\$\{HOME\})\/[^\s"'\x60;|&]*core\/scripts\/${escapedHelper}`).test(code) ||
      new RegExp(String.raw`(?:\$HOME|\$\{HOME\})\/core\/scripts\/${escapedHelper}`).test(code)) {
    return "$HOME path";
  }
  if (new RegExp(String.raw`(?:^|[\s"'=\x60(])\/[^\s"'\x60;|&()]*core\/scripts\/${escapedHelper}`).test(code)) {
    return "absolute path";
  }
  if (new RegExp(String.raw`(?:bash|sh|exec)\s+-\S+[^\n;|&]*core\/scripts\/${escapedHelper}`).test(code)) {
    return "runner with flags";
  }
  if (new RegExp(String.raw`["'](?:\.\/)?core\/scripts\/${escapedHelper}["']`).test(code)) {
    return "quoted path";
  }
  return "unsupported call form";
}

function findRetiredMentions(code) {
  const mentions = [];
  RETIRED_MENTION_RE.lastIndex = 0;
  let match;
  while ((match = RETIRED_MENTION_RE.exec(code)) !== null) {
    const helper = match.groups?.helper;
    const entry = helper ? RETIRED_CALLERS[helper] : undefined;
    if (!entry) continue;
    mentions.push({
      helper,
      command: entry.command,
      reason: classifyManualReason(code, helper),
    });
  }
  return mentions;
}

export function rewriteLine(input) {
  const hasCR = input.endsWith("\r");
  const rawLine = hasCR ? input.slice(0, -1) : input;
  const eol = hasCR ? "\r" : "";
  const { code, comment } = splitShellComment(rawLine);
  if (!code.trim()) return { line: input, hits: [], manual: [] };

  let rewrittenCode = code;
  const hits = [];
  for (const form of FORMS) {
    form.regex.lastIndex = 0;
    rewrittenCode = rewrittenCode.replace(form.regex, (...args) => {
      const groups = args.at(-1);
      const helper = groups.helper ?? groups.helper1 ?? groups.helper2;
      const entry = helper ? RETIRED_CALLERS[helper] : undefined;
      if (!entry) return args[0];
      const replacement = form.build(groups, entry);
      if (replacement === undefined) return args[0];
      hits.push({ helper, command: entry.command, form: form.name });
      return replacement;
    });
  }

  // If any retired script reference still remains in the shell code on this
  // line (e.g. compound existence check, quoted path, flags, $HOME, absolute
  // path, ${HQ_ROOT:-...}, or source/.), do not partially rewrite the line —
  // leave it intact and report it as needing a manual change.
  const remaining = findRetiredMentions(rewrittenCode);
  if (remaining.length > 0) {
    return { line: input, hits: [], manual: remaining };
  }

  return { line: `${rewrittenCode}${comment}${eol}`, hits, manual: [] };
}

export function rewriteText(text, file = "") {
  if (file && !isShellPath(file, text)) {
    return { text, hits: [], manual: [] };
  }
  const hits = [];
  const manual = [];
  const out = text.split("\n").map((source, index) => {
    const res = rewriteLine(source);
    for (const hit of res.hits) hits.push({ line: index + 1, ...hit });
    for (const item of res.manual) manual.push({ line: index + 1, ...item });
    return res.line;
  });
  return { text: out.join("\n"), hits, manual };
}

function isInsideRoot(rootPhys, targetPhys) {
  return targetPhys === rootPhys || targetPhys.startsWith(rootPhys + sep);
}

function collectCandidateFiles(rootPhys) {
  const roots = [];
  const personalDir = join(rootPhys, "personal");
  try {
    const st = lstatSync(personalDir);
    if (st.isDirectory() && !st.isSymbolicLink()) roots.push(personalDir);
  } catch {}
  const companiesDir = join(rootPhys, "companies");
  try {
    const st = lstatSync(companiesDir);
    if (st.isDirectory() && !st.isSymbolicLink()) {
      for (const entry of readdirSync(companiesDir, { withFileTypes: true })) {
        if (!entry.isDirectory() || entry.isSymbolicLink()) continue;
        if (entry.name === "_template" || entry.name.startsWith(".")) continue;
        roots.push(join(companiesDir, entry.name));
      }
    }
  } catch {}

  const files = [];
  const walk = (dir) => {
    let entries;
    try {
      entries = readdirSync(dir, { withFileTypes: true });
    } catch {
      return;
    }
    entries.sort((a, b) => a.name.localeCompare(b.name));
    for (const entry of entries) {
      if (entry.isSymbolicLink()) continue;
      const full = join(dir, entry.name);
      if (entry.isDirectory()) {
        if (SKIP_DIRS.has(entry.name)) continue;
        walk(full);
      } else if (entry.isFile()) {
        if (/\.(test|spec)\.[a-z]+$/i.test(entry.name)) continue;
        const ext = extname(entry.name).toLowerCase();
        if (!SHELL_EXTS.has(ext) && ext !== "") continue;
        let st;
        try {
          st = lstatSync(full);
        } catch {
          continue;
        }
        if (st.isSymbolicLink() || st.size > MAX_FILE_BYTES) continue;
        let phys;
        try {
          phys = realpathSync(full);
        } catch {
          continue;
        }
        if (!isInsideRoot(rootPhys, phys)) continue;
        files.push({ full, mode: st.mode & 0o777, needsShebangCheck: ext === "" });
      }
    }
  };
  for (const start of roots) walk(start);
  return files;
}

function formatUtcStamp(date = new Date()) {
  const pad = (n) => String(n).padStart(2, "0");
  return (
    `${date.getUTCFullYear()}${pad(date.getUTCMonth() + 1)}${pad(date.getUTCDate())}` +
    `T${pad(date.getUTCHours())}${pad(date.getUTCMinutes())}${pad(date.getUTCSeconds())}Z`
  );
}

function defaultBackupDir() {
  const home = process.env.HOME || homedir();
  return join(home, ".hq", "backups", `update-hq-retired-core-callers-${formatUtcStamp()}`);
}

let tempCounter = 0;

function writeFileAtomic(filePath, content, mode) {
  tempCounter += 1;
  const tmpPath = join(dirname(filePath), `.hq-migrate-${basename(filePath)}.${process.pid}.${tempCounter}.tmp`);
  try {
    writeFileSync(tmpPath, content, { encoding: "utf8", mode });
    chmodSync(tmpPath, mode);
    renameSync(tmpPath, filePath);
  } catch (err) {
    try {
      rmSync(tmpPath, { force: true });
    } catch {}
    throw err;
  }
}

function writeBackup(backupRoot, rel, raw, mode) {
  const dest = join(backupRoot, rel);
  mkdirSync(dirname(dest), { recursive: true });
  writeFileSync(dest, raw, { mode });
  chmodSync(dest, mode);
  return dest;
}

function main(argv) {
  const mode = argv.find((arg) => arg === "--check" || arg === "--apply");
  if (!mode) {
    process.stderr.write("usage: migrate-retired-core-callers.mjs --check|--apply [--root <hq>] [--backup-dir <dir>]\n");
    return 64;
  }
  const rootIndex = argv.indexOf("--root");
  if (rootIndex >= 0 && (!argv[rootIndex + 1] || argv[rootIndex + 1].startsWith("--"))) {
    process.stderr.write("migrate-retired-core-callers: --root requires a directory\n");
    return 64;
  }
  const backupIndex = argv.indexOf("--backup-dir");
  if (backupIndex >= 0 && (!argv[backupIndex + 1] || argv[backupIndex + 1].startsWith("--"))) {
    process.stderr.write("migrate-retired-core-callers: --backup-dir requires a directory\n");
    return 64;
  }
  const rawRoot = rootIndex >= 0
    ? resolve(argv[rootIndex + 1])
    : resolve(fileURLToPath(new URL("../..", import.meta.url)));
  let rootPhys;
  try {
    rootPhys = realpathSync(rawRoot);
  } catch {
    process.stderr.write(`migrate-retired-core-callers: root not found: ${rawRoot}\n`);
    return 1;
  }
  const requestedBackupDir = backupIndex >= 0 ? resolve(argv[backupIndex + 1]) : null;
  let activeBackupDir = null;

  let rewriteFiles = 0;
  let rewriteLines = 0;
  let manualFiles = 0;
  let manualLines = 0;
  let writeErrors = 0;

  for (const candidate of collectCandidateFiles(rootPhys)) {
    let raw;
    try {
      raw = readFileSync(candidate.full);
    } catch {
      continue;
    }
    if (raw.includes(0)) continue;
    let text;
    try {
      text = UTF8_DECODER.decode(raw);
    } catch {
      // Skip non-UTF-8 files untouched so bytes are never corrupted.
      continue;
    }
    if (candidate.needsShebangCheck && !SHELL_SHEBANG_RE.test(text)) continue;

    const rel = relative(rootPhys, candidate.full).split(sep).join("/");
    const result = rewriteText(text, rel);

    const hasRewrites = result.hits.length > 0 && result.text !== text;
    const hasManual = result.manual.length > 0;
    if (!hasRewrites && !hasManual) continue;

    if (hasRewrites) {
      rewriteFiles += 1;
      rewriteLines += result.hits.length;
      if (mode === "--check") {
        for (const hit of result.hits) {
          process.stdout.write(`would rewrite ${rel}:${hit.line}: ${hit.helper} -> hq core ${hit.command} (${hit.form})\n`);
        }
      } else {
        try {
          if (!activeBackupDir) activeBackupDir = requestedBackupDir ?? defaultBackupDir();
          writeBackup(activeBackupDir, rel, raw, candidate.mode);
          writeFileAtomic(candidate.full, result.text, candidate.mode);
          process.stdout.write(`rewrote ${rel} (${result.hits.length} line(s))\n`);
        } catch (err) {
          writeErrors += 1;
          process.stderr.write(`migrate-retired-core-callers: failed to update ${rel}: ${err.message}\n`);
        }
      }
    }

    if (hasManual) {
      manualFiles += 1;
      manualLines += result.manual.length;
      for (const item of result.manual) {
        process.stdout.write(`needs manual change ${rel}:${item.line}: ${item.helper} -> hq core ${item.command} (${item.reason})\n`);
      }
    }
  }

  if (mode === "--check") {
    if (rewriteLines > 0 || manualLines > 0) {
      process.stdout.write(
        `migrate-retired-core-callers: ${rewriteLines} call(s) in ${rewriteFiles} file(s) can be rewritten, ${manualLines} line(s) in ${manualFiles} file(s) need manual change\n`,
      );
      return 1;
    }
    process.stdout.write("migrate-retired-core-callers: 0 calls need migration\n");
    return 0;
  }

  if (activeBackupDir) {
    process.stdout.write(`backup: ${activeBackupDir}\n`);
  }
  if (manualLines > 0) {
    process.stdout.write(
      `migrate-retired-core-callers: updated ${rewriteFiles} file(s) (${rewriteLines} call(s)), ${manualLines} line(s) in ${manualFiles} file(s) need manual change\n`,
    );
  } else {
    process.stdout.write(
      `migrate-retired-core-callers: updated ${rewriteFiles} file(s) (${rewriteLines} call(s))\n`,
    );
  }
  return writeErrors > 0 ? 1 : 0;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.exitCode = main(process.argv.slice(2));
}
