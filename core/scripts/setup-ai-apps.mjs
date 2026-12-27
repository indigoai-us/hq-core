// Every AI app that keeps its chats on this computer, for /setup.
//
// Each app says where its sessions are (`list`, which never opens more than the
// start of a file) and how to read one (`read`). Nothing here prints anything,
// writes anything, or leaves the computer. setup-past-work.mjs decides what to
// show, and only after a yes.
//
// To add an app: add an entry to APPS and a fixture to
// tests/setup-past-work.test.sh.
import fs from "node:fs";
import { createRequire } from "node:module";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";
import zlib from "node:zlib";

export const home = os.homedir();
const env = process.env;
const windows = process.platform === "win32";
/** Where desktop apps keep their data. */
export const appData = windows
  ? env.APPDATA || path.join(home, "AppData", "Roaming")
  : process.platform === "darwin"
    ? path.join(home, "Library", "Application Support")
    : env.XDG_CONFIG_HOME || path.join(home, ".config");
const dataHome = env.XDG_DATA_HOME || path.join(home, ".local", "share");
const codexHome = env.CODEX_HOME || path.join(home, ".codex");
const claudeHome = env.CLAUDE_CONFIG_DIR || path.join(home, ".claude");
const grokHome = env.GROK_HOME || path.join(home, ".grok");

const MB = 1024 * 1024;
const WHOLE_FILE = 96 * MB;
const EACH_END = 16 * MB;
const LONGEST_ROW = 2 * MB;
const LONGEST_MESSAGE = 6000;

export const entries = (dir) => {
  try {
    return fs.readdirSync(dir, { withFileTypes: true });
  } catch {
    return [];
  }
};
export const modified = (file) => {
  try {
    return fs.statSync(file).mtimeMs;
  } catch {
    return 0;
  }
};
export const inside = (dir, root) => dir === root || dir.startsWith(root + path.sep);

/** Files under `dir` whose name matches, at most `depth` folders down. */
function find(dir, name, depth) {
  return entries(dir).flatMap((e) => {
    const full = path.join(dir, e.name);
    if (e.isDirectory()) return depth > 0 ? find(full, name, depth - 1) : [];
    return e.isFile() && name.test(e.name) ? [full] : [];
  });
}

// From Node 22.15. HQ installs 22.12 on Windows.
const canUnzip = typeof zlib.zstdDecompressSync === "function";

/** A file's bytes. Very large ones give their start and end. */
function bytes(file, limit = WHOLE_FILE) {
  let fd;
  try {
    fd = fs.openSync(file, "r");
    const { size } = fs.fstatSync(fd);
    const part = (from, length) => {
      const buffer = Buffer.alloc(length);
      return buffer.subarray(0, fs.readSync(fd, buffer, 0, length, from));
    };
    const end = Math.min(EACH_END, Math.floor(limit / 2));
    const raw =
      size <= limit
        ? part(0, size)
        : file.endsWith(".zst")
          ? part(0, limit)
          : Buffer.concat([part(0, end), Buffer.from("\n"), part(size - end, end)]);
    if (!file.endsWith(".zst")) return raw;
    // Codex packs older sessions. Flushing accepts a file that was cut short.
    return zlib.zstdDecompressSync(raw, { finishFlush: zlib.constants.ZSTD_e_flush });
  } catch {
    return Buffer.alloc(0);
  } finally {
    if (fd !== undefined) fs.closeSync(fd);
  }
}

const parse = (text) => {
  try {
    const row = JSON.parse(text);
    return row && typeof row === "object" ? row : null;
  } catch {
    return null;
  }
};
export const readJson = (file) => parse(bytes(file).toString("utf8"));

/**
 * The rows of a JSON-lines file that contain one of `needles`. Sessions run to
 * hundreds of megabytes and almost all of it is tool output, so only the lines
 * that can matter are parsed.
 */
function rowsWith(data, needles) {
  const found = new Map();
  for (const needle of needles) {
    let at = -1;
    while ((at = data.indexOf(needle, at + 1)) !== -1) {
      const start = data.lastIndexOf(10, at) + 1;
      if (found.has(start)) continue;
      let end = data.indexOf(10, at);
      if (end === -1) end = data.length;
      found.set(start, end - start > LONGEST_ROW ? null : parse(data.toString("utf8", start, end)));
      at = end - 1;
    }
  }
  return [...found].sort((a, b) => a[0] - b[0]).flatMap(([, row]) => (row ? [row] : []));
}
const allRows = (data) => data.toString("utf8").split("\n").flatMap((line) => parse(line) ?? []);

export const textOf = (content) =>
  typeof content === "string"
    ? content
    : Array.isArray(content)
      ? content
          .map((part) => (typeof part === "string" ? part : typeof part?.text === "string" ? part.text : ""))
          .filter(Boolean)
          .join("\n")
          .trim()
      : typeof content?.text === "string"
        ? content.text
        : "";

/** Some apps wrap what the person typed in a tag and put their own text around it. */
const unwrap = (text) => text.match(/<(user_query|USER_REQUEST)>([\s\S]*?)<\/\1>/)?.[2].trim() ?? text.trim();

/** Messages that apps and helpers add under the person's name. Those are not theirs. */
const NOT_TYPED =
  /^\s*(<|# AGENTS\.md|Caveat:|\[Request interrupted|This session is being continued|Base directory for this skill|You are |Background \(from|\[SYSTEM)/;
export const isTheirs = (text) => text.trim() !== "" && !NOT_TYPED.test(text);

/** Cut at a space, so a key is either whole, and gets redacted, or gone. */
const cut = (text) =>
  text.length <= LONGEST_MESSAGE ? text : text.slice(0, LONGEST_MESSAGE).replace(/\S*$/, "");

/** Seconds, milliseconds, or finer, as milliseconds. 0 when it is not a time. */
const when = (value) => {
  let at = typeof value === "number" ? (value < 1e11 ? value * 1000 : value) : Date.parse(value ?? "");
  if (!Number.isFinite(at) || at < 0) return 0;
  while (at > 1e14) at /= 1000;
  return at;
};
const message = (text, at) => ({ text: cut(unwrap(text)), at: when(at) });
const theirs = (messages) => messages.filter((m) => isTheirs(m.text));
const last = (list) => list.filter(Boolean).pop() ?? "";
const fromUri = (uri) => {
  try {
    return typeof uri === "string" && uri.startsWith("file:") ? decodeURIComponent(new URL(uri).pathname) : (uri ?? "");
  } catch {
    return "";
  }
};

let sqlite;
/** SQLite comes with Node from 22.5. Without it those apps count as unreadable. */
function openDb(file) {
  if (sqlite === undefined) {
    try {
      sqlite = createRequire(import.meta.url)("node:sqlite");
    } catch {
      sqlite = null;
    }
  }
  if (!sqlite || !fs.existsSync(file)) return null;
  // Even a read-only open can leave two small files beside a database whose app
  // is closed. "immutable" does not, and is safe when nothing is waiting to be
  // merged in. Node before 22.15 cannot ask for it, and opens it the usual way.
  if (!["-wal", "-journal"].some((end) => fs.existsSync(file + end))) {
    try {
      const url = pathToFileURL(file);
      url.searchParams.set("immutable", "1");
      return new sqlite.DatabaseSync(url, { readOnly: true });
    } catch {
      // Below.
    }
  }
  try {
    return new sqlite.DatabaseSync(file, { readOnly: true });
  } catch {
    return null;
  }
}
function query(file, sql, ...values) {
  const db = openDb(file);
  if (!db) return [];
  try {
    return db.prepare(sql).all(...values);
  } catch {
    return [];
  } finally {
    db.close();
  }
}

// ── Claude Code, and Cowork, which runs Claude Code in a folder of its own ──

const temporary = (dir) => /^(\/private)?\/(tmp|var\/folders)(\/|$)/.test(dir) || /[\\/]AppData[\\/]Local[\\/]Temp([\\/]|$)/i.test(dir);
const temporaryKey = (name) => /^-(private-)?(tmp|var-folders)(-|$)/.test(name) || /-AppData-Local-Temp(-|$)/i.test(name);

const claudeSessions = (projects) =>
  entries(projects)
    .filter((e) => e.isDirectory() && !temporaryKey(e.name))
    .flatMap((e) =>
      entries(path.join(projects, e.name))
        .filter((f) => f.isFile() && f.name.endsWith(".jsonl"))
        .map((f) => path.join(projects, e.name, f.name)),
    );

/** "/client-report Blue Door" is something they asked for. "/clear" is not. */
const APP_COMMANDS = /^(clear|compact|config|context|cost|exit|fast|help|init|login|logout|mcp|model|permissions|resume|rewind|status|usage)$/;
function asCommand(raw) {
  const name = raw.match(/<command-name>\/?([^<\s]+)/)?.[1];
  if (!name || APP_COMMANDS.test(name)) return raw;
  return `/${name} ${raw.match(/<command-args>([\s\S]*?)<\/command-args>/)?.[1] ?? ""}`.trim();
}

function readClaude(file) {
  const data = bytes(file);
  const rows = rowsWith(data, ['"type":"user"', '"aiTitle"', '"customTitle"']);
  const typed = rows.filter(
    (row) => row.type === "user" && !row.isMeta && !row.isSidechain && !row.isCompactSummary && !row.toolUseResult,
  );
  // `claude -p` is a script talking, not a person.
  if (typed.length && typed.every((row) => row.entrypoint === "sdk-cli")) return null;
  const said = typed.map((row) => ({ raw: textOf(row.message?.content), at: row.timestamp }));
  const end = rowsWith(data.subarray(Math.max(0, data.length - 512 * 1024)), ['"type":"assistant"']);
  return {
    folder: typed.find((row) => typeof row.cwd === "string")?.cwd ?? "",
    title: last(rows.map((row) => row.customTitle ?? row.aiTitle)),
    messages: theirs(said.map((m) => message(asCommand(m.raw), m.at))),
    commands: said.flatMap((m) => m.raw.match(/<command-name>\/?([^<\s]+)/)?.[1] ?? []),
    ended: last(end.filter((row) => !row.isSidechain).map((row) => textOf(row.message?.content))),
  };
}

// Cowork: <account>/<org>/local_<id>/.claude/projects/<folder>/<id>.jsonl, with
// the title and the folder they picked in local_<id>.json beside it.
const coworkSessions = () =>
  ["Claude", "Claude-3p"].flatMap((app) => {
    const dir = path.join(appData, app, "local-agent-mode-sessions");
    return entries(dir)
      .filter((e) => e.isDirectory() && e.name !== "skills-plugin")
      .flatMap((e) => find(path.join(dir, e.name), /^local_.*\.json$/, 1));
  });
function readCowork(file) {
  const about = readJson(file) ?? {};
  const projects = path.join(file.replace(/\.json$/, ""), ".claude", "projects");
  const sessions = find(projects, /\.jsonl$/, 1).map(readClaude).filter(Boolean);
  const messages = sessions.flatMap((s) => s.messages);
  return {
    folder: about.userSelectedFolders?.[0] ?? "",
    title: textOf(about.title),
    messages: messages.length ? messages : theirs([message(textOf(about.initialMessage), about.createdAt)]),
    commands: sessions.flatMap((s) => s.commands),
    ended: last(sessions.map((s) => s.ended)),
  };
}

// ── Codex ──

/** Codex's own list has how each session began, for when it cannot be unpacked. */
function codexListing(file) {
  const id = file.match(/([0-9a-f]{8}-[0-9a-f-]{27})\.jsonl\.zst$/)?.[1];
  const [newest] = find(codexHome, /^state_\d+\.sqlite$/, 0).sort((a, b) => modified(b) - modified(a));
  return id && newest
    ? query(newest, "select cwd, title, source, first_user_message, updated_at from threads where id = ?", id)[0]
    : undefined;
}
const packed = (file) => file.endsWith(".zst") && !canUnzip;

const codexSessions = () =>
  [path.join(codexHome, "sessions"), path.join(codexHome, "archived_sessions")]
    .flatMap((dir) => find(dir, /^rollout-.*\.jsonl(\.zst)?$/, 4))
    .filter((file) => {
      if (packed(file)) {
        const listed = codexListing(file);
        return Boolean(listed) && !/^(\{|exec$)/.test(listed.source) && !temporary(listed.cwd);
      }
      const start = bytes(file, 64 * 1024).toString("utf8", 0, 16 * 1024);
      // An object is a helper Codex started for itself, and "exec" is a script.
      if (/"source"\s*:\s*(\{|"exec")/.test(start)) return false;
      const cwd = start.match(/"cwd"\s*:\s*("(?:[^"\\\n]|\\.)*")/)?.[1];
      const about = cwd && parse(`{"cwd":${cwd}}`);
      return about ? !temporary(about.cwd) : false;
    });
function readCodex(file) {
  if (packed(file)) {
    const listed = codexListing(file);
    return { folder: listed.cwd, title: "", messages: theirs([message(listed.first_user_message, listed.updated_at)]), ended: "" };
  }
  const rows = rowsWith(bytes(file), [
    '"session_meta"', '"role":"user"', '"user_message"', '"role":"assistant"', '"agent_message"',
  ]);
  const said = (role, event) =>
    rows.flatMap((row) => {
      const p = row.payload ?? {};
      const text =
        row.type === "response_item" && p.type === "message" && p.role === role
          ? textOf(p.content)
          : row.type === "event_msg" && p.type === event
            ? textOf(p.message)
            : "";
      return text ? [message(text, row.timestamp)] : [];
    });
  // Codex writes some messages both ways.
  const typed = theirs(said("user", "user_message"));
  return {
    folder: rows.find((row) => row.type === "session_meta")?.payload?.cwd ?? "",
    title: "",
    messages: typed.filter((m, i) => typed.findIndex((other) => other.text === m.text) === i),
    ended: last(said("assistant", "agent_message").map((m) => m.text)),
  };
}

// ── Grok ──

const grokFolder = (file) => {
  try {
    return decodeURIComponent(path.basename(path.dirname(path.dirname(file))));
  } catch {
    return "";
  }
};
const grokSessions = () =>
  find(path.join(grokHome, "sessions"), /^summary\.json$/, 2).filter((file) => !temporary(grokFolder(file)));
function readGrok(file) {
  const about = readJson(file) ?? {};
  const history = path.join(path.dirname(file), "chat_history.jsonl");
  const rows = allRows(bytes(history));
  const typed = theirs(rows.filter((row) => row.type === "user").map((row) => message(textOf(row.content), about.updated_at)));
  return {
    folder: about.info?.cwd ?? grokFolder(file),
    title: textOf(about.generated_title),
    // Older sessions kept only a summary. Where there is a history without a word
    // from them in it, HQ or a script was talking.
    messages: fs.existsSync(history) ? typed : theirs([message(textOf(about.session_summary), about.updated_at)]),
    ended: last(rows.filter((row) => row.type === "assistant").map((row) => textOf(row.content))),
  };
}

// ── Antigravity ──

const antigravitySessions = () =>
  ["antigravity", "antigravity-cli", "antigravity-ide"].flatMap((app) => {
    const brain = path.join(home, ".gemini", app, "brain");
    return entries(brain)
      .filter((e) => e.isDirectory())
      .map((e) => path.join(brain, e.name, ".system_generated", "logs", "transcript.jsonl"))
      .filter((file) => fs.existsSync(file));
  });
const antigravityTitles = new Map();
function antigravityTitle(file) {
  const [, app, id] = file.match(/^(.*)[\\/]brain[\\/]([^\\/]+)[\\/]/) ?? [];
  if (!app) return {};
  if (!antigravityTitles.has(app)) {
    const rows = query(
      path.join(app, "conversation_summaries.db"),
      "select conversation_id, title, workspace_uris from conversation_summaries",
    );
    antigravityTitles.set(app, new Map(rows.map((row) => [row.conversation_id, row])));
  }
  return antigravityTitles.get(app).get(id) ?? {};
}
function readAntigravity(file) {
  const rows = allRows(bytes(file));
  const about = antigravityTitle(file);
  return {
    folder: fromUri(String(about.workspace_uris ?? "").match(/file:[^"\],\s]+/)?.[0]),
    title: textOf(about.title),
    messages: theirs(
      rows
        .filter((row) => row.type === "USER_INPUT" && row.source === "USER_EXPLICIT")
        .map((row) => message(textOf(row.content), row.created_at)),
    ),
    ended: last(rows.filter((row) => row.type === "PLANNER_RESPONSE").map((row) => textOf(row.content))),
  };
}

// ── Editors: Cursor, VS Code, and the assistants that live inside them ──

const EDITORS = ["Code", "Code - Insiders", "VSCodium", "Cursor", "Windsurf"];
const userData = (editor) => path.join(appData, editor, "User");
/** One database holds many sessions: "<file>\0<session>". */
const inDb = (file, id) => `${file}\0${id}`;
const fromDb = (key) => key.split("\0");

const cursorDb = path.join(userData("Cursor"), "globalStorage", "state.vscdb");
const cursorId = (file) => path.basename(file).replace(/\.\w+$/, "");
function cursorSessions() {
  const files = entries(path.join(home, ".cursor", "projects"))
    .filter((e) => e.isDirectory() && !/^(private-)?(tmp|var-folders)-/.test(e.name))
    .flatMap((e) => find(path.join(home, ".cursor", "projects", e.name, "agent-transcripts"), /\.(jsonl|txt)$/, 1));
  const known = new Set(files.map(cursorId));
  const rows = query(
    cursorDb,
    "select substr(key, 14) id from cursorDiskKV where key >= 'composerData:' and key < 'composerData;' and json_valid(value) order by json_extract(value, '$.lastUpdatedAt') desc",
  );
  return [...files, ...rows.filter((row) => !known.has(row.id)).map((row) => inDb(cursorDb, row.id))];
}
function readCursor(file) {
  const [db, id] = fromDb(file);
  if (id) {
    const about = parse(String(query(db, "select value from cursorDiskKV where key = ?", `composerData:${id}`)[0]?.value ?? ""));
    const bubbles = query(
      db,
      "select value from cursorDiskKV where key >= ? and key < ? and value is not null",
      `bubbleId:${id}:`,
      `bubbleId:${id};`,
    )
      .flatMap((row) => parse(String(row.value)) ?? [])
      .sort((a, b) => when(a.createdAt) - when(b.createdAt));
    return {
      folder: about?.workspaceIdentifier?.uri?.fsPath ?? about?.trackedGitRepos?.[0]?.repoPath ?? "",
      title: textOf(about?.name),
      messages: theirs(bubbles.filter((b) => b.type === 1).map((b) => message(textOf(b.text), b.createdAt ?? about?.lastUpdatedAt))),
      ended: last(bubbles.filter((b) => b.type === 2).map((b) => textOf(b.text))),
    };
  }
  const text = bytes(file).toString("utf8");
  if (file.endsWith(".txt")) {
    return { messages: theirs([...text.matchAll(/<user_query>([\s\S]*?)<\/user_query>/g)].map((m) => message(m[1]))) };
  }
  const rows = text.split("\n").flatMap((line) => parse(line) ?? []);
  const said = (role) => rows.filter((row) => row.role === role).map((row) => textOf(row.message?.content));
  return { messages: theirs(said("user").map((t) => message(t))), ended: last(said("assistant")) };
}

const copilotChatSessions = () => {
  const files = EDITORS.map(userData).flatMap((dir) => [
    ...entries(path.join(dir, "workspaceStorage")).flatMap((e) =>
      find(path.join(dir, "workspaceStorage", e.name, "chatSessions"), /\.jsonl?$/, 0),
    ),
    ...find(path.join(dir, "globalStorage", "emptyWindowChatSessions"), /\.jsonl?$/, 0),
  ]);
  // A session can be there in the old format and the new one.
  const newer = new Set(files.filter((file) => file.endsWith(".jsonl")));
  return files.filter((file) => file.endsWith(".jsonl") || !newer.has(`${file}l`));
};
/** VS Code saves a chat as a first version followed by the changes to it. */
function replay(rows) {
  let state = {};
  for (const { kind, k = [], v, i } of rows) {
    if (kind === 0) {
      state = v ?? {};
      continue;
    }
    if (!k.length || k.some((key) => ["__proto__", "constructor", "prototype"].includes(key))) continue;
    const parent = k.slice(0, -1).reduce((node, key) => (node && typeof node === "object" ? node[key] : undefined), state);
    if (!parent || typeof parent !== "object") continue;
    const key = k[k.length - 1];
    if (kind === 1) parent[key] = v;
    else if (kind === 2) {
      const list = Array.isArray(parent[key]) ? parent[key] : [];
      parent[key] = [...(Number.isInteger(i) ? list.slice(0, i) : list), ...(Array.isArray(v) ? v : [v])];
    } else if (kind === 3) delete parent[key];
  }
  return state;
}
function readCopilotChat(file) {
  const chat = file.endsWith(".jsonl") ? replay(allRows(bytes(file))) : (readJson(file) ?? {});
  const requests = (Array.isArray(chat.requests) ? chat.requests : []).filter(
    (r) => r && !r.isSystemInitiated && !r.requestSource && !r.hiddenFromTranscript && !r.requestHiddenFromTranscript,
  );
  const workspace = readJson(path.join(path.dirname(path.dirname(file)), "workspace.json"));
  return {
    folder: fromUri(textOf(chat.workingDirectory) || workspace?.folder),
    title: textOf(chat.customTitle),
    messages: theirs(requests.map((r) => message(textOf(r.message), r.timestamp ?? chat.creationDate))),
    ended: last(
      requests.map((r) =>
        (Array.isArray(r.response) ? r.response : [])
          .filter((part) => typeof part?.value === "string" && !part.kind)
          .map((part) => part.value)
          .join(""),
      ),
    ),
  };
}

/** Cline and Roo Code share a format: a folder for each task. */
const taskSessions = (extension) => () =>
  [
    ...EDITORS.map(userData).flatMap((dir) =>
      entries(path.join(dir, "globalStorage"))
        .filter((e) => e.name.toLowerCase() === extension)
        .map((e) => path.join(dir, "globalStorage", e.name)),
    ),
    ...(extension.includes("claude-dev") ? [env.CLINE_DATA_DIR || path.join(env.CLINE_DIR || path.join(home, ".cline"), "data")] : []),
  ].flatMap((dir) => [
    ...find(path.join(dir, "tasks"), /^ui_messages\.json$/, 1),
    ...find(path.join(dir, "sessions"), /\.messages\.json$/, 1),
  ]);
function readTask(file) {
  const saved = readJson(file);
  if (file.endsWith(".messages.json")) {
    const about = readJson(file.replace(/\.messages\.json$/, ".json")) ?? {};
    const said = (role) => (saved?.messages ?? []).filter((m) => m.role === role);
    const typed = (m) => textOf(m.content).match(/<user_input[^>]*>([\s\S]*?)<\/user_input>/)?.[1] ?? textOf(m.content);
    return {
      folder: about.cwd ?? "",
      title: textOf(about.metadata?.title),
      messages: theirs(said("user").map((m) => message(typed(m), m.ts ?? about.started_at))),
      ended: last(said("assistant").map((m) => textOf(m.content))),
    };
  }
  const rows = Array.isArray(saved) ? saved : [];
  const about = readJson(path.join(path.dirname(file), "history_item.json")) ?? {};
  if (about.parentTaskId) return null;
  return {
    folder: about.workspace ?? "",
    messages: theirs(rows.filter((row, i) => i === 0 || row.say === "user_feedback").map((row) => message(textOf(row.text), row.ts))),
    ended: last(rows.slice(1).filter((row) => row.say === "text" || row.say === "completion_result").map((row) => textOf(row.text))),
  };
}

const continueHome = env.CONTINUE_GLOBAL_DIR || path.join(home, ".continue");
const continueSessions = () => find(path.join(continueHome, "sessions"), /^(?!sessions\.json$).*\.json$/, 0);
function readContinue(file) {
  const chat = readJson(file) ?? {};
  const said = (role) => (chat.history ?? []).filter((h) => h?.message?.role === role).map((h) => textOf(h.message.content));
  return {
    folder: fromUri(chat.workspaceDirectory),
    title: textOf(chat.title),
    messages: theirs(said("user").map((t) => message(t))),
    ended: last(said("assistant")),
  };
}

// ── Command-line agents ──

/** Most of them write one JSON row for each message. `pick` says who said what. */
const rowReader = (pick) => (file) => {
  const rows = allRows(bytes(file));
  const about = pick.about(rows, file) ?? {};
  if (about.skip) return null;
  const said = rows.flatMap((row) => pick.said(row) ?? []);
  return {
    folder: about.folder ?? "",
    title: textOf(about.title),
    messages: theirs(said.filter((m) => m.who === "person").map((m) => message(m.text, m.at ?? about.at))),
    ended: last(said.filter((m) => m.who === "ai").map((m) => m.text)),
  };
};
const who = (role) => (role === "user" ? "person" : /^(assistant|model|gemini)$/.test(role) ? "ai" : "");

const copilotCliHome = env.COPILOT_HOME || path.join(home, ".copilot");
const readCopilotCli = rowReader({
  about: (rows) => {
    const start = rows.find((row) => row.type === "session.start");
    return { folder: start?.data?.context?.cwd, at: start?.timestamp };
  },
  said: ({ type, timestamp, data = {} }) => {
    if (type === "assistant.message") return { who: "ai", text: textOf(data.content) };
    if (type !== "user.message" || /^(skill|agent)-/.test(data.source ?? "")) return null;
    if (data.isAutopilotContinuation || data.agentAuthored) return null;
    return { who: "person", text: textOf(data.content), at: timestamp };
  },
});

const geminiHome = path.join(env.GEMINI_CLI_HOME || home, ".gemini");
function readGemini(file) {
  const rows = file.endsWith(".jsonl") ? allRows(bytes(file)) : [readJson(file) ?? {}];
  if (rows.some((row) => row.kind === "subagent")) return null;
  // A message that changes is written again under the same id.
  const messages = new Map();
  for (const m of rows.flatMap((row) => row.messages ?? row.$set?.messages ?? [row])) if (m?.type) messages.set(m.id ?? m, m);
  const said = (type) => [...messages.values()].filter((m) => m.type === type);
  let folder = "";
  try {
    folder = fs.readFileSync(path.join(path.dirname(path.dirname(file)), ".project_root"), "utf8").trim();
  } catch {
    // Older versions name the folder with a hash of the path.
  }
  return {
    folder,
    title: last(rows.map((row) => textOf(row.summary ?? row.$set?.summary))),
    messages: theirs(said("user").map((m) => message(textOf(m.displayContent ?? m.content), m.timestamp))),
    ended: last(said("gemini").map((m) => textOf(m.content))),
  };
}

const qwenHome = env.QWEN_RUNTIME_DIR || env.QWEN_HOME || path.join(home, ".qwen");
const readQwen = rowReader({
  about: (rows) => ({
    folder: rows.find((row) => row.cwd)?.cwd,
    title: last(rows.map((row) => row.systemPayload?.customTitle)),
  }),
  said: (row) => {
    const text = textOf(row.message?.parts);
    if (row.type === "assistant") return { who: "ai", text };
    const typed = row.type === "user" && (row.provenance ? row.provenance === "real_user" : !row.subtype);
    return typed ? { who: "person", text, at: row.timestamp } : null;
  },
});

const droidHome = path.join(home, ".factory");
const readDroid = rowReader({
  about: (rows) => {
    const start = rows.find((row) => row.type === "session_start") ?? {};
    return { folder: start.cwd, title: start.title, skip: Boolean(start.callingSessionId) };
  },
  said: ({ type, timestamp, message: m }) =>
    type === "message" && !/^(llm|user)_only$/.test(m?.visibility ?? "")
      ? { who: who(m?.role), text: textOf(m?.content), at: timestamp }
      : null,
});

// Pi, and OpenClaw, which is built on it.
const readPi = rowReader({
  about: (rows) => ({
    folder: rows.find((row) => row.type === "session")?.cwd,
    title: last(rows.filter((row) => row.type === "session_info").map((row) => row.name)),
  }),
  said: ({ type, timestamp, message: m }) =>
    type === "message" ? { who: who(m?.role), text: textOf(m?.content), at: timestamp } : null,
});
const piHome = env.PI_CODING_AGENT_DIR || path.join(home, ".pi", "agent");
const openclawHome = env.OPENCLAW_STATE_DIR || path.join(home, ".openclaw");

const ampHome = env.AMP_DATA_DIR || path.join(dataHome, "amp");
function readAmp(file) {
  const chat = readJson(file) ?? {};
  const said = (role) => (chat.messages ?? []).filter((m) => m?.role === role).map((m) => textOf(m.content));
  return {
    folder: chat.env?.initial?.trees?.[0]?.displayName ?? "",
    title: textOf(chat.title),
    messages: theirs(said("user").map((t) => message(t))),
    ended: last(said("assistant")),
  };
}

const opencodeHome = path.join(dataHome, "opencode");
const opencodeDbs = () =>
  env.OPENCODE_DB ? [env.OPENCODE_DB] : find(opencodeHome, /^opencode(-[\w.-]+)?\.db$/, 0);
/** opencode has kept chats three ways, and copies them forward when it updates. */
function opencodeSessions() {
  const seen = new Set();
  const once = (id) => !seen.has(id) && seen.add(id);
  const stored = opencodeDbs().flatMap((db) =>
    ["session_v2", "session"].flatMap((table) =>
      query(db, `select id from ${table} where parent_id is null order by time_updated desc`)
        .filter((row) => once(row.id))
        .map((row) => inDb(db, `${table}:${row.id}`)),
    ),
  );
  const files = find(path.join(opencodeHome, "storage", "session"), /\.json$/, 1).filter((file) =>
    once(path.basename(file, ".json")),
  );
  return [...stored, ...files];
}
function readOpencode(file) {
  const [db, key] = fromDb(file);
  const typedPart = (part) => part?.type === "text" && !part.synthetic && !part.ignored;
  const finish = (about, said) => ({
    folder: about?.directory ?? "",
    title: textOf(about?.title),
    messages: theirs(said.filter((m) => m.role === "user").map((m) => message(m.text, m.at))),
    ended: last(said.filter((m) => m.role === "assistant").map((m) => m.text)),
  });
  if (!key) {
    const about = readJson(file);
    if (about?.parentID) return null;
    const storage = path.join(opencodeHome, "storage");
    const said = find(path.join(storage, "message", path.basename(file, ".json")), /\.json$/, 0)
      .map((f) => ({ id: path.basename(f, ".json"), ...readJson(f) }))
      .sort((a, b) => (a.time?.created ?? 0) - (b.time?.created ?? 0))
      .map((m) => ({
        role: m.role,
        at: m.time?.created,
        text: find(path.join(storage, "part", m.id), /\.json$/, 0).map(readJson).filter(typedPart).map(textOf).join("\n"),
      }));
    return finish(about, said);
  }
  const [table, id] = key.split(/:(.*)/s);
  const [about] = query(db, `select directory, title from ${table} where id = ?`, id);
  const v2 = table === "session_v2";
  const parts = new Map();
  for (const row of query(db, `select message_id, data from ${v2 ? "session_part" : "part"} where session_id = ? order by id`, id)) {
    const part = parse(String(row.data));
    if (typedPart(part)) parts.set(row.message_id, `${parts.get(row.message_id) ?? ""}${part.text ?? ""}\n`);
  }
  const rows = query(db, `select * from ${v2 ? "session_message" : "message"} where session_id = ? order by time_created`, id);
  const said = rows.map((row) => {
    const data = parse(String(row.data)) ?? {};
    return { role: v2 ? row.type : data.role, at: row.time_created, text: parts.get(row.id) || textOf(data) || textOf(data.content) };
  });
  return finish(about, said);
}

const gooseHome = env.GOOSE_PATH_ROOT
  ? path.join(env.GOOSE_PATH_ROOT, "data", "sessions")
  : windows
    ? path.join(appData, "Block", "goose", "data", "sessions")
    : path.join(dataHome, "goose", "sessions");
const gooseSessions = () => [
  ...query(path.join(gooseHome, "sessions.db"), "select id, session_type from sessions order by created_at desc")
    .filter((row) => !/sub|sched|hidden/i.test(row.session_type ?? ""))
    .map((row) => inDb(path.join(gooseHome, "sessions.db"), row.id)),
  ...find(gooseHome, /\.jsonl$/, 0),
];
function readGoose(file) {
  const [db, id] = fromDb(file);
  const [about = {}, rows] = id
    ? [query(db, "select * from sessions where id = ?", id)[0], query(db, "select * from messages where session_id = ? order by created_timestamp", id)]
    : (([first, ...rest]) => [first, rest])(allRows(bytes(file)));
  const said = rows
    .map((row) => ({
      role: row.role,
      at: row.created_timestamp ?? row.created,
      text: textOf(typeof row.content_json === "string" ? JSON.parse(row.content_json) : row.content),
      about: parse(String(row.metadata_json ?? "")) ?? {},
    }))
    .filter((m) => m.about.userVisible !== false && !m.about.turnContext && !m.about.compactionSummary);
  return {
    folder: about.working_dir ?? "",
    title: textOf(about.name || about.description),
    messages: theirs(said.filter((m) => m.role === "user").map((m) => message(m.text, m.at))),
    ended: last(said.filter((m) => m.role === "assistant").map((m) => m.text)),
  };
}

const zedDb = path.join(
  windows
    ? path.join(env.LOCALAPPDATA || path.join(home, "AppData", "Local"), "Zed")
    : process.platform === "darwin"
      ? path.join(appData, "Zed")
      : path.join(dataHome, "zed"),
  "threads",
  "threads.db",
);
const zedSessions = () =>
  query(zedDb, "select id from threads order by updated_at desc").map((row) => inDb(zedDb, row.id));
function readZed(file) {
  const [db, id] = fromDb(file);
  const [row] = query(db, "select * from threads where id = ?", id);
  if (!row || row.parent_id) return null;
  const raw = Buffer.from(row.data);
  const thread = parse((row.data_type === "zstd" ? zlib.zstdDecompressSync(raw) : raw).toString("utf8")) ?? {};
  const words = (content) => (content ?? []).map((part) => part?.Text ?? part?.text ?? "").filter(Boolean).join("\n");
  const said = (thread.messages ?? []).map((m) =>
    m.User ? { role: "user", text: words(m.User.content) } : m.Agent ? { role: "ai", text: words(m.Agent.content) } : { role: m.role, text: words(m.segments) },
  );
  return {
    folder: String(row.folder_paths ?? "").split("\n")[0],
    title: textOf(thread.title ?? thread.summary),
    messages: theirs(said.filter((m) => m.role === "user").map((m) => message(m.text, row.updated_at))),
    ended: last(said.filter((m) => m.role !== "user").map((m) => m.text)),
  };
}

// Aider writes its chats into each project. Looking through Documents or Desktop
// makes a Mac ask for permission, so only the usual code folders are checked.
const aiderSessions = () =>
  [home, ...["code", "Code", "dev", "Developer", "projects", "Projects", "repos", "src", "work"].map((d) => path.join(home, d))]
    .flatMap((dir) => [dir, ...(dir === home ? [] : entries(dir).filter((e) => e.isDirectory()).map((e) => path.join(dir, e.name)))])
    .map((dir) => path.join(dir, ".aider.chat.history.md"))
    .filter((file, i, all) => fs.existsSync(file) && all.findIndex((other) => other.toLowerCase() === file.toLowerCase()) === i);
function readAider(file) {
  let at;
  const messages = [];
  // Aider marks every line of a message. They belong together: a pasted key is
  // only recognised as one with its first line.
  let typed = [];
  const finish = () => {
    if (typed.length && !typed[0].startsWith("/")) messages.push(message(typed.join("\n"), at));
    typed = [];
  };
  for (const line of bytes(file).toString("utf8").split(/\r?\n/)) {
    const said = line.match(/^####(?: (.*))?$/);
    if (said) {
      typed.push((said[1] ?? "").trimEnd());
      continue;
    }
    finish();
    const start = line.match(/^# aider chat started at (.+)$/)?.[1];
    if (start) at = Date.parse(start.replace(" ", "T"));
  }
  finish();
  return { folder: path.dirname(file), messages: theirs(messages) };
}

/**
 * Every app, with the name people know it by. An app without `read` keeps its
 * chats locked, so /setup can say it is there and nothing more. Chats on
 * claude.ai and in ChatGPT live online and are not here at all.
 */
export const APPS = [
  { name: "Claude Code", list: () => claudeSessions(path.join(claudeHome, "projects")), read: readClaude },
  { name: "Claude Cowork", list: coworkSessions, read: readCowork },
  { name: "Codex", list: codexSessions, read: readCodex },
  { name: "Cursor", list: cursorSessions, read: readCursor },
  { name: "Antigravity", list: antigravitySessions, read: readAntigravity },
  { name: "Grok", list: grokSessions, read: readGrok },
  { name: "GitHub Copilot", list: () => [...copilotChatSessions(), ...find(path.join(copilotCliHome, "session-state"), /^(events|[\w-]{20,})\.jsonl$/, 1)], read: (file) => (inside(file, copilotCliHome) ? readCopilotCli : readCopilotChat)(file) },
  { name: "Gemini CLI", list: () => find(path.join(geminiHome, "tmp"), /^session-.*\.jsonl?$/, 2), read: readGemini },
  { name: "Qwen Code", list: () => find(path.join(qwenHome, "projects"), /^(?!.*\.ledger\.jsonl$).*\.jsonl$/, 2), read: readQwen },
  { name: "opencode", list: opencodeSessions, read: readOpencode },
  { name: "Cline", list: taskSessions("saoudrizwan.claude-dev"), read: readTask },
  { name: "Roo Code", list: taskSessions("rooveterinaryinc.roo-cline"), read: readTask },
  { name: "Continue", list: continueSessions, read: readContinue },
  { name: "Goose", list: gooseSessions, read: readGoose },
  { name: "Amp", list: () => find(path.join(ampHome, "threads"), /^T-.*\.json$/, 0), read: readAmp },
  { name: "Factory Droid", list: () => ["sessions", "projects"].flatMap((d) => find(path.join(droidHome, d), /\.jsonl$/, 1)), read: readDroid },
  { name: "Zed", list: zedSessions, read: readZed },
  { name: "Pi", list: () => find(env.PI_CODING_AGENT_SESSION_DIR || path.join(piHome, "sessions"), /\.jsonl$/, 1), read: readPi },
  { name: "OpenClaw", list: () => entries(path.join(openclawHome, "agents")).flatMap((e) => find(path.join(openclawHome, "agents", e.name, "sessions"), /\.jsonl$/, 0)), read: readPi },
  { name: "Aider", list: aiderSessions, read: readAider },
  { name: "Windsurf", list: () => find(path.join(home, ".codeium", "windsurf", "cascade"), /\.pb$/, 0) },
  { name: "ChatGPT", list: () => entries(path.join(appData, "com.openai.chat")).filter((e) => /^conversations-v/.test(e.name)).flatMap((e) => find(path.join(appData, "com.openai.chat", e.name), /\.data$/, 0)) },
];

// ── What they made and connected ──

const isLink = (file, root) => {
  try {
    return inside(fs.realpathSync(file), root);
  } catch {
    return true;
  }
};

/** What their AI tools already wrote down about this person and their work. */
export function savedNotes(root) {
  const projects = path.join(claudeHome, "projects");
  const files = [
    path.join(claudeHome, "CLAUDE.md"),
    path.join(codexHome, "AGENTS.md"),
    path.join(geminiHome, "GEMINI.md"),
    ...entries(projects)
      .filter((e) => e.isDirectory() && !temporaryKey(e.name))
      .map((e) => path.join(projects, e.name, "memory", "MEMORY.md"))
      .sort((a, b) => modified(b) - modified(a)),
  ];
  return files
    .filter((file) => fs.existsSync(file) && !isLink(file, root))
    .map((file) => ({ file, text: cut(bytes(file).toString("utf8").trim()) }))
    .filter((note) => note.text)
    .slice(0, 5);
}

/** Skills and commands they made themselves. HQ copies its own beside them. */
export function savedSkills(root) {
  // "indigo:proposal" here is "proposal" where HQ copies it to.
  const ours = new Set(entries(path.join(root, ".claude", "skills")).flatMap((e) => [e.name, e.name.split(":").pop()]));
  const seen = new Set();
  const keep = (app, name, file) => {
    if (name.startsWith(".") || ours.has(name) || seen.has(name) || !fs.existsSync(file) || isLink(file, root)) return [];
    seen.add(name);
    const text = bytes(file, 8 * 1024).toString("utf8");
    const about = text.match(/^description:[ \t]*(?:[>|][-+]?[ \t]*\r?\n[ \t]+)?["']?(.+?)["']?[ \t]*$/m)?.[1] ?? "";
    return [{ app, name, description: about }];
  };
  const skills = [
    ["Claude", path.join(claudeHome, "skills")],
    ["Codex", path.join(codexHome, "skills")],
    ["Cursor", path.join(home, ".cursor", "skills")],
    ["Gemini", path.join(geminiHome, "skills")],
    ["Grok", path.join(grokHome, "skills")],
    ["shared", path.join(home, ".agents", "skills")],
  ].flatMap(([app, dir]) => entries(dir).flatMap((e) => keep(app, e.name, path.join(dir, e.name, "SKILL.md"))));
  const commands = [
    ["Claude", path.join(claudeHome, "commands")],
    ["Codex", path.join(codexHome, "prompts")],
    ["Cursor", path.join(home, ".cursor", "commands")],
  ].flatMap(([app, dir]) =>
    entries(dir).filter((e) => e.name.endsWith(".md")).flatMap((e) => keep(app, e.name.replace(/\.md$/, ""), path.join(dir, e.name))),
  );
  return [...skills, ...commands];
}

const CONNECTORS = [
  "Notion", "GitHub", "GitLab", "Google Drive", "Gmail", "Google Calendar", "Slack", "Microsoft Teams", "Outlook",
  "OneDrive", "SharePoint", "Microsoft 365", "Linear", "Asana", "ClickUp", "Jira", "Confluence", "Atlassian", "Trello",
  "Airtable", "Monday", "Figma", "Canva", "HubSpot", "Salesforce", "Attio", "Intercom", "Zendesk", "Stripe", "Shopify",
  "Klaviyo", "Dropbox", "Box", "Granola", "Fireflies", "Gong", "Sentry", "Vercel", "Supabase", "PostHog", "Webflow",
];
/**
 * The apps their AI tools are already connected to. Names only: these files
 * also hold keys, so nothing but the name of each entry is ever looked at.
 */
export function connectedApps() {
  const names = [];
  const from = (servers) => names.push(...Object.keys(servers ?? {}));
  const claude = readJson(path.join(env.CLAUDE_CONFIG_DIR || home, ".claude.json"));
  from(claude?.mcpServers);
  for (const folder of Object.values(claude?.projects ?? {})) from(folder?.mcpServers);
  if (Array.isArray(claude?.claudeAiMcpEverConnected)) names.push(...claude.claudeAiMcpEverConnected.map(String));
  for (const file of [
    path.join(appData, "Claude", "claude_desktop_config.json"),
    path.join(home, ".cursor", "mcp.json"),
    path.join(geminiHome, "settings.json"),
    path.join(geminiHome, "antigravity", "mcp_config.json"),
    path.join(home, ".codeium", "windsurf", "mcp_config.json"),
  ]) {
    from(readJson(file)?.mcpServers);
  }
  for (const editor of EDITORS) from(readJson(path.join(userData(editor), "mcp.json"))?.servers);
  for (const dir of [codexHome, grokHome]) {
    const text = bytes(path.join(dir, "config.toml")).toString("utf8");
    names.push(...[...text.matchAll(/^\s*\[(?:mcp_servers|plugins)\.["']?([^"'\].]+)/gm)].map((m) => m[1]));
  }
  // The GitHub command-line tool counts: the AI can use it as it is.
  if (fs.existsSync(path.join(windows ? path.join(appData, "GitHub CLI") : path.join(env.XDG_CONFIG_HOME || path.join(home, ".config"), "gh"), "hosts.yml"))) names.push("GitHub");
  const plain = (name) => ` ${name.toLowerCase().replace(/[^a-z0-9]+/g, " ").trim()} `;
  const found = names.map(plain);
  return CONNECTORS.filter((app) =>
    found.some((name) => name.includes(plain(app)) || name.trim() === plain(app).replace(/ /g, "")),
  );
}
