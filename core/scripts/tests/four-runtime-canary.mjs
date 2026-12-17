#!/usr/bin/env node
/**
 * four-runtime-canary.mjs — Cross-platform (macOS + Windows + Linux) deterministic
 * verification canary across Claude Code, Codex CLI (0.169+), Grok Build (1.0.77+),
 * and Google Antigravity (2.34+).
 *
 * Usage:
 *   node core/scripts/tests/four-runtime-canary.mjs [options]
 *
 * Options:
 *   --root <dir>          HQ root or hq-core-staging checkout (default: repo root)
 *   --hq-hook-bin <path>  Path to compiled native Rust `hq-hook` binary
 *   --ledger-root <dir>   HQ root to check for live policy-trigger ledger (optional)
 *   --json                Emit machine-readable JSON report to stdout
 */

import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
const DEFAULT_ROOT = path.resolve(SCRIPT_DIR, "../../..");

const CLAUDE_DESKTOP_ONLY_SKILLS = [
  "archive-finished",
  "handoff-all",
  "handoff-and-archive",
  "overnight",
  "restart-sessions",
  "resume-all",
];

const SESSION_ENV_CASES = [
  { runtime: "claude", envVar: "CLAUDE_CODE_SESSION_ID" },
  { runtime: "codex", envVar: "CODEX_THREAD_ID" },
  { runtime: "grok", envVar: "GROK_SESSION_ID" },
  { runtime: "antigravity", envVar: "ANTIGRAVITY_CONVERSATION_ID" },
];

const EXPECTED_RUNTIMES = ["claude", "codex", "grok", "antigravity"];
const MAX_CATALOG_TOKENS = 18000;
const HARD_CATALOG_CEILING = 20000;

function parseArgs(argv) {
  const opts = {
    root: DEFAULT_ROOT,
    hqHookBin: process.env.HQ_HOOK_BIN || "",
    ledgerRoot: "",
    json: false,
  };

  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "--root" && argv[i + 1]) {
      opts.root = path.resolve(argv[++i]);
    } else if (arg === "--hq-hook-bin" && argv[i + 1]) {
      opts.hqHookBin = path.resolve(argv[++i]);
    } else if (arg === "--ledger-root" && argv[i + 1]) {
      opts.ledgerRoot = path.resolve(argv[++i]);
    } else if (arg === "--json") {
      opts.json = true;
    } else if (arg === "-h" || arg === "--help") {
      console.log(
        "Usage: node core/scripts/tests/four-runtime-canary.mjs [--root <dir>] [--hq-hook-bin <path>] [--ledger-root <dir>] [--json]",
      );
      process.exit(0);
    } else {
      console.error(`Unknown argument: ${arg}`);
      process.exit(64);
    }
  }
  return opts;
}

function fileExists(p) {
  try {
    fs.accessSync(p);
    return true;
  } catch {
    return false;
  }
}

function isExecutable(p) {
  try {
    fs.accessSync(p, fs.constants.X_OK);
    return true;
  } catch {
    // On Windows X_OK falls back to F_OK for .exe
    return process.platform === "win32" && fileExists(p);
  }
}

function sanitizedBaseEnv() {
  const env = {};
  const allowKeys = [
    "PATH",
    "Path",
    "HOME",
    "USERPROFILE",
    "TMPDIR",
    "TEMP",
    "TMP",
    "SystemRoot",
    "COMSPEC",
    "LANG",
    "LC_ALL",
  ];
  for (const key of allowKeys) {
    if (process.env[key] !== undefined) {
      env[key] = process.env[key];
    }
  }
  return env;
}

function findBash() {
  const candidates =
    process.platform === "win32"
      ? [
          "C:\\Program Files\\Git\\bin\\bash.exe",
          "C:\\Program Files\\Git\\usr\\bin\\bash.exe",
          "bash.exe",
        ]
      : ["/bin/bash", "/usr/bin/bash", "bash"];
  for (const candidate of candidates) {
    if (candidate.includes(path.sep) && !fileExists(candidate)) {
      continue;
    }
    const probe = spawnSync(candidate, ["--version"], {
      encoding: "utf8",
      timeout: 3000,
      env: sanitizedBaseEnv(),
    });
    if (probe.status === 0) {
      return candidate;
    }
  }
  return null;
}

function resolveHqHookBin(explicitPath) {
  if (explicitPath) {
    return isExecutable(explicitPath) ? explicitPath : null;
  }
  const home = os.homedir();
  const candidates =
    process.platform === "win32"
      ? [path.join(home, ".hq", "bin", "hq-hook", "stable", "hq-hook.exe")]
      : [
          path.join(
            home,
            ".hq",
            "bin",
            "hq-hook",
            "stable",
            "hq-hook.app",
            "Contents",
            "MacOS",
            "hq-hook",
          ),
          path.join(home, ".hq", "bin", "hq-hook", "stable", "hq-hook"),
        ];
  for (const candidate of candidates) {
    if (isExecutable(candidate)) {
      return candidate;
    }
  }
  return null;
}

function hasPopulatedLedger(dir) {
  const ledgerDir = path.join(dir, "workspace", "orchestrator", "policy-trigger-state");
  if (!fileExists(ledgerDir)) return false;
  // Fast O(1) check via workspace/sessions/.current first
  const currentPtr = path.join(dir, "workspace", "sessions", ".current");
  if (fileExists(currentPtr)) {
    const sid = fs.readFileSync(currentPtr, "utf8").trim();
    if (sid && fileExists(path.join(ledgerDir, `${sid}.txt`))) {
      return true;
    }
  }
  try {
    return fs.readdirSync(ledgerDir).some((f) => f.endsWith(".txt"));
  } catch {
    return false;
  }
}

function findLedgerRoot(root, explicitLedgerRoot) {
  if (explicitLedgerRoot) {
    return hasPopulatedLedger(explicitLedgerRoot) ? explicitLedgerRoot : null;
  }
  let current = path.resolve(root);
  for (let depth = 0; depth < 6; depth += 1) {
    if (hasPopulatedLedger(current)) {
      return current;
    }
    const parent = path.dirname(current);
    if (parent === current) break;
    current = parent;
  }
  return null;
}

function currentSessionIdFromEnv() {
  const keys = [
    "HQ_SESSION_ID",
    "CLAUDE_CODE_SESSION_ID",
    "CLAUDE_SESSION_ID",
    "CODEX_SESSION_ID",
    "CODEX_THREAD_ID",
    "GROK_SESSION_ID",
    "ANTIGRAVITY_CONVERSATION_ID",
  ];
  for (const key of keys) {
    const val = (process.env[key] || "").trim();
    if (val && /^[A-Za-z0-9._-]+$/.test(val) && val !== "." && val !== "..") {
      return val;
    }
  }
  return "";
}

function extractFrontmatterAndBody(markdown) {
  const normalized = markdown.replace(/\r\n/g, "\n");
  if (!normalized.startsWith("---\n")) {
    return { frontmatter: "", body: normalized };
  }
  const endIdx = normalized.indexOf("\n---\n", 4);
  if (endIdx === -1) {
    return { frontmatter: "", body: normalized };
  }
  return {
    frontmatter: normalized.slice(4, endIdx),
    body: normalized.slice(endIdx + 5),
  };
}

function extractFlatMetadataField(frontmatter, key) {
  const re = new RegExp(`^\\s+${key}:\\s*(.+?)\\s*$`, "m");
  const match = re.exec(frontmatter);
  if (!match) return null;
  return match[1].replace(/^["']|["']$/g, "").trim();
}

function createCollector() {
  const checks = [];
  return {
    checks,
    pass(section, name, detail = "") {
      checks.push({ section, name, status: "pass", detail });
    },
    fail(section, name, detail = "") {
      checks.push({ section, name, status: "fail", detail });
    },
    skip(section, name, detail = "") {
      checks.push({ section, name, status: "skip", detail });
    },
  };
}

// ---------------------------------------------------------------------------
// 1. Session identity resolution across 4 runtimes (0 write refusals)
// ---------------------------------------------------------------------------
function checkSessionIdentity(root, bashBin, collector) {
  const section = "session-identity";
  const sessionLibPath = path.join(root, "core", "scripts", "lib", "session-id.sh");
  const sessionCliPath = path.join(root, "core", "scripts", "hq-session.sh");

  if (!fileExists(sessionLibPath)) {
    collector.fail(section, "session-id.sh present", `missing ${sessionLibPath}`);
    return;
  }

  const libContent = fs.readFileSync(sessionLibPath, "utf8");
  for (const { runtime, envVar } of SESSION_ENV_CASES) {
    if (libContent.includes(envVar)) {
      collector.pass(
        section,
        `${runtime} env var registered (${envVar})`,
        "listed in SESSION_ID_ENV_VARS",
      );
    } else {
      collector.fail(
        section,
        `${runtime} env var registered (${envVar})`,
        `missing ${envVar} in core/scripts/lib/session-id.sh`,
      );
    }
  }

  if (!bashBin || !fileExists(sessionCliPath)) {
    collector.skip(
      section,
      "live hq-session.sh 4-runtime write test",
      bashBin ? "hq-session.sh missing" : "bash unavailable on this host",
    );
    return;
  }

  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "hq-canary-sess-"));
  try {
    fs.mkdirSync(path.join(tmpDir, "core", "scripts", "lib"), { recursive: true });
    fs.mkdirSync(path.join(tmpDir, "companies", "canary-co"), { recursive: true });
    fs.mkdirSync(path.join(tmpDir, "workspace", "sessions"), { recursive: true });
    const srcLibDir = path.join(root, "core", "scripts", "lib");
    for (const entry of fs.readdirSync(srcLibDir)) {
      const srcFile = path.join(srcLibDir, entry);
      if (fs.statSync(srcFile).isFile()) {
        fs.copyFileSync(srcFile, path.join(tmpDir, "core", "scripts", "lib", entry));
      }
    }
    fs.copyFileSync(sessionCliPath, path.join(tmpDir, "core", "scripts", "hq-session.sh"));
    fs.writeFileSync(
      path.join(tmpDir, "companies", "manifest.yaml"),
      "companies:\n  canary-co:\n    name: Canary Co\n",
      "utf8",
    );

    const fixtureCli = path.join(tmpDir, "core", "scripts", "hq-session.sh");
    for (const { runtime, envVar } of SESSION_ENV_CASES) {
      const sid = `canary-${runtime}-${process.pid}`;
      const env = {
        ...sanitizedBaseEnv(),
        HQ_ROOT: tmpDir,
        HQ_HQ_SESSION_NO_CLI: "1",
        [envVar]: sid,
      };
      const setRes = spawnSync(
        bashBin,
        [fixtureCli, "set", "company_slug", "canary-co"],
        { cwd: tmpDir, env, encoding: "utf8", timeout: 8000 },
      );
      if (setRes.status !== 0) {
        collector.fail(
          section,
          `${runtime} session write (${envVar})`,
          `exit=${setRes.status} stderr=${(setRes.stderr || "").trim()}`,
        );
        continue;
      }
      const getRes = spawnSync(
        bashBin,
        [fixtureCli, "get", "company_slug"],
        { cwd: tmpDir, env, encoding: "utf8", timeout: 8000 },
      );
      const got = (getRes.stdout || "").trim();
      const sessionDir = path.join(tmpDir, "workspace", "sessions", sid);
      if (getRes.status === 0 && got === "canary-co" && fileExists(sessionDir)) {
        collector.pass(
          section,
          `${runtime} session write & readback (${envVar})`,
          `session=${sid} company_slug=canary-co (0 write refusals)`,
        );
      } else {
        collector.fail(
          section,
          `${runtime} session write & readback (${envVar})`,
          `exit=${getRes.status} got=${JSON.stringify(got)} dirExists=${fileExists(sessionDir)}`,
        );
      }
    }
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
}

// ---------------------------------------------------------------------------
// 2. Native Rust hq-hook PreToolUse contract + check-hq-hooks.sh --require-ledger
// ---------------------------------------------------------------------------
function checkNativeHqHookAndLedger(root, hqHookBin, ledgerRoot, bashBin, collector) {
  const section = "native-hq-hook";

  if (!hqHookBin) {
    collector.skip(
      section,
      "native hq-hook PreToolUse contract",
      "hq-hook binary not found (pass --hq-hook-bin <path>)",
    );
  } else {
    // Run PreToolUse probes against an isolated temp HQ root so the canary
    // remains strictly read-only on `--root` and works identically inside git worktrees.
    const probeRoot = fs.realpathSync(
      fs.mkdtempSync(path.join(os.tmpdir(), "hq-canary-hook-")),
    );
    try {
      fs.mkdirSync(path.join(probeRoot, ".claude", "hooks"), { recursive: true });
      fs.mkdirSync(path.join(probeRoot, "core", "policies"), { recursive: true });
      fs.mkdirSync(path.join(probeRoot, "companies"), { recursive: true });
      fs.mkdirSync(path.join(probeRoot, "workspace", "orchestrator"), {
        recursive: true,
      });
      fs.writeFileSync(
        path.join(probeRoot, ".claude", "hooks", "hook-registry.json"),
        '{"hooks":{}}\n',
        "utf8",
      );
      fs.writeFileSync(
        path.join(probeRoot, "core", "core.yaml"),
        "version: 1\n",
        "utf8",
      );
      fs.writeFileSync(
        path.join(probeRoot, "companies", "manifest.yaml"),
        "companies: {}\n",
        "utf8",
      );
      fs.writeFileSync(path.join(probeRoot, "AGENTS.md"), "# HQ\n", "utf8");

      const probes = [
        {
          name: "PreToolUse read_file allow",
          expected: "allow",
          payload: {
            hookEventName: "PreToolUse",
            conversationId: "canary-ag-pretool",
            cwd: probeRoot,
            workspacePaths: [probeRoot],
            toolCall: {
              id: "tc-read-1",
              name: "read_file",
              args: { Path: path.join(probeRoot, "AGENTS.md") },
            },
          },
        },
        {
          name: "PreToolUse schedule allow (#4235)",
          expected: "allow",
          payload: {
            hookEventName: "PreToolUse",
            conversationId: "canary-ag-pretool",
            cwd: probeRoot,
            workspacePaths: [probeRoot],
            toolCall: {
              id: "tc-schedule-1",
              name: "schedule",
              args: {
                DurationSeconds: 600,
                Prompt: "canary schedule check",
                TimerCondition: "any",
              },
            },
          },
        },
        {
          name: "PreToolUse opaque run_workflow fail-closed deny",
          expected: "deny",
          payload: {
            hookEventName: "PreToolUse",
            conversationId: "canary-ag-pretool",
            cwd: probeRoot,
            workspacePaths: [probeRoot],
            toolCall: {
              id: "tc-workflow-1",
              name: "run_workflow",
              args: { Script: "print('canary')" },
            },
          },
        },
      ];

      for (const probe of probes) {
        const res = spawnSync(
          hqHookBin,
          [
            "run",
            "--host",
            "antigravity",
            "PreToolUse",
            "--hq-root",
            probeRoot,
            "--in-hq-tree",
          ],
          {
            cwd: probeRoot,
            env: sanitizedBaseEnv(),
            input: JSON.stringify(probe.payload),
            encoding: "utf8",
            timeout: 8000,
          },
        );
        let parsed = null;
        try {
          parsed = JSON.parse((res.stdout || "").trim());
        } catch {
          parsed = null;
        }
        if (res.status === 0 && parsed && parsed.decision === probe.expected) {
          collector.pass(
            section,
            probe.name,
            `decision=${parsed.decision}${parsed.reason ? ` (${parsed.reason.slice(0, 80)})` : ""}`,
          );
        } else {
          collector.fail(
            section,
            probe.name,
            `exit=${res.status} stdout=${(res.stdout || "").trim().slice(0, 160)} stderr=${(res.stderr || "").trim().slice(0, 120)}`,
          );
        }
      }
    } finally {
      fs.rmSync(probeRoot, { recursive: true, force: true });
    }
  }

  const checkScript = path.join(root, "core", "scripts", "check-hq-hooks.sh");
  if (!bashBin || !fileExists(checkScript)) {
    collector.skip(
      section,
      "check-hq-hooks.sh verification",
      bashBin ? "check-hq-hooks.sh missing" : "bash unavailable",
    );
    return;
  }

  const settingsRes = spawnSync(bashBin, [checkScript, "--root", root], {
    cwd: root,
    env: sanitizedBaseEnv(),
    encoding: "utf8",
    timeout: 15000,
  });
  if (
    settingsRes.status === 0 &&
    (settingsRes.stdout || "").includes("HQ hook health: PASS")
  ) {
    collector.pass(
      section,
      "check-hq-hooks.sh settings load",
      `root=${root}`,
    );
  } else {
    collector.fail(
      section,
      "check-hq-hooks.sh settings load",
      `exit=${settingsRes.status} output=${(settingsRes.stdout || settingsRes.stderr || "").trim().slice(0, 200)}`,
    );
  }

  const resolvedLedgerRoot = findLedgerRoot(root, ledgerRoot);
  if (!resolvedLedgerRoot) {
    collector.skip(
      section,
      "check-hq-hooks.sh --require-ledger OBSERVED",
      "no workspace/sessions/policy-trigger-state ledger present in checkout",
    );
    return;
  }

  let sid = currentSessionIdFromEnv();
  const ledgerDir = path.join(
    resolvedLedgerRoot,
    "workspace",
    "orchestrator",
    "policy-trigger-state",
  );
  if (!sid || !fileExists(path.join(ledgerDir, `${sid}.txt`))) {
    // Try workspace/sessions/.current first (O(1), avoids scanning large ledger dirs).
    const currentPtr = path.join(resolvedLedgerRoot, "workspace", "sessions", ".current");
    if (fileExists(currentPtr)) {
      const candidate = fs.readFileSync(currentPtr, "utf8").trim();
      if (
        candidate &&
        /^[A-Za-z0-9._-]+$/.test(candidate) &&
        fileExists(path.join(ledgerDir, `${candidate}.txt`))
      ) {
        sid = candidate;
      }
    }
  }
  if (!sid || !fileExists(path.join(ledgerDir, `${sid}.txt`))) {
    // Fallback: pick the most recently written primary <session-id>.txt ledger,
    // excluding auxiliary *.footer.txt / *.full.txt / *.turn.txt / *.deferred-soft.txt files.
    try {
      const auxSuffixes = [".footer.txt", ".full.txt", ".turn.txt", ".deferred-soft.txt"];
      const newest = fs
        .readdirSync(ledgerDir)
        .filter(
          (f) =>
            f.endsWith(".txt") &&
            !auxSuffixes.some((sfx) => f.endsWith(sfx)) &&
            /^[A-Za-z0-9._-]+\.txt$/.test(f),
        )
        .map((f) => ({
          id: f.slice(0, -4),
          mtime: fs.statSync(path.join(ledgerDir, f)).mtimeMs,
        }))
        .sort((a, b) => b.mtime - a.mtime)[0];
      if (newest) {
        sid = newest.id;
      }
    } catch {
      // leave sid as-is
    }
  }
  const ledgerArgs = [checkScript, "--root", resolvedLedgerRoot, "--require-ledger"];
  if (sid) {
    ledgerArgs.push("--session-id", sid);
  }
  const ledgerRes = spawnSync(bashBin, ledgerArgs, {
    cwd: resolvedLedgerRoot,
    env: sanitizedBaseEnv(),
    encoding: "utf8",
    timeout: 15000,
  });
  const combined = `${ledgerRes.stdout || ""}\n${ledgerRes.stderr || ""}`;
  if (
    ledgerRes.status === 0 &&
    combined.includes("HQ runtime enforcement: OBSERVED")
  ) {
    collector.pass(
      section,
      "check-hq-hooks.sh --require-ledger OBSERVED",
      `ledger_root=${resolvedLedgerRoot}${sid ? ` session=${sid}` : ""}`,
    );
  } else {
    collector.fail(
      section,
      "check-hq-hooks.sh --require-ledger OBSERVED",
      `exit=${ledgerRes.status} output=${combined.trim().slice(0, 220)}`,
    );
  }
}

// ---------------------------------------------------------------------------
// 3. Built-in slash collision reporting (0 undeclared collisions)
// ---------------------------------------------------------------------------
function checkBuiltinCollisions(root, collector) {
  const section = "builtin-collisions";
  const registryPath = path.join(
    root,
    "core",
    "settings",
    "runtime-builtin-collisions.json",
  );
  const commandsPath = path.join(root, "core", "docs", "hq", "commands.json");

  if (!fileExists(registryPath)) {
    collector.fail(section, "collision registry present", `missing ${registryPath}`);
    return { perRuntime: {}, undeclared: [] };
  }

  const registry = JSON.parse(fs.readFileSync(registryPath, "utf8"));
  const runtimesObj = registry.runtimes || {};
  for (const rt of EXPECTED_RUNTIMES) {
    const entry = runtimesObj[rt];
    if (entry && Array.isArray(entry.commands) && entry.commands.length > 0) {
      collector.pass(
        section,
        `registry covers ${rt} (${entry.version || "unknown"})`,
        `${entry.commands.length} built-in commands`,
      );
    } else {
      collector.fail(section, `registry covers ${rt}`, "missing or empty commands array");
    }
  }

  if (!fileExists(commandsPath)) {
    collector.fail(section, "commands.json present", `missing ${commandsPath}`);
    return { perRuntime: {}, undeclared: [] };
  }

  const commandsDoc = JSON.parse(fs.readFileSync(commandsPath, "utf8"));
  const skills = Array.isArray(commandsDoc.skills) ? commandsDoc.skills : [];
  const perRuntime = { claude: [], codex: [], grok: [], antigravity: [] };
  const undeclared = [];

  for (const skill of skills) {
    const name = skill.name || "";
    if (!name || name.includes(":")) continue;

    const declaredSet = new Set(
      (skill.collisions || [])
        .filter((c) => c && c.declared === true)
        .map((c) => `${c.runtime}:${String(c.command || "").replace(/^\//, "")}`),
    );

    for (const c of skill.collisions || []) {
      if (c && c.declared === false) {
        undeclared.push(`${name} -> ${c.runtime}:${c.command}`);
      }
    }

    for (const rt of EXPECTED_RUNTIMES) {
      const builtIns = (runtimesObj[rt] && runtimesObj[rt].commands) || [];
      if (builtIns.includes(name)) {
        perRuntime[rt].push(name);
        if (!declaredSet.has(`${rt}:${name}`)) {
          const tag = `${name} -> ${rt}:${name}`;
          if (!undeclared.includes(tag)) {
            undeclared.push(tag);
          }
        }
      }
    }
  }

  if (undeclared.length === 0) {
    const summary = EXPECTED_RUNTIMES.map(
      (rt) => `${rt}=${perRuntime[rt].length}`,
    ).join(", ");
    collector.pass(
      section,
      "0 undeclared built-in slash collisions",
      `declared collisions: ${summary}`,
    );
  } else {
    collector.fail(
      section,
      "0 undeclared built-in slash collisions",
      `undeclared: ${undeclared.join("; ")}`,
    );
  }

  return { perRuntime, undeclared };
}

// ---------------------------------------------------------------------------
// 4. Fail-fast runtime guard verification on all 6 claude-desktop-only skills
//    + 4-runtime parity verification for super-conductor (US-013)
// ---------------------------------------------------------------------------
function checkClaudeDesktopGuards(root, collector) {
  const section = "claude-desktop-guards";
  for (const skill of CLAUDE_DESKTOP_ONLY_SKILLS) {
    const skillPath = path.join(root, ".claude", "skills", skill, "SKILL.md");
    if (!fileExists(skillPath)) {
      collector.fail(section, `${skill} runtime guard`, `missing ${skillPath}`);
      continue;
    }
    const content = fs.readFileSync(skillPath, "utf8");
    const { frontmatter, body } = extractFrontmatterAndBody(content);
    const runtimes = extractFlatMetadataField(frontmatter, "hq_runtimes");
    const requires = extractFlatMetadataField(frontmatter, "hq_requires");
    const hasHeading = body.includes("## Runtime guard (Claude Desktop only)");
    const hasFailFast = /\b(stop immediately|do not|cannot run|requires claude desktop)\b/i.test(
      body,
    );

    const problems = [];
    if (runtimes !== "claude-desktop") {
      problems.push(`hq_runtimes=${JSON.stringify(runtimes)}`);
    }
    if (!requires || !requires.includes("mcp__ccd_session_mgmt")) {
      problems.push(`hq_requires=${JSON.stringify(requires)}`);
    }
    if (!hasHeading) {
      problems.push("missing '## Runtime guard (Claude Desktop only)'");
    }
    if (!hasFailFast) {
      problems.push("missing fail-fast stop instruction");
    }

    if (problems.length === 0) {
      collector.pass(
        section,
        `${skill} fail-fast guard`,
        "hq_runtimes=claude-desktop, hq_requires=mcp__ccd_session_mgmt, guard heading present",
      );
    } else {
      collector.fail(section, `${skill} fail-fast guard`, problems.join("; "));
    }
  }

  // Verify super-conductor is 4-runtime (no Claude-Desktop-only refusal guard).
  const scPath = path.join(root, ".claude", "skills", "super-conductor", "SKILL.md");
  if (!fileExists(scPath)) {
    collector.fail(section, "super-conductor 4-runtime contract", `missing ${scPath}`);
  } else {
    const content = fs.readFileSync(scPath, "utf8");
    const { frontmatter, body } = extractFrontmatterAndBody(content);
    const runtimes = extractFlatMetadataField(frontmatter, "hq_runtimes");
    const hasOldGuard = body.includes("## Runtime guard (Claude Desktop only)");
    const scProblems = [];
    if (runtimes !== "claude,codex,grok,antigravity") {
      scProblems.push(`hq_runtimes=${JSON.stringify(runtimes)}`);
    }
    if (hasOldGuard) {
      scProblems.push("still contains Claude-Desktop-only refusal guard");
    }
    if (scProblems.length === 0) {
      collector.pass(
        section,
        "super-conductor 4-runtime contract",
        "hq_runtimes=claude,codex,grok,antigravity, no Claude-Desktop-only refusal",
      );
    } else {
      collector.fail(section, "super-conductor 4-runtime contract", scProblems.join("; "));
    }
  }
}

// ---------------------------------------------------------------------------
// 5. Native Rust hq-hook antigravity-catalog --dry-run check
// ---------------------------------------------------------------------------
function checkAntigravityCatalog(root, hqHookBin, collector) {
  const section = "antigravity-catalog";
  if (!hqHookBin) {
    collector.skip(
      section,
      "hq-hook antigravity-catalog --dry-run",
      "hq-hook binary not found (pass --hq-hook-bin <path>)",
    );
    return null;
  }

  const res = spawnSync(
    hqHookBin,
    ["antigravity-catalog", "--root", root, "--dry-run", "--json"],
    {
      cwd: root,
      env: sanitizedBaseEnv(),
      encoding: "utf8",
      timeout: 15000,
    },
  );

  let report = null;
  try {
    report = JSON.parse((res.stdout || "").trim());
  } catch {
    report = null;
  }

  if (res.status !== 0 || !report) {
    collector.fail(
      section,
      "hq-hook antigravity-catalog --dry-run",
      `exit=${res.status} stdout=${(res.stdout || "").trim().slice(0, 160)} stderr=${(res.stderr || "").trim().slice(0, 160)}`,
    );
    return null;
  }

  if (
    typeof report.estimated_tokens === "number" &&
    report.estimated_tokens <= MAX_CATALOG_TOKENS &&
    report.estimated_tokens < HARD_CATALOG_CEILING
  ) {
    collector.pass(
      section,
      "catalog token budget (< 18,000 / 20,000)",
      `${report.estimated_tokens} / ${report.max_tokens} tokens (emitted=${report.emitted}, scanned=${report.scanned})`,
    );
  } else {
    collector.fail(
      section,
      "catalog token budget (< 18,000 / 20,000)",
      `estimated_tokens=${report.estimated_tokens} exceeds ${MAX_CATALOG_TOKENS}`,
    );
  }

  if (
    typeof report.excluded_claude_desktop === "number" &&
    report.excluded_claude_desktop >= CLAUDE_DESKTOP_ONLY_SKILLS.length
  ) {
    collector.pass(
      section,
      "claude-desktop-only skills filtered from Antigravity catalog",
      `excluded_claude_desktop=${report.excluded_claude_desktop}`,
    );
  } else {
    collector.fail(
      section,
      "claude-desktop-only skills filtered from Antigravity catalog",
      `excluded_claude_desktop=${report.excluded_claude_desktop} (expected >= ${CLAUDE_DESKTOP_ONLY_SKILLS.length})`,
    );
  }

  // In a pure core/staging checkout (deduplicated === 0), excluded_budget must be 0
  // and core_emitted === scanned - excluded_claude_desktop. On a full HQ root with
  // company/personal skills, core skills are emitted first before budget trims overflow.
  const isPureCoreTree = report.deduplicated === 0 && report.core_emitted === report.emitted;
  if (isPureCoreTree) {
    const expectedCore = report.scanned - report.excluded_claude_desktop;
    if (report.excluded_budget === 0 && report.core_emitted === expectedCore) {
      collector.pass(
        section,
        "0 excluded core skills",
        `core_emitted=${report.core_emitted}/${expectedCore}, excluded_budget=0`,
      );
    } else {
      collector.fail(
        section,
        "0 excluded core skills",
        `core_emitted=${report.core_emitted}, expected=${expectedCore}, excluded_budget=${report.excluded_budget}`,
      );
    }
  } else if (report.core_emitted > 0 && report.estimated_tokens <= report.max_tokens) {
    collector.pass(
      section,
      "core skills prioritized within budget (full HQ root)",
      `core_emitted=${report.core_emitted}, total_emitted=${report.emitted}, deduplicated=${report.deduplicated}, excluded_budget=${report.excluded_budget}`,
    );
  } else {
    collector.fail(
      section,
      "0 excluded core skills",
      JSON.stringify(report),
    );
  }

  return report;
}

// ---------------------------------------------------------------------------
// 6. Live runtime binary / app version probes (gracefully skipped if absent)
// ---------------------------------------------------------------------------
function probeCommand(cmd, args, cwd) {
  const res = spawnSync(cmd, args, {
    cwd,
    env: sanitizedBaseEnv(),
    encoding: "utf8",
    timeout: 6000,
  });
  if (res.error && res.error.code === "ENOENT") {
    return { found: false, output: "" };
  }
  return {
    found: res.status === 0,
    status: res.status,
    output: (res.stdout || res.stderr || "").trim(),
  };
}

function checkLiveRuntimeProbes(root, collector) {
  const section = "live-runtime-probes";
  const versions = {};

  // Claude Code
  const claudeProbe = probeCommand("claude", ["--version"], root);
  if (claudeProbe.found) {
    const ver = claudeProbe.output.split(/\r?\n/)[0];
    versions.claude = ver;
    collector.pass(section, "claude --version", ver);
  } else {
    collector.skip(section, "claude --version", "claude CLI not installed on this host");
  }

  // Codex CLI
  const codexProbe = probeCommand("codex", ["--version"], root);
  if (codexProbe.found) {
    const ver = codexProbe.output.split(/\r?\n/)[0];
    versions.codex = ver;
    collector.pass(section, "codex --version", ver);
  } else {
    collector.skip(section, "codex --version", "codex CLI not installed on this host");
  }

  // Grok Build
  const grokProbe = probeCommand("grok", ["--version"], root);
  if (grokProbe.found) {
    const ver = grokProbe.output.split(/\r?\n/)[0];
    versions.grok = ver;
    collector.pass(section, "grok --version", ver);

    const inspectProbe = probeCommand("grok", ["inspect"], root);
    if (inspectProbe.found) {
      const lines = inspectProbe.output.split(/\r?\n/);
      const instrLine = lines.find((l) => l.includes("Project Instructions")) || "";
      const permLine = lines.find((l) => l.includes("loaded,") || l.includes("loaded")) || "";
      collector.pass(
        section,
        "grok inspect",
        [instrLine.trim(), permLine.trim()].filter(Boolean).join(" | ") || "ok",
      );
    } else {
      collector.skip(
        section,
        "grok inspect",
        `exit=${inspectProbe.status} (skipped in non-interactive/untrusted dir)`,
      );
    }
  } else {
    collector.skip(section, "grok --version", "grok CLI not installed on this host");
  }

  // Google Antigravity
  if (process.platform === "darwin") {
    const plistPath = "/Applications/Antigravity.app/Contents/Info.plist";
    if (fileExists(plistPath)) {
      const agProbe = probeCommand(
        "defaults",
        ["read", plistPath, "CFBundleShortVersionString"],
        root,
      );
      if (agProbe.found && agProbe.output) {
        versions.antigravity = agProbe.output;
        collector.pass(section, "Antigravity.app version", agProbe.output);
      } else {
        collector.skip(section, "Antigravity.app version", "could not read Info.plist");
      }
    } else {
      collector.skip(
        section,
        "Antigravity.app version",
        "/Applications/Antigravity.app not installed on this host",
      );
    }
  } else {
    const agCli = probeCommand("antigravity", ["--version"], root);
    if (agCli.found) {
      const ver = agCli.output.split(/\r?\n/)[0];
      versions.antigravity = ver;
      collector.pass(section, "antigravity --version", ver);
    } else {
      collector.skip(
        section,
        "antigravity --version",
        "antigravity binary not installed on this host",
      );
    }
  }

  return versions;
}

// ---------------------------------------------------------------------------
// Main
// ---------------------------------------------------------------------------
function main() {
  const opts = parseArgs(process.argv.slice(2));
  const bashBin = findBash();
  const hqHookBin = resolveHqHookBin(opts.hqHookBin);
  const collector = createCollector();

  checkSessionIdentity(opts.root, bashBin, collector);
  checkNativeHqHookAndLedger(opts.root, hqHookBin, opts.ledgerRoot, bashBin, collector);
  const collisions = checkBuiltinCollisions(opts.root, collector);
  checkClaudeDesktopGuards(opts.root, collector);
  const catalog = checkAntigravityCatalog(opts.root, hqHookBin, collector);
  const liveVersions = checkLiveRuntimeProbes(opts.root, collector);

  const passed = collector.checks.filter((c) => c.status === "pass").length;
  const failed = collector.checks.filter((c) => c.status === "fail").length;
  const skipped = collector.checks.filter((c) => c.status === "skip").length;

  const summary = {
    root: opts.root,
    platform: process.platform,
    hqHookBin: hqHookBin || null,
    passed,
    failed,
    skipped,
    status: failed === 0 ? "PASS" : "FAIL",
    liveVersions,
    collisions: collisions.perRuntime,
    catalog,
    checks: collector.checks,
  };

  if (opts.json) {
    console.log(JSON.stringify(summary, null, 2));
  } else {
    console.log(`=== Four-Runtime Canary (${summary.status}) ===`);
    console.log(`Root: ${opts.root}`);
    console.log(`Platform: ${process.platform}`);
    console.log(`hq-hook: ${hqHookBin || "(not found)"}`);
    let lastSection = "";
    for (const c of collector.checks) {
      if (c.section !== lastSection) {
        console.log(`\n[${c.section}]`);
        lastSection = c.section;
      }
      const tag = c.status === "pass" ? "PASS" : c.status === "fail" ? "FAIL" : "SKIP";
      console.log(`  ${tag}  ${c.name}${c.detail ? ` — ${c.detail}` : ""}`);
    }
    console.log(
      `\nSummary: ${passed} passed, ${failed} failed, ${skipped} skipped -> ${summary.status}`,
    );
  }

  process.exit(failed === 0 ? 0 : 1);
}

main();
