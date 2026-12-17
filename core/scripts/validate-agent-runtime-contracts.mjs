#!/usr/bin/env node

import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

const DESCRIPTION_MAX_LENGTH = 140;
const SKILL_DESCRIPTION_MAX_LENGTH = 200;
const COMPATIBILITY_MAX_LENGTH = 500;
const ALLOWED_RUNTIMES = new Set([
  "claude",
  "claude-desktop",
  "codex",
  "grok",
  "antigravity",
]);
const ALLOWED_METADATA_HQ_KEYS = new Set([
  "hq_runtimes",
  "hq_requires",
  "hq_collisions",
]);
const CLAUDE_DESKTOP_ONLY_SKILLS = new Set([
  "archive-finished",
  "handoff-all",
  "handoff-and-archive",
  "overnight",
  "restart-sessions",
  "resume-all",
]);
const CLAUDE_DESKTOP_GUARD_HEADING = "## Runtime guard (Claude Desktop only)";
const CODEX_CLEANED_SKILLS = new Set([
  "cleanup",
  "deploy",
  "hq-secrets",
  "import-context",
  "recover-session",
  "review",
  "search",
  "setup",
]);
const CODEX_FS_COMMAND_PATTERN =
  /^\s*(?:cd|ls|cat|rm|cp|mv|mkdir|rmdir|touch|chmod|find|rg|grep|head|tail|sed|awk|bash|sh|node|python[3]?|jq|git\s+-C)\b/;
const CODEX_VAR_PATH_OPERAND_PATTERN =
  /(?:\$[A-Za-z_][A-Za-z0-9_]*|\$\{[A-Za-z_][A-Za-z0-9_:-]*\})\//;
const ANTIGRAVITY_OPAQUE_TOOL_CHECK_SKILLS = new Set([
  "hq-ship",
  "join-meeting",
  "dm-bind",
  "setup",
  "super-conductor",
]);
const ANTIGRAVITY_OPAQUE_TOOL_PROHIBITION_PATTERN =
  /\b(?:do not|don't|never|avoid|blocked|fail-closed|fails closed|forbidden|unavailable)\b/i;
const ANTIGRAVITY_OPAQUE_TOOL_CALL_PATTERNS = [
  { tool: "run_workflow", pattern: /`run_workflow`|\brun_workflow\s*\(/ },
  { tool: "swarm", pattern: /`swarm`|\bswarm\s*\(/ },
  { tool: "define_subagent", pattern: /`define_subagent`|\bdefine_subagent\s*\(/ },
  {
    tool: "manage_task(send_input)",
    pattern: /manage_task\s*\(\s*["']?send_input|Action\s*[:=]\s*["']send_input["']/,
  },
];
const CROSS_RUNTIME_FALLBACK_SPECS = new Map([
  [
    "outpost-host",
    {
      checks: [
        { pattern: /CLAUDE_PLUGIN_ROOT/, label: "CLAUDE_PLUGIN_ROOT lookup" },
        {
          pattern: /\.claude\/skills\/outpost-host\/host-app\.sh/,
          label: ".claude/skills/outpost-host/host-app.sh fallback",
        },
        {
          pattern: /skills\/outpost-host\/host-app\.sh/,
          label: "skills/outpost-host/host-app.sh fallback",
        },
      ],
      remediation:
        "Restore the cross-runtime host-app.sh resolution fallback chain (CLAUDE_PLUGIN_ROOT -> CLAUDE_PROJECT_DIR -> .claude/skills/outpost-host/host-app.sh -> skills/outpost-host/host-app.sh).",
    },
  ],
  [
    "checkpoint",
    {
      checks: [
        {
          pattern: /core\/scripts\/lib\/session-id\.sh/,
          label: "core/scripts/lib/session-id.sh cross-runtime session id helper",
        },
      ],
      remediation:
        "Restore core/scripts/lib/session-id.sh session ID resolution so checkpoint works across Claude, Codex, Grok, and Antigravity.",
    },
  ],
  [
    "publish-docs",
    {
      checks: [
        { pattern: /Codex/i, label: "Codex CLI fallback" },
        { pattern: /Grok/i, label: "Grok Build fallback" },
        { pattern: /Antigravity/i, label: "Google Antigravity fallback" },
      ],
      remediation:
        "Restore the Codex CLI, Grok Build, and Google Antigravity fallback instructions for loading SKILL.md directly when Claude's Skill tool is unavailable.",
    },
  ],
  [
    "import-claude",
    {
      checks: [
        { pattern: /\/import-context/, label: "/import-context alias dispatch" },
        { pattern: /Grok/i, label: "Grok Build collision guidance" },
      ],
      remediation:
        "Restore the /import-context alias dispatch and Grok Build built-in collision note in import-claude/SKILL.md.",
    },
  ],
  [
    "settings-override",
    {
      checks: [
        { pattern: /\.codex\/config\.toml/, label: "Codex .codex/config.toml routing" },
        { pattern: /\.agents\//, label: "Antigravity .agents/ routing" },
        { pattern: /\.grok\/settings\.toml/, label: "Grok .grok/settings.toml routing" },
      ],
      remediation:
        "Restore per-harness settings routing for Codex (.codex/config.toml), Antigravity (.agents/), and Grok (.grok/settings.toml).",
    },
  ],
]);
const YAML_PARSER_PACKAGE = "js-yaml";
const YAML_PARSER_VERSION = "4.1.0";
const YAML_PARSER_ROOT_ENV = "HQ_AGENT_RUNTIME_PARSER_ROOT";
const REQUIRE = createRequire(import.meta.url);
const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
const VALIDATOR_SCRIPT = path.join(SCRIPT_DIR, "validate-agent-runtime-contracts.mjs");
const SHELL_FENCE_PATTERN = /^```(?:bash|sh|shell|zsh)\s*$/i;
const SCRIPT_COMMAND_PATTERN = /^(?:(nohup)\s+)?(?:(bash|sh)\s+)?((?:\.\/)?(?:core|\.claude)\/[^\s'"\\]+\.sh)(?=\s|$)/;
const EMBEDDED_SCRIPT_PATH_PATTERN = /(?:\.\/)?(?:core|\.claude)\/[^\s'"\\)]+\.sh/;
let YAML_PARSER = null;

// These commands are examples, diagnostics, or user-approved mutations rather
// than unattended skill automation. Keep entries exact and explain why widening
// the skill's Bash permissions would be less safe than preserving the prompt.
const INTENTIONALLY_APPROVAL_GATED_COMMANDS = new Map([
  [
    ".claude/skills/brainstorm/SKILL.md::.claude/skills/_shared/journal.sh",
    "The runtime-selected project journal remains approval-gated.",
  ],
  [
    ".claude/skills/checkpoint/SKILL.md::.claude/skills/_shared/journal.sh",
    "The runtime-selected project journal remains approval-gated.",
  ],
  [
    ".claude/skills/convert-codex/SKILL.md::bash core/scripts/convert-codex.sh",
    "The same entry point can apply runtime configuration changes, so it keeps an approval prompt.",
  ],
  [
    ".claude/skills/idea/SKILL.md::hq mesh",
    "Work Mesh writes are best-effort cloud updates and remain approval-gated.",
  ],
  [
    ".claude/skills/journal/SKILL.md::core/scripts/session-journal.sh",
    "Session journal writes target runtime-selected company and project state.",
  ],
  [
    ".claude/skills/plan/SKILL.md::.claude/skills/_shared/journal.sh",
    "The runtime-selected project journal remains approval-gated.",
  ],
  [
    ".claude/skills/plan/SKILL.md::hq mesh",
    "Work Mesh writes are best-effort cloud updates and remain approval-gated.",
  ],
  [
    ".claude/skills/resumework/SKILL.md::bash core/scripts/hq-session.sh",
    "Session context mutation remains visible and approval-gated.",
  ],
  [
    ".claude/skills/run/SKILL.md::hq mesh",
    "Work Mesh reads and writes remain approval-gated at the network boundary.",
  ],
  [
    ".claude/skills/startwork/SKILL.md::bash core/scripts/hq-session.sh",
    "Session context mutation remains visible and approval-gated.",
  ],
  [
    "core/packages/hq-pack-cowork/skills/hq-cowork-install/SKILL.md::core/packages/hq-pack-cowork/scripts/install-cowork-plugin.sh",
    "Installing a host plugin is intentionally an approval-gated machine mutation.",
  ],
  [
    ".claude/skills/deploy/SKILL.md::path:.claude/skills/deploy/scripts/resolve-deploy-api.sh",
    "The command is embedded in assignment syntax, which cannot use a path-only literal prefix.",
  ],
  [
    ".claude/skills/deploy/SKILL.md::path:core/scripts/hook-lib.sh",
    "Sourcing a shared library changes the current shell and remains approval-gated.",
  ],
  [
    ".claude/skills/deploy/SKILL.md::path:.claude/skills/deploy/scripts/og-inject.sh",
    "The command is embedded in assignment syntax, which cannot use a path-only literal prefix.",
  ],
  [
    ".claude/skills/deploy/SKILL.md::path:.claude/skills/deploy/scripts/route-host.sh",
    "The command is embedded in assignment syntax, which cannot use a path-only literal prefix.",
  ],
  [
    ".claude/skills/deploy/SKILL.md::path:.claude/skills/deploy/scripts/guardrails-check.sh",
    "The route-mode re-check is embedded in assignment syntax, which cannot use a path-only literal prefix.",
  ],
  [
    ".claude/skills/registry/SKILL.md::path:core/scripts/generate-index.sh",
    "The command follows a runtime-selected directory change and remains approval-gated.",
  ],
  [
    ".claude/skills/checkpoint/SKILL.md::path:core/scripts/lib/session-id.sh",
    "Sourcing session-id.sh inside a command substitution resolves the cross-runtime session id and cannot use a path-only literal prefix.",
  ],
  [
    ".claude/skills/outpost-host/SKILL.md::path:.claude/skills/outpost-host/host-app.sh",
    "The braced ${CLAUDE_PROJECT_DIR} fallback path cannot use a single fixed literal prefix; outpost-host also declares concrete Bash allow entries for host-app.sh.",
  ],
]);

class YamlSyntaxError extends Error {
  constructor(message, details) {
    super(message);
    this.name = "YamlSyntaxError";
    this.filePath = details.filePath;
    this.field = details.field || null;
    this.line = details.line;
    this.column = details.column;
    this.remediation = details.remediation || null;
  }
}

class ValidationError extends Error {
  constructor(message, details = {}) {
    super(message);
    this.name = "ValidationError";
    this.filePath = details.filePath || null;
    this.field = details.field || null;
    this.rule = details.rule || null;
    this.remediation = details.remediation || null;
    this.gaps = details.gaps || null;
  }
}

function normalizeNewlines(value) {
  return value.replace(/\r\n/g, "\n").replace(/\r/g, "\n");
}

function displayPath(filePath) {
  return String(filePath).replace(/\\/g, "/");
}

function readFile(filePath) {
  return fs.readFileSync(filePath, "utf8");
}

function fileExists(filePath) {
  try {
    fs.accessSync(filePath);
    return true;
  } catch {
    return false;
  }
}

function isDirectory(filePath) {
  try {
    return fs.statSync(filePath).isDirectory();
  } catch {
    return false;
  }
}

function listChildDirectories(dirPath) {
  if (!isDirectory(dirPath)) {
    return [];
  }

  try {
    return fs
      .readdirSync(dirPath)
      .map((entry) => path.join(dirPath, entry))
      .filter((entryPath) => isDirectory(entryPath))
      .sort();
  } catch {
    return [];
  }
}

function deterministicParserRoots(_rootPath, parserRoot) {
  const roots = [parserRoot || "", parserRoot ? path.join(parserRoot, "node_modules") : ""];

  return [...new Set(roots.filter((candidate) => candidate !== "").map((candidate) => path.resolve(candidate)))]
    .filter((candidate) => fileExists(candidate));
}

function installParserHelp() {
  return [
    `Install it explicitly with: node core/scripts/validate-agent-runtime-contracts.mjs install-parser --install-dir <dir>`,
    `Then rerun with ${YAML_PARSER_ROOT_ENV}=<dir>.`,
  ].join(" ");
}

function resolveNpmCliCandidates() {
  const nodeDir = path.dirname(process.execPath);
  return [
    path.join(nodeDir, "node_modules", "npm", "bin", "npm-cli.js"),
    path.join(nodeDir, "..", "lib", "node_modules", "npm", "bin", "npm-cli.js"),
    path.join(nodeDir, "..", "node_modules", "npm", "bin", "npm-cli.js"),
  ]
    .map((candidate) => path.resolve(candidate))
    .filter((candidate, index, values) => values.indexOf(candidate) === index);
}

function resolveNpmInstallInvocation() {
  for (const npmCliPath of resolveNpmCliCandidates()) {
    if (!fileExists(npmCliPath)) {
      continue;
    }

    return {
      command: process.execPath,
      args: [npmCliPath],
      label: `${process.execPath} ${npmCliPath}`,
    };
  }

  if (process.platform === "win32") {
    throw new ValidationError(
      `unable to locate npm-cli.js next to ${process.execPath}; cannot bootstrap ${YAML_PARSER_PACKAGE}@${YAML_PARSER_VERSION} safely on Windows`,
      {
        filePath: process.execPath,
      },
    );
  }

  return {
    command: "npm",
    args: [],
    label: "npm",
  };
}

function loadYamlParser(rootPath, parserRoot) {
  const attempted = [];
  const candidates = deterministicParserRoots(rootPath, parserRoot);

  for (const candidate of candidates) {
    try {
      const resolved = REQUIRE.resolve(YAML_PARSER_PACKAGE, { paths: [candidate] });
      return REQUIRE(resolved);
    } catch (error) {
      attempted.push(`${candidate}: ${error.code || error.message}`);
    }
  }

  throw new ValidationError(
    `unable to resolve maintained YAML parser "${YAML_PARSER_PACKAGE}@${YAML_PARSER_VERSION}" from deterministic roots (${attempted.join("; ") || "none"}). ${installParserHelp()}`,
  );
}

function installYamlParser(installDir) {
  if (!installDir) {
    throw new Error("install-parser requires --install-dir");
  }

  const resolvedInstallDir = path.resolve(installDir);
  const npmInvocation = resolveNpmInstallInvocation();
  fs.mkdirSync(resolvedInstallDir, { recursive: true });

  try {
    execFileSync(
      npmInvocation.command,
      [
        ...npmInvocation.args,
        "install",
        "--ignore-scripts",
        "--no-audit",
        "--no-fund",
        "--no-package-lock",
        "--no-save",
        "--prefix",
        resolvedInstallDir,
        `${YAML_PARSER_PACKAGE}@${YAML_PARSER_VERSION}`,
      ],
      {
        stdio: "inherit",
      },
    );
  } catch (error) {
    throw new ValidationError(
      `failed to install ${YAML_PARSER_PACKAGE}@${YAML_PARSER_VERSION} into ${resolvedInstallDir} using ${npmInvocation.label}: ${error.message}`,
      {
        filePath: resolvedInstallDir,
      },
    );
  }

  loadYamlParser(resolvedInstallDir, resolvedInstallDir);
  return resolvedInstallDir;
}

function parseYaml(source, filePath, options = {}) {
  const normalized = normalizeNewlines(source);
  const lineOffset = Number.isInteger(options.lineOffset) ? options.lineOffset : 0;

  try {
    return YAML_PARSER.load(normalized, {
      filename: filePath,
      json: false,
    });
  } catch (error) {
    throw toYamlSyntaxError(error, normalized, filePath, lineOffset);
  }
}

function toYamlSyntaxError(error, source, filePath, lineOffset = 0) {
  const markLine = typeof error?.mark?.line === "number" ? error.mark.line : 0;
  const markColumn =
    typeof error?.mark?.column === "number" ? error.mark.column : 0;
  const plainScalarProblem = detectPlainScalarColonSpace(source, markLine);
  let field =
    plainScalarProblem?.field || inferFieldFromLine(source, markLine) || null;
  let message = error?.reason || error?.message || "invalid YAML";
  let remediation = null;
  let column = markColumn + 1;

  if (plainScalarProblem) {
    message = 'plain scalars cannot contain ": " without quotes';
    remediation =
      'quote the value or use a block scalar, for example description: "foo: bar" or description: |-';
    column = plainScalarProblem.column;
    field = plainScalarProblem.field;
  } else if (message === "duplicated mapping key") {
    message = "duplicate YAML key";
  }

  return new YamlSyntaxError(message, {
    filePath,
    field,
    line: markLine + 1 + lineOffset,
    column,
    remediation,
  });
}

function inferFieldFromLine(source, zeroBasedLine) {
  const lines = source.split("\n");

  for (let index = Math.min(zeroBasedLine, lines.length - 1); index >= 0; index -= 1) {
    const trimmed = lines[index].trim();
    if (trimmed === "" || trimmed.startsWith("#")) {
      continue;
    }

    const match = /^\s*([A-Za-z0-9_-]+):/.exec(lines[index]);
    if (match) {
      return match[1];
    }
  }

  return null;
}

function detectPlainScalarColonSpace(source, zeroBasedLine) {
  const lines = source.split("\n");
  const rawLine = lines[zeroBasedLine] || "";
  const match = /^\s*([A-Za-z0-9_-]+):\s*(.+?)\s*$/.exec(rawLine);
  if (!match) {
    return null;
  }

  const value = match[2];
  if (
    value.startsWith('"') ||
    value.startsWith("'") ||
    value.startsWith("|") ||
    value.startsWith(">") ||
    value.startsWith("[") ||
    value.startsWith("{") ||
    value.startsWith("&") ||
    value.startsWith("*") ||
    value.startsWith("!")
  ) {
    return null;
  }

  const colonOffset = value.search(/:\s/);
  if (colonOffset === -1) {
    return null;
  }

  const keyOffset = rawLine.indexOf(`${match[1]}:`);
  const valueOffset = rawLine.indexOf(value, keyOffset + match[1].length + 1);
  return {
    field: match[1],
    column: valueOffset + colonOffset + 1,
  };
}

function extractFrontmatter(skillPath) {
  const source = normalizeNewlines(readFile(skillPath));
  if (!source.startsWith("---\n")) {
    throw new ValidationError("missing YAML frontmatter opening fence", {
      filePath: skillPath,
    });
  }

  const endOffset = source.indexOf("\n---\n", 4);
  if (endOffset === -1) {
    throw new ValidationError("missing YAML frontmatter closing fence", {
      filePath: skillPath,
    });
  }

  return {
    source: source.slice(4, endOffset),
    body: source.slice(endOffset + 5),
    bodyLineOffset: source.slice(0, endOffset + 5).split("\n").length,
    lineOffset: 1,
  };
}

function normalizeAllowedTools(value, skillPath) {
  if (value === undefined || value === null) {
    return [];
  }

  if (typeof value === "string") {
    const tools = value
      .split(",")
      .map((tool) => tool.trim())
      .filter((tool) => tool !== "");
    if (tools.length === 0) {
      throw new ValidationError("allowed-tools must not be empty", {
        filePath: skillPath,
        field: "allowed-tools",
      });
    }
    return tools;
  }

  if (Array.isArray(value)) {
    const tools = value.map((tool) => {
      if (typeof tool !== "string") {
        throw new ValidationError("allowed-tools list items must be strings", {
          filePath: skillPath,
          field: "allowed-tools",
        });
      }

      const trimmed = tool.trim();
      if (trimmed === "") {
        throw new ValidationError("allowed-tools list items must not be empty", {
          filePath: skillPath,
          field: "allowed-tools",
        });
      }
      return trimmed;
    });

    if (tools.length === 0) {
      throw new ValidationError("allowed-tools must not be empty", {
        filePath: skillPath,
        field: "allowed-tools",
      });
    }

    return tools;
  }

  throw new ValidationError("allowed-tools must be a string or a YAML list", {
    filePath: skillPath,
    field: "allowed-tools",
  });
}

function trimSentence(text) {
  const normalized = text.replace(/\s+/g, " ").trim();
  if (normalized === "") {
    return "";
  }

  const sentenceMatch = normalized.match(/^.*?[.!?](?=\s|$)/);
  let sentence = sentenceMatch ? sentenceMatch[0] : normalized;
  if (sentence.length <= DESCRIPTION_MAX_LENGTH) {
    return sentence;
  }

  const sliced = sentence.slice(0, DESCRIPTION_MAX_LENGTH);
  const lastSpace = sliced.lastIndexOf(" ");
  sentence = lastSpace > 20 ? sliced.slice(0, lastSpace) : sliced;
  return sentence.trimEnd();
}

function toDisplayName(skillName) {
  return skillName.replace(/-/g, " ");
}

function parseCommaList(value, field, skillPath, rule) {
  const tokens = value
    .split(",")
    .map((item) => item.trim())
    .filter((item) => item !== "");
  if (tokens.length === 0) {
    throw new ValidationError(`${field} must contain at least one non-empty entry`, {
      filePath: skillPath,
      field,
      rule,
      remediation: `Provide a comma-separated string of valid values for ${field}.`,
    });
  }
  return tokens;
}

function validateFrontmatterMetadata(data, skillPath) {
  let compatibility = null;
  if (data.compatibility !== undefined) {
    if (typeof data.compatibility !== "string" || data.compatibility.trim() === "") {
      throw new ValidationError("compatibility must be a non-empty string", {
        filePath: skillPath,
        field: "compatibility",
        rule: "compatibility-contract",
        remediation: `Set compatibility to a non-empty string (<= ${COMPATIBILITY_MAX_LENGTH} characters) describing supported runtimes and prerequisites.`,
      });
    }
    compatibility = data.compatibility.trim();
    if (compatibility.length > COMPATIBILITY_MAX_LENGTH) {
      throw new ValidationError(
        `compatibility exceeds ${COMPATIBILITY_MAX_LENGTH} characters (${compatibility.length} chars)`,
        {
          filePath: skillPath,
          field: "compatibility",
          rule: "compatibility-contract",
          remediation: `Shorten compatibility to <= ${COMPATIBILITY_MAX_LENGTH} characters per the agentskills.io specification.`,
        },
      );
    }
  }

  let metadataMap = null;
  let hqRuntimes = null;
  let hqRequires = null;
  let hqCollisions = null;

  if (data.metadata !== undefined) {
    if (!data.metadata || Array.isArray(data.metadata) || typeof data.metadata !== "object") {
      throw new ValidationError("metadata must be a flat YAML mapping of string values", {
        filePath: skillPath,
        field: "metadata",
        rule: "metadata-hq-contract",
        remediation:
          'Define metadata as a flat key-value map of strings (e.g. metadata:\n  hq_runtimes: "claude,codex,grok,antigravity").',
      });
    }

    metadataMap = {};
    for (const [key, rawValue] of Object.entries(data.metadata)) {
      if (typeof rawValue !== "string" || rawValue.trim() === "") {
        throw new ValidationError(
          `metadata.${key} must be a non-empty flat string value`,
          {
            filePath: skillPath,
            field: `metadata.${key}`,
            rule: "metadata-hq-contract",
            remediation: `Change metadata.${key} to a non-empty comma-separated string (agentskills.io metadata values must be strings).`,
          },
        );
      }
      if (key.startsWith("hq_") && !ALLOWED_METADATA_HQ_KEYS.has(key)) {
        throw new ValidationError(
          `unknown metadata key "${key}"; allowed HQ keys are ${[...ALLOWED_METADATA_HQ_KEYS].join(", ")}`,
          {
            filePath: skillPath,
            field: `metadata.${key}`,
            rule: "metadata-hq-contract",
            remediation: `Rename or remove metadata.${key}; supported flat HQ keys are hq_runtimes, hq_requires, and hq_collisions.`,
          },
        );
      }
      metadataMap[key] = rawValue.trim();
    }

    if (metadataMap.hq_runtimes !== undefined) {
      hqRuntimes = parseCommaList(
        metadataMap.hq_runtimes,
        "metadata.hq_runtimes",
        skillPath,
        "metadata-hq-contract",
      );
      for (const runtime of hqRuntimes) {
        if (!ALLOWED_RUNTIMES.has(runtime)) {
          throw new ValidationError(
            `metadata.hq_runtimes contains unknown runtime "${runtime}"`,
            {
              filePath: skillPath,
              field: "metadata.hq_runtimes",
              rule: "metadata-hq-contract",
              remediation: `Use only supported runtime identifiers: ${[...ALLOWED_RUNTIMES].join(", ")}.`,
            },
          );
        }
      }
    }

    if (metadataMap.hq_requires !== undefined) {
      hqRequires = parseCommaList(
        metadataMap.hq_requires,
        "metadata.hq_requires",
        skillPath,
        "metadata-hq-contract",
      );
    }

    if (metadataMap.hq_collisions !== undefined) {
      hqCollisions = parseCommaList(
        metadataMap.hq_collisions,
        "metadata.hq_collisions",
        skillPath,
        "metadata-hq-contract",
      );
      for (const entry of hqCollisions) {
        const match = /^([a-z0-9-]+):([a-z0-9-]+)$/.exec(entry);
        if (!match || !ALLOWED_RUNTIMES.has(match[1])) {
          throw new ValidationError(
            `metadata.hq_collisions entry "${entry}" must use "<runtime>:<command>" format with a valid runtime`,
            {
              filePath: skillPath,
              field: "metadata.hq_collisions",
              rule: "metadata-hq-contract",
              remediation: `Format each collision entry as "<runtime>:<command>" (for example "antigravity:learn" or "claude:review,codex:review").`,
            },
          );
        }
      }
    }
  }

  return { compatibility, metadataMap, hqRuntimes, hqRequires, hqCollisions };
}

function parseSkillMetadata(skillPath) {
  const frontmatter = extractFrontmatter(skillPath);
  const data = parseYaml(frontmatter.source, skillPath, {
    lineOffset: frontmatter.lineOffset,
  });

  if (!data || Array.isArray(data) || typeof data !== "object") {
    throw new ValidationError("frontmatter must be a YAML mapping", {
      filePath: skillPath,
    });
  }

  const name = typeof data.name === "string" ? data.name.trim() : "";
  const description =
    typeof data.description === "string" ? data.description.trim() : "";

  if (name === "") {
    throw new ValidationError("name must be a non-empty string", {
      filePath: skillPath,
      field: "name",
    });
  }

  if (description === "") {
    throw new ValidationError("description must be a non-empty string", {
      filePath: skillPath,
      field: "description",
    });
  }

  if (description.length > SKILL_DESCRIPTION_MAX_LENGTH) {
    throw new ValidationError(
      `description exceeds ${SKILL_DESCRIPTION_MAX_LENGTH} characters (${description.length} chars)`,
      {
        filePath: skillPath,
        field: "description",
        rule: "description-max-length",
        remediation: `Shorten the frontmatter description to <= ${SKILL_DESCRIPTION_MAX_LENGTH} characters so skill listings stay within cross-runtime context budgets.`,
      },
    );
  }

  const crossRuntime = validateFrontmatterMetadata(data, skillPath);

  return {
    filePath: skillPath,
    name,
    description,
    allowedTools: normalizeAllowedTools(data["allowed-tools"], skillPath),
    displayName: toDisplayName(name),
    shortDescription: trimSentence(description),
    body: frontmatter.body,
    bodyLineOffset: frontmatter.bodyLineOffset,
    ...crossRuntime,
  };
}

function joinShellContinuation(lines, startIndex) {
  let command = lines[startIndex].trim();
  let index = startIndex;

  while (command.endsWith("\\") && index + 1 < lines.length) {
    command = `${command.slice(0, -1).trimEnd()} ${lines[index + 1].trim()}`;
    index += 1;
  }

  return { command, endIndex: index };
}

function normalizeScriptCommand(command) {
  let candidate = command.trim().replace(/^\$\s+/, "");
  candidate = candidate.replace(/^\(\s*/, "");

  const match = SCRIPT_COMMAND_PATTERN.exec(candidate);
  if (match) {
    const prefix = [match[1], match[2], match[3]].filter(Boolean).join(" ");
    return {
      command: candidate,
      path: match[3],
      prefix,
      suggestedRule: `Bash(${prefix}:*)`,
      complex: false,
    };
  }

  if (/^(?:echo|printf|cp|chmod|test|\[|if|elif)\b/.test(candidate)) {
    return null;
  }

  const embeddedMatch = EMBEDDED_SCRIPT_PATH_PATTERN.exec(candidate);
  if (!embeddedMatch) {
    return null;
  }

  const scriptPath = embeddedMatch[0];
  const prefix = candidate.slice(0, embeddedMatch.index + scriptPath.length);
  return {
    command: candidate,
    path: scriptPath,
    prefix,
    suggestedRule: `Bash(${prefix}:*)`,
    complex: true,
  };
}

function collectPermissionCommands(skillPath) {
  const lines = normalizeNewlines(readFile(skillPath)).split("\n");
  const commands = [];
  let inShellFence = false;

  for (let index = 0; index < lines.length; index += 1) {
    const trimmed = lines[index].trim();
    if (!inShellFence && SHELL_FENCE_PATTERN.test(trimmed)) {
      inShellFence = true;
      continue;
    }
    if (inShellFence && trimmed.startsWith("```")) {
      inShellFence = false;
      continue;
    }
    if (!inShellFence || trimmed === "" || trimmed.startsWith("#")) {
      continue;
    }

    const startLine = index + 1;
    const logical = joinShellContinuation(lines, index);
    index = logical.endIndex;
    const normalized = normalizeScriptCommand(logical.command);
    if (normalized) {
      commands.push({ ...normalized, line: startLine });
    }
  }

  return commands;
}

function permissionAllowlistKey(rootPath, skillPath, commandPrefix) {
  return `${path.relative(rootPath, skillPath).replace(/\\/g, "/")}::${commandPrefix}`;
}

function validateSkillPermissions(rootPath, metadata) {
  let commandCount = 0;
  const gaps = [];

  for (const command of collectPermissionCommands(metadata.filePath)) {
    commandCount += 1;
    if (metadata.allowedTools.includes(command.suggestedRule)) {
      continue;
    }

    const allowlistKey = permissionAllowlistKey(
      rootPath,
      metadata.filePath,
      command.prefix,
    );
    const rationale = INTENTIONALLY_APPROVAL_GATED_COMMANDS.get(allowlistKey);
    const pathRationale = command.complex
      ? INTENTIONALLY_APPROVAL_GATED_COMMANDS.get(
          permissionAllowlistKey(
            rootPath,
            metadata.filePath,
            `path:${command.path}`,
          ),
        )
      : null;
    if (
      (typeof rationale === "string" && rationale.trim() !== "") ||
      (typeof pathRationale === "string" && pathRationale.trim() !== "")
    ) {
      continue;
    }

    const unrestrictedBash = metadata.allowedTools.includes("Bash")
      ? " Unrestricted Bash does not satisfy concrete command coverage."
      : "";
    gaps.push({
      filePath: metadata.filePath,
      line: command.line,
      command: command.command,
      suggestedRule: command.suggestedRule,
      unrestrictedBash,
    });
  }

  return { commandCount, gaps };
}

function emitOpenAiYaml(metadata) {
  return [
    "interface:",
    "  display_name: >-",
    `    ${metadata.displayName}`,
    "  short_description: >-",
    `    ${metadata.shortDescription}`,
    "",
  ].join("\n");
}

function validateOpenAiYaml(skillDir, metadata) {
  const generated = emitOpenAiYaml(metadata);
  const generatedPath = path.join(skillDir, "agents", "openai.yaml");
  const parsedGenerated = parseYaml(generated, generatedPath);
  if (
    !parsedGenerated ||
    typeof parsedGenerated !== "object" ||
    Array.isArray(parsedGenerated) ||
    !parsedGenerated.interface ||
    typeof parsedGenerated.interface !== "object"
  ) {
    throw new ValidationError(
      "generated agents/openai.yaml must contain interface mapping",
      { filePath: generatedPath },
    );
  }

  if (!fileExists(generatedPath)) {
    return;
  }

  const existing = parseYaml(readFile(generatedPath), generatedPath);
  if (
    !existing ||
    typeof existing !== "object" ||
    Array.isArray(existing) ||
    !existing.interface ||
    typeof existing.interface !== "object"
  ) {
    throw new ValidationError(
      "agents/openai.yaml must contain interface mapping",
      { filePath: generatedPath },
    );
  }

  for (const field of ["display_name", "short_description"]) {
    if (
      typeof existing.interface[field] !== "string" ||
      existing.interface[field].trim() === ""
    ) {
      throw new ValidationError(
        `agents/openai.yaml interface.${field} must be a non-empty string`,
        {
          filePath: generatedPath,
          field: `interface.${field}`,
        },
      );
    }
  }
}

function parsePackageManifest(packagePath) {
  const manifestPath = path.join(packagePath, "package.yaml");
  const manifest = parseYaml(readFile(manifestPath), manifestPath);
  const contributes =
    manifest && typeof manifest === "object" && !Array.isArray(manifest)
      ? manifest.contributes
      : null;

  if (!contributes || typeof contributes !== "object" || Array.isArray(contributes)) {
    return [];
  }

  const skills = contributes.skills;
  if (skills == null) {
    return [];
  }

  if (!Array.isArray(skills)) {
    throw new ValidationError("contributes.skills must be a YAML list", {
      filePath: manifestPath,
      field: "contributes.skills",
    });
  }

  return skills.map((skillName, index) => {
    if (typeof skillName !== "string" || skillName.trim() === "") {
      throw new ValidationError(
        `contributes.skills[${index}] must be a non-empty string`,
        {
          filePath: manifestPath,
          field: "contributes.skills",
        },
      );
    }
    return skillName.trim();
  });
}

function collectRootSurface(rootPath) {
  const skillsRoot = path.join(rootPath, ".claude", "skills");
  const skillFiles = listChildDirectories(skillsRoot)
    .map((skillDir) => path.join(skillDir, "SKILL.md"))
    .filter((skillPath) => fileExists(skillPath));

  return [
    {
      id: "root",
      label: path.relative(rootPath, skillsRoot) || ".claude/skills",
      skillFiles,
    },
  ];
}

function collectPackageSurfaces(rootPath) {
  const packagesRoot = path.join(rootPath, "core", "packages");
  if (!isDirectory(packagesRoot)) {
    return [];
  }

  const surfaces = [];
  for (const packageDir of listChildDirectories(packagesRoot)) {
    const manifestPath = path.join(packageDir, "package.yaml");
    if (!fileExists(manifestPath)) {
      continue;
    }

    const packageName = path.basename(packageDir);
    const skillNames = parsePackageManifest(packageDir);
    const skillFiles = [];

    for (const skillName of skillNames) {
      const skillPath = path.join(packageDir, "skills", skillName, "SKILL.md");
      if (!fileExists(skillPath)) {
        throw new ValidationError(
          `package declares contributed skill "${skillName}" but ${path.relative(rootPath, skillPath)} is missing`,
          {
            filePath: manifestPath,
            field: "contributes.skills",
          },
        );
      }
      skillFiles.push(skillPath);
    }

    surfaces.push({
      id: `package:${packageName}`,
      label: path.relative(rootPath, packageDir),
      skillFiles,
    });
  }

  return surfaces;
}

function collectPluginSurface(pluginDir) {
  if (!pluginDir) {
    return [];
  }
  const skillsRoot = path.join(pluginDir, "skills");
  const skillFiles = listChildDirectories(skillsRoot)
    .map((skillDir) => path.join(skillDir, "SKILL.md"))
    .filter((skillPath) => fileExists(skillPath));
  return [
    {
      id: "plugin:hq",
      label: `${displayPath(pluginDir)} skills`,
      skillFiles,
    },
  ];
}

function formatError(error) {
  if (error instanceof YamlSyntaxError) {
    const lines = [
      `ERROR ${displayPath(error.filePath)}`,
      `  field: ${error.field || "frontmatter"}`,
      `  parser: line ${error.line}, column ${error.column}: ${error.message}`,
    ];
    if (error.remediation) {
      lines.push(`  remediation: ${error.remediation}`);
    }
    return lines.join("\n");
  }

  if (error instanceof ValidationError) {
    if (Array.isArray(error.gaps)) {
      return error.gaps
        .map(
          (gap) =>
            `ERROR ${displayPath(gap.filePath)}\n  field: allowed-tools\n  permission gap for command at line ${gap.line}: ${gap.command}\n  missing rule: ${gap.suggestedRule}\n  suggested narrow allow entry: ${gap.suggestedRule}.${gap.unrestrictedBash}`,
        )
        .join("\n");
    }
    const lines = [
      `ERROR ${error.filePath ? displayPath(error.filePath) : "(unknown file)"}`,
    ];
    if (error.rule) {
      lines.push(`  rule: ${error.rule}`);
    }
    if (error.field) {
      lines.push(`  field: ${error.field}`);
    }
    lines.push(`  validation: ${error.message}`);
    if (error.remediation) {
      lines.push(`  remediation: ${error.remediation}`);
    }
    return lines.join("\n");
  }

  if (error instanceof Error) {
    return `ERROR ${error.message}`;
  }

  return `ERROR ${String(error)}`;
}

// The name a host exposes a skill under. A directory called `<scope>:<skill>`
// is a scoped mirror written by the pack and company installers, and the host
// lists it as `<scope>:<skill>` no matter what `name:` says inside. So
// `.claude/skills/architect` and `.claude/skills/hq-pack-engineering:architect`
// are two skills with two names, not one name declared twice.
function exposedSkillName(skillPath, declaredName) {
  const dirName = path.basename(path.dirname(skillPath));
  return dirName.endsWith(`:${declaredName}`) ? dirName : declaredName;
}

function isScopedMirror(skillPath, declaredName) {
  const dirName = path.basename(path.dirname(skillPath));
  return dirName.endsWith(`:${declaredName}`);
}

function loadBuiltinCollisionRegistry(rootPath) {
  const registryPath = path.join(
    rootPath,
    "core",
    "settings",
    "runtime-builtin-collisions.json",
  );
  if (!fileExists(registryPath)) {
    return null;
  }

  let parsed;
  try {
    parsed = JSON.parse(readFile(registryPath));
  } catch (error) {
    throw new ValidationError(`invalid JSON in collision registry: ${error.message}`, {
      filePath: registryPath,
      rule: "builtin-collision-registry",
      remediation: "Fix JSON syntax in core/settings/runtime-builtin-collisions.json.",
    });
  }

  if (!parsed || typeof parsed !== "object" || !parsed.runtimes || typeof parsed.runtimes !== "object") {
    throw new ValidationError("collision registry must contain a runtimes object", {
      filePath: registryPath,
      field: "runtimes",
      rule: "builtin-collision-registry",
      remediation: "Define top-level runtimes mapping in core/settings/runtime-builtin-collisions.json.",
    });
  }

  const commandToRuntimes = new Map();
  for (const [runtime, cfg] of Object.entries(parsed.runtimes)) {
    if (!cfg || !Array.isArray(cfg.commands)) {
      throw new ValidationError(`collision registry runtime "${runtime}" must have a commands array`, {
        filePath: registryPath,
        field: `runtimes.${runtime}.commands`,
        rule: "builtin-collision-registry",
        remediation: `Provide a string array for runtimes.${runtime}.commands in core/settings/runtime-builtin-collisions.json.`,
      });
    }
    for (const cmd of cfg.commands) {
      if (typeof cmd !== "string" || cmd.trim() === "") {
        continue;
      }
      if (!commandToRuntimes.has(cmd)) {
        commandToRuntimes.set(cmd, []);
      }
      commandToRuntimes.get(cmd).push({ runtime, label: cfg.label || runtime });
    }
  }

  return { registryPath, runtimes: parsed.runtimes, commandToRuntimes };
}

function validateCodexVarPathOperands(metadata) {
  const lines = normalizeNewlines(metadata.body).split("\n");
  let inShellFence = false;

  for (let index = 0; index < lines.length; index += 1) {
    const trimmed = lines[index].trim();
    if (!inShellFence && SHELL_FENCE_PATTERN.test(trimmed)) {
      inShellFence = true;
      continue;
    }
    if (inShellFence && trimmed.startsWith("```")) {
      inShellFence = false;
      continue;
    }
    if (!inShellFence || trimmed === "" || trimmed.startsWith("#")) {
      continue;
    }

    if (
      CODEX_FS_COMMAND_PATTERN.test(trimmed) &&
      CODEX_VAR_PATH_OPERAND_PATTERN.test(trimmed)
    ) {
      const lineNo = metadata.bodyLineOffset + index;
      throw new ValidationError(
        `literal bash block at line ${lineNo} uses blocked Codex $VAR/ path operand: ${trimmed}`,
        {
          filePath: metadata.filePath,
          field: "body",
          rule: "codex-blocked-var-path-operand",
          remediation:
            "Replace shell variable path operands ($VAR/...) with literal absolute or HQ-root-relative paths (Codex PreToolUse scope hooks cannot expand $VAR in path operands).",
        },
      );
    }
  }
}

function validateAntigravityOpaqueTools(metadata) {
  const lines = normalizeNewlines(metadata.body).split("\n");
  for (let index = 0; index < lines.length; index += 1) {
    const line = lines[index];
    if (ANTIGRAVITY_OPAQUE_TOOL_PROHIBITION_PATTERN.test(line)) {
      continue;
    }
    for (const { tool, pattern } of ANTIGRAVITY_OPAQUE_TOOL_CALL_PATTERNS) {
      if (pattern.test(line)) {
        const lineNo = metadata.bodyLineOffset + index;
        throw new ValidationError(
          `line ${lineNo} instructs calling fail-closed Antigravity opaque tool "${tool}"`,
          {
            filePath: metadata.filePath,
            field: "body",
            rule: "antigravity-opaque-tool-instruction",
            remediation: `Remove instructions to call "${tool}" in Antigravity (hq-hook fails closed on run_workflow, swarm, define_subagent, and manage_task(send_input)); use modelled tools such as run_command, invoke_subagent, schedule, or update_steps instead.`,
          },
        );
      }
    }
  }
}

function validateCrossRuntimeFallbacks(metadata) {
  const spec = CROSS_RUNTIME_FALLBACK_SPECS.get(metadata.name);
  if (!spec) {
    return;
  }
  const fullText = `${metadata.description}\n${metadata.compatibility || ""}\n${metadata.body}`;
  for (const check of spec.checks) {
    if (!check.pattern.test(fullText)) {
      throw new ValidationError(
        `skill "${metadata.name}" is missing required cross-runtime fallback: ${check.label}`,
        {
          filePath: metadata.filePath,
          field: "body",
          rule: "cross-runtime-fallback-required",
          remediation: spec.remediation,
        },
      );
    }
  }
}

function validateSuperConductorGuard(metadata) {
  const reject = (field, message) => {
    throw new ValidationError(`super-conductor: ${message}`, {
      filePath: metadata.filePath,
      field,
      rule: "super-conductor-runtime-guard",
      remediation:
        'Set metadata.hq_runtimes to "claude,codex,grok,antigravity", metadata.hq_requires to "hq-cli", keep mcp__ccd_* out of allowed-tools, remove any Claude-Desktop-only refusal guard, and document all 4 runtimes + hq conductor.',
    });
  };
  if (metadata.hqRuntimes?.join(",") !== "claude,codex,grok,antigravity") {
    reject("metadata.hq_runtimes", "expected claude,codex,grok,antigravity");
  }
  if (metadata.hqRequires?.join(",") !== "hq-cli") {
    reject("metadata.hq_requires", "expected hq-cli only (no host-specific mcp__ccd_* requirement)");
  }
  const tools = Array.isArray(metadata.allowedTools)
    ? metadata.allowedTools
    : typeof metadata.allowedTools === "string"
      ? metadata.allowedTools.split(",").map((t) => t.trim()).filter(Boolean)
      : [];
  if (tools.some((t) => t.includes("mcp__ccd_"))) {
    reject(
      "allowed-tools",
      "must not list mcp__ccd_* tools (hq-hook antigravity-catalog classifies skills with mcp__ccd_* as Claude-Desktop-only)",
    );
  }
  if (
    metadata.body.includes(CLAUDE_DESKTOP_GUARD_HEADING) ||
    metadata.body.includes("## Runtime guard (desktop apps)")
  ) {
    reject("body", "must not contain a Claude-Desktop-only or desktop-apps refusal guard");
  }
  for (const token of [
    "Claude",
    "Codex",
    "Grok",
    "Antigravity",
    "hq conductor state",
    "hq conductor drain",
    "hq conductor promote",
  ]) {
    if (!metadata.body.includes(token)) {
      reject("body", `missing required 4-runtime contract token "${token}"`);
    }
  }
}

function validateSkillCrossRuntimeContracts(metadata, surface, collisionRegistry) {
  const isUnscopedRootSkill =
    surface.id === "root" && !isScopedMirror(metadata.filePath, metadata.name);
  const enforceCoreMetadata = Boolean(collisionRegistry) && isUnscopedRootSkill;

  if (enforceCoreMetadata) {
    if (!metadata.compatibility) {
      throw new ValidationError(
        `shipped core skill "${metadata.name}" is missing frontmatter compatibility field`,
        {
          filePath: metadata.filePath,
          field: "compatibility",
          rule: "core-skill-metadata-required",
          remediation: `Add a frontmatter compatibility string (<= ${COMPATIBILITY_MAX_LENGTH} chars) listing supported runtimes and prerequisites.`,
        },
      );
    }
    if (!metadata.hqRuntimes || metadata.hqRuntimes.length === 0) {
      throw new ValidationError(
        `shipped core skill "${metadata.name}" is missing frontmatter metadata.hq_runtimes`,
        {
          filePath: metadata.filePath,
          field: "metadata.hq_runtimes",
          rule: "core-skill-metadata-required",
          remediation:
            'Add metadata.hq_runtimes as a flat comma-separated string (e.g. "claude,codex,grok,antigravity" or "claude-desktop").',
        },
      );
    }
  }

  // Built-in slash collision check (whenever collision registry is present).
  if (collisionRegistry && isUnscopedRootSkill) {
    const collisions = collisionRegistry.commandToRuntimes.get(metadata.name) || [];
    const declared = new Set(metadata.hqCollisions || []);
    for (const { runtime, label } of collisions) {
      const expected = `${runtime}:${metadata.name}`;
      if (!declared.has(expected)) {
        throw new ValidationError(
          `skill "${metadata.name}" collides with built-in /${metadata.name} in ${runtime} (${label}) without declaring "${expected}" in metadata.hq_collisions`,
          {
            filePath: metadata.filePath,
            field: "metadata.hq_collisions",
            rule: "builtin-slash-collision",
            remediation: `Add "${expected}" to metadata.hq_collisions (comma-separated flat string) and document the fallback in compatibility.`,
          },
        );
      }
    }
  }

  if (isUnscopedRootSkill && metadata.name === "super-conductor") {
    validateSuperConductorGuard(metadata);
  }

  // Claude-Desktop-only runtime guard check.
  const isClaudeDesktopOnly =
    Array.isArray(metadata.hqRuntimes) &&
    metadata.hqRuntimes.length === 1 &&
    metadata.hqRuntimes[0] === "claude-desktop";

  if (isClaudeDesktopOnly || (enforceCoreMetadata && CLAUDE_DESKTOP_ONLY_SKILLS.has(metadata.name))) {
    if (!isClaudeDesktopOnly) {
      throw new ValidationError(
        `Claude-Desktop-only skill "${metadata.name}" must set metadata.hq_runtimes to "claude-desktop"`,
        {
          filePath: metadata.filePath,
          field: "metadata.hq_runtimes",
          rule: "claude-desktop-runtime-guard",
          remediation: 'Set metadata.hq_runtimes: "claude-desktop" in frontmatter.',
        },
      );
    }
    if (!metadata.body.includes(CLAUDE_DESKTOP_GUARD_HEADING)) {
      throw new ValidationError(
        `Claude-Desktop-only skill "${metadata.name}" is missing required "${CLAUDE_DESKTOP_GUARD_HEADING}" fail-fast section`,
        {
          filePath: metadata.filePath,
          field: "body",
          rule: "claude-desktop-runtime-guard",
          remediation: `Add a "${CLAUDE_DESKTOP_GUARD_HEADING}" section near the top of SKILL.md instructing non-Claude-Desktop runtimes to stop immediately.`,
        },
      );
    }
  }

  // Codex blocked $VAR/ path operand check for the 8 cleaned core skills.
  if (isUnscopedRootSkill && CODEX_CLEANED_SKILLS.has(metadata.name)) {
    validateCodexVarPathOperands(metadata);
  }

  // Antigravity opaque tool instruction check.
  if (isUnscopedRootSkill && ANTIGRAVITY_OPAQUE_TOOL_CHECK_SKILLS.has(metadata.name)) {
    validateAntigravityOpaqueTools(metadata);
  }

  // Cross-runtime fallback preservation check.
  if (enforceCoreMetadata && CROSS_RUNTIME_FALLBACK_SPECS.has(metadata.name)) {
    validateCrossRuntimeFallbacks(metadata);
  }
}

function validateAntigravitySurface(rootPath, { required = false } = {}) {
  const rulesPath = path.join(rootPath, ".agents", "rules", "hq.md");
  const duplicateHooksPath = path.join(rootPath, ".agents", "hooks.json");
  const coveragePath = path.join(rootPath, "core", "docs", "hq", "HARNESS-HOOK-COVERAGE.md");

  if (!required && !fileExists(rulesPath) && !fileExists(duplicateHooksPath)) {
    return false;
  }

  if (fileExists(duplicateHooksPath)) {
    throw new ValidationError(
      "workspace .agents/hooks.json must not exist (Antigravity registers HQ hooks once in ~/.gemini/config/hooks.json; a workspace file double-fires events)",
      {
        filePath: duplicateHooksPath,
        field: "hooks.json",
        rule: "antigravity-surface-contract",
        remediation:
          "Remove .agents/hooks.json; Antigravity hooks are registered on the single user surface ~/.gemini/config/hooks.json via `hq reindex`.",
      },
    );
  }

  if (!fileExists(rulesPath)) {
    throw new ValidationError("missing Antigravity rules file .agents/rules/hq.md", {
      filePath: rulesPath,
      field: "rules",
      rule: "antigravity-surface-contract",
      remediation:
        "Restore .agents/rules/hq.md with `trigger: always_on` frontmatter and hq-hook runtime guidance.",
    });
  }

  const rulesSource = normalizeNewlines(readFile(rulesPath));
  if (!/^---\n[\s\S]*?^trigger:\s*always_on\s*$[\s\S]*?\n---/m.test(rulesSource)) {
    throw new ValidationError(
      ".agents/rules/hq.md must declare `trigger: always_on` in YAML frontmatter (Antigravity skips rules without trigger frontmatter)",
      {
        filePath: rulesPath,
        field: "trigger",
        rule: "antigravity-surface-contract",
        remediation: "Add `---\ntrigger: always_on\n---` frontmatter at the top of .agents/rules/hq.md.",
      },
    );
  }
  if (!rulesSource.includes("hq-hook") || !rulesSource.includes("~/.gemini/config/hooks.json")) {
    throw new ValidationError(
      ".agents/rules/hq.md must document native hq-hook enforcement and ~/.gemini/config/hooks.json registration",
      {
        filePath: rulesPath,
        field: "body",
        rule: "antigravity-surface-contract",
        remediation:
          "Document the native Rust hq-hook engine and ~/.gemini/config/hooks.json single-surface registration in .agents/rules/hq.md.",
      },
    );
  }

  if (!fileExists(coveragePath)) {
    throw new ValidationError(
      "missing core/docs/hq/HARNESS-HOOK-COVERAGE.md required for Antigravity surface contract",
      {
        filePath: coveragePath,
        field: "HARNESS-HOOK-COVERAGE.md",
        rule: "antigravity-surface-contract",
        remediation:
          "Restore core/docs/hq/HARNESS-HOOK-COVERAGE.md with a `## Google Antigravity` section documenting the 23 modelled tools and fail-closed opaque tools.",
      },
    );
  }

  const coverageSource = normalizeNewlines(readFile(coveragePath));
  const requiredTokens = [
    "## Google Antigravity",
    "hq-hook",
    "23 modelled tools",
    "run_workflow",
    "swarm",
    "define_subagent",
    "manage_task",
  ];
  for (const token of requiredTokens) {
    if (!coverageSource.includes(token)) {
      throw new ValidationError(
        `core/docs/hq/HARNESS-HOOK-COVERAGE.md Antigravity section is missing required contract token "${token}"`,
        {
          filePath: coveragePath,
          field: "Google Antigravity",
          rule: "antigravity-surface-contract",
          remediation: `Document "${token}" in the "## Google Antigravity" section of core/docs/hq/HARNESS-HOOK-COVERAGE.md.`,
        },
      );
    }
  }

  return true;
}

function validateSurface(rootPath, surface, seenSummaries, collisionRegistry) {
  const names = new Map();
  let validatedCount = 0;

  for (const skillPath of surface.skillFiles) {
    const metadata = parseSkillMetadata(skillPath);
    const exposedName = exposedSkillName(skillPath, metadata.name);
    const duplicatePath = names.get(exposedName);
    if (duplicatePath) {
      throw new ValidationError(
        `duplicate skill name "${exposedName}" within shipped surface ${surface.label}; already declared in ${path.relative(rootPath, duplicatePath)}`,
        {
          filePath: skillPath,
          field: "name",
        },
      );
    }

    names.set(exposedName, skillPath);
    validateSkillCrossRuntimeContracts(metadata, surface, collisionRegistry);
    validateOpenAiYaml(path.dirname(skillPath), metadata);
    validatedCount += 1;
  }

  seenSummaries.push(`${surface.label}: ${validatedCount} skill(s)`);
  return validatedCount;
}

function validatePermissionSurface(rootPath, surface, seenSummaries) {
  let skillCount = 0;
  let commandCount = 0;
  const gaps = [];

  for (const skillPath of surface.skillFiles) {
    const metadata = parseSkillMetadata(skillPath);
    const result = validateSkillPermissions(rootPath, metadata);
    commandCount += result.commandCount;
    gaps.push(...result.gaps);
    skillCount += 1;
  }

  seenSummaries.push(
    `${surface.label}: ${commandCount} concrete command(s) across ${skillCount} skill(s)`,
  );
  return { skillCount, commandCount, gaps };
}

function collectExternalSkillSurface(skillDir) {
  if (!skillDir) return [];
  const skillsRoot = path.join(skillDir, "skills");
  if (!isDirectory(skillsRoot)) {
    throw new ValidationError("external skill payload must contain a skills/ directory", {
      filePath: skillDir,
      field: "skills",
    });
  }
  let skillDirs;
  try {
    skillDirs = fs.readdirSync(skillsRoot, { withFileTypes: true })
      .filter((entry) => entry.isDirectory())
      .map((entry) => path.join(skillsRoot, entry.name))
      .sort();
  } catch (error) {
    throw new ValidationError(`unable to read external skills directory: ${error.message}`, {
      filePath: skillsRoot,
      field: "skills",
    });
  }
  if (skillDirs.length === 0) {
    throw new ValidationError("external skills directory must contain at least one skill", {
      filePath: skillsRoot,
      field: "skills",
    });
  }
  const skillFiles = skillDirs.map((dir) => {
    const skillFile = path.join(dir, "SKILL.md");
    if (!fileExists(skillFile)) {
      throw new ValidationError("external skill directory is missing SKILL.md", {
        filePath: dir,
        field: "SKILL.md",
      });
    }
    return skillFile;
  });
  return [{ id: `external:${displayPath(skillDir)}`, label: `${displayPath(skillDir)} skills`, skillFiles }];
}

function validateRuntimeContracts(rootPath, { skillDir = null, pluginDir = null } = {}) {
  const collisionRegistry = loadBuiltinCollisionRegistry(rootPath);
  const externalSurfaces = collectExternalSkillSurface(skillDir);
  const surfaces = [
    ...collectRootSurface(rootPath),
    ...collectPackageSurfaces(rootPath),
    ...collectPluginSurface(pluginDir),
    ...externalSurfaces,
  ];
  const summaries = [];
  let total = 0;

  for (const surface of surfaces) {
    total += validateSurface(rootPath, surface, summaries, collisionRegistry);
  }

  const antigravityValidated = validateAntigravitySurface(rootPath, {
    required: Boolean(collisionRegistry),
  });
  if (antigravityValidated) {
    summaries.push("antigravity: .agents/rules/hq.md + HARNESS-HOOK-COVERAGE.md verified");
  }

  return { total, summaries };
}

function validatePermissionContracts(rootPath) {
  const surfaces = [...collectRootSurface(rootPath), ...collectPackageSurfaces(rootPath)];
  const summaries = [];
  let skillCount = 0;
  let commandCount = 0;
  const gaps = [];

  for (const surface of surfaces) {
    const result = validatePermissionSurface(rootPath, surface, summaries);
    skillCount += result.skillCount;
    commandCount += result.commandCount;
    gaps.push(...result.gaps);
  }

  if (gaps.length > 0) {
    throw new ValidationError(
      `${gaps.length} concrete shipped command permission gap(s)`,
      { gaps },
    );
  }

  return { skillCount, commandCount, summaries };
}

const HOOK_SCRIPT_PATH_PATTERN = /[^\s"'=;]*\.(?:claude|codex)\/hooks\/[^\s"';]+\.sh/g;

function hookRegistrationCommands(rootPath) {
  const commands = [];
  const settingsPath = path.join(rootPath, ".claude", "settings.json");
  if (fileExists(settingsPath)) {
    const settings = JSON.parse(readFile(settingsPath));
    for (const groups of Object.values(settings.hooks || {})) {
      for (const group of groups || []) {
        for (const hook of group.hooks || []) {
          if (typeof hook.command === "string") {
            commands.push({ filePath: settingsPath, command: hook.command });
          }
        }
      }
    }
  }
  const codexPath = path.join(rootPath, ".codex", "config.toml");
  if (fileExists(codexPath)) {
    for (const line of readFile(codexPath).split("\n")) {
      const match = line.match(/^\s*command\s*=\s*(['"])(.*)\1\s*$/);
      if (match) {
        commands.push({ filePath: codexPath, command: match[2] });
      }
    }
  }
  return commands;
}

// Hook registrations must name their script through an absolute path or an
// anchoring variable ($CLAUDE_PROJECT_DIR, $HQ_ROOT, $d from a root search).
// A relative path resolves against the session cwd, which is a foreign repo
// when the runtime starts outside HQ. master-hook.sh must keep its
// user-scope/project-scope dispatch dedupe.
function validateHookRegistrations(rootPath) {
  const commands = hookRegistrationCommands(rootPath);
  for (const { filePath, command } of commands) {
    for (const scriptPath of command.match(HOOK_SCRIPT_PATH_PATTERN) || []) {
      if (!/^(?:\/|\$|~)/.test(scriptPath)) {
        throw new ValidationError(
          `hook registration uses relative script path "${scriptPath}"; anchor it with an absolute path or $CLAUDE_PROJECT_DIR`,
          { filePath, field: "hooks.command" },
        );
      }
    }
  }
  return commands.length;
}

function parseCli(argv) {
  const args = [...argv];
  let command = "validate";
  if (args[0] && !args[0].startsWith("--")) {
    command = args.shift();
  }

  let rootPath = process.env.HQ_AGENT_RUNTIME_ROOT
    ? path.resolve(process.env.HQ_AGENT_RUNTIME_ROOT)
    : process.cwd();
  let skillPath = null;
  let parserRoot = process.env[YAML_PARSER_ROOT_ENV]
    ? path.resolve(process.env[YAML_PARSER_ROOT_ENV])
    : null;
  let installDir = null;
  let skillDir = null;
  let pluginDir = null;

  while (args.length > 0) {
    const arg = args.shift();
    if (arg === "--root") {
      if (args.length === 0) {
        throw new Error("--root requires a path");
      }
      rootPath = path.resolve(args.shift());
      continue;
    }

    if (arg.startsWith("--root=")) {
      rootPath = path.resolve(arg.slice("--root=".length));
      continue;
    }

    if (arg === "--parser-root") {
      if (args.length === 0) {
        throw new Error("--parser-root requires a path");
      }
      parserRoot = path.resolve(args.shift());
      continue;
    }

    if (arg.startsWith("--parser-root=")) {
      parserRoot = path.resolve(arg.slice("--parser-root=".length));
      continue;
    }

    if (arg === "--install-dir") {
      if (args.length === 0) {
        throw new Error("--install-dir requires a path");
      }
      installDir = path.resolve(args.shift());
      continue;
    }

    if (arg.startsWith("--install-dir=")) {
      installDir = path.resolve(arg.slice("--install-dir=".length));
      continue;
    }

    if (arg === "--skill-dir") {
      if (args.length === 0) throw new Error("--skill-dir requires a directory containing skills/");
      skillDir = path.resolve(args.shift());
      continue;
    }
    if (arg.startsWith("--skill-dir=")) {
      skillDir = path.resolve(arg.slice("--skill-dir=".length));
      continue;
    }

    if (arg === "--plugin-dir") {
      if (args.length === 0) {
        throw new Error("--plugin-dir requires a path");
      }
      pluginDir = path.resolve(args.shift());
      continue;
    }

    if (arg.startsWith("--plugin-dir=")) {
      pluginDir = path.resolve(arg.slice("--plugin-dir=".length));
      continue;
    }

    if (command === "emit-openai-yaml" && skillPath === null) {
      skillPath = path.resolve(arg);
      continue;
    }

    throw new Error(`unknown argument: ${arg}`);
  }

  return { command, rootPath, skillPath, parserRoot, installDir, skillDir, pluginDir };
}

function main() {
  const { command, rootPath, skillPath, parserRoot, installDir, skillDir, pluginDir } = parseCli(
    process.argv.slice(2),
  );

  if (command === "install-parser") {
    const resolvedInstallDir = installYamlParser(installDir);
    process.stdout.write(
      `Installed ${YAML_PARSER_PACKAGE}@${YAML_PARSER_VERSION} into ${resolvedInstallDir}\nSet ${YAML_PARSER_ROOT_ENV}=${resolvedInstallDir} when running ${path.relative(process.cwd(), VALIDATOR_SCRIPT) || VALIDATOR_SCRIPT} or core/scripts/convert-codex.sh.\n`,
    );
    return;
  }

  if (command === "validate-hooks") {
    const count = validateHookRegistrations(rootPath);
    process.stdout.write(`Validated ${count} hook registration command(s) and master-hook dispatch dedupe.\n`);
    return;
  }

  if (YAML_PARSER === null) {
    YAML_PARSER = loadYamlParser(rootPath, parserRoot);
  }

  if (command === "emit-openai-yaml") {
    if (!skillPath) {
      throw new Error("emit-openai-yaml requires a SKILL.md path");
    }

    const metadata = parseSkillMetadata(skillPath);
    process.stdout.write(emitOpenAiYaml(metadata));
    return;
  }

  if (command === "validate-permissions") {
    const result = validatePermissionContracts(rootPath);
    process.stdout.write(
      `Validated ${result.commandCount} concrete shipped command permission contract(s) across ${result.skillCount} skill(s).\n${result.summaries
        .map((summary) => `  ${summary}`)
        .join("\n")}\n`,
    );
    return;
  }

  if (command !== "validate") {
    throw new Error(`unknown command: ${command}`);
  }

  const hookCount = validateHookRegistrations(rootPath);
  const result = validateRuntimeContracts(rootPath, { skillDir, pluginDir });
  process.stdout.write(
    `Validated ${hookCount} hook registration command(s) and master-hook dispatch dedupe.\nValidated ${result.total} shipped skill metadata contract(s).\n${result.summaries
      .map((summary) => `  ${summary}`)
      .join("\n")}\n`,
  );
}

try {
  main();
} catch (error) {
  process.stderr.write(`${formatError(error)}\n`);
  process.exitCode = 1;
}
