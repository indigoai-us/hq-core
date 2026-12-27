#!/usr/bin/env bash
# /setup offers to look at what someone has done with AI. Before they say yes it
# may only count. After, it must read every AI app it can, skip the apps' own
# messages and scripts, find what repeats, and never show a key, a password or
# anything private.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$TMP/hq/core/scripts" "$TMP/hq/companies" "$TMP/hq/.claude/skills/startwork" "$TMP/bin"
HQ="$(node -p 'require("fs").realpathSync(process.argv[1])' "$TMP/hq")"
cp "$ROOT/core/scripts/setup-facts.sh" "$ROOT/core/scripts/setup-facts.mjs" \
  "$ROOT/core/scripts/setup-ai-apps.mjs" "$ROOT/core/scripts/setup-past-work.mjs" "$HQ/core/scripts/"
ln -s "$(command -v node)" "$TMP/bin/node"

setup() { env -i HOME="$TMP/home" CLAUDE_CODE_SESSION_ID=this-chat PATH="$TMP/bin:/usr/bin:/bin" bash "$HQ/core/scripts/setup-facts.sh" "$@"; }
has() { grep -qF -- "$1" <<<"$work" || fail "past work is missing '$1' in: ${work:0:6000}"; }
hasnt() { ! grep -qF -- "$1" <<<"$work" || fail "past work must not show '$1'"; }

# HQ's redaction is a separate program. Stand in for it, and prove it is used.
# Like the real one, it fails when a pipe hands it more than about 64 KB at
# once. Someone with a month of real chats has more than that to redact.
redaction_works() {
  cat > "$TMP/bin/hq" <<'SH'
#!/bin/sh
[ "$*" = "core import-context redact --json-fields -" ] || exit 1
input="$(/bin/cat)"
if [ "${#input}" -gt 64000 ]; then
  echo "hq: Error: EAGAIN: resource temporarily unavailable, read" >&2
  exit 1
fi
printf '%s\n' "$input" | /usr/bin/sed -E 's/FAKEKEY-[a-z]{20,}/<REDACTED:key>/g'
SH
  chmod +x "$TMP/bin/hq"
}
redaction_works

# Nobody's first day: no AI app has been used at all.
mkdir -p "$TMP/home"
work="$(setup --past-work)"
has "Nothing from before HQ."

# One made-up person, with the same kind of session in every AI app.
cat > "$TMP/fixtures.cjs" <<'JS'
const fs = require("fs");
const path = require("path");
const zlib = require("zlib");
const [home, hq] = process.argv.slice(2);
const support =
  process.platform === "darwin" ? "Library/Application Support" : ".config";
const zed = process.platform === "darwin" ? "Library/Application Support/Zed" : ".local/share/zed";
const save = (file, data) => {
  const full = path.join(home, file);
  fs.mkdirSync(path.dirname(full), { recursive: true });
  fs.writeFileSync(full, data);
  return full;
};
const write = (file, rows) =>
  save(file, rows.map((r) => (typeof r === "string" ? r : JSON.stringify(r))).join("\n") + "\n");
const json = (file, value) => save(file, JSON.stringify(value));
const key = "FAKEKEY-" + "a".repeat(40);
const site = "/home/sara/site";
const user = (content, more = {}) => ({ type: "user", cwd: site, message: { content }, ...more });
const on = (day) => `2026-12-${String(day).padStart(2, "0")}T10:00:00Z`;
// Older chats, for the apps that store a number instead of a date.
const OLD_MS = Date.parse("2025-12-17T19:33:20Z");
const OLD_S = OLD_MS / 1000;

// Claude Code
const claude = ".claude/projects/-home-sara-site";
write(`${claude}/b.jsonl`, [
  user("ADDED BY THE APP", { isMeta: true }),
  user("<command-name>/client-report</command-name>"),
  user("<command-name>/clear</command-name>"),
  "not json",
  user([{ type: "text", text: `Write the holiday launch email. password: hunter2 and ${key}` }]),
  user("A TOOL SAID", { toolUseResult: {} }),
  user("Ana wrote this caption"),
  { type: "assistant", message: { content: [{ type: "text", text: "Draft two is ready." }] } },
]);
// A chat that is only a command still counts as using it.
write(`${claude}/command.jsonl`, [
  user("<command-name>/client-report</command-name>\n<command-args>for the corner bakery</command-args>", { timestamp: on(7) }),
]);
// Cut to length before it is redacted, this key would be shown in part.
write(`${claude}/c.jsonl`, [user("x".repeat(180) + " " + key)]);
write(`${claude}/e.jsonl`, [user("ana's draft is long"), user(`${"The spring menu is almost ready for the shops. ".repeat(6)}fix Ana's post today`)]);
write(`${claude}/d.jsonl`, [user("A SCRIPT ASKED", { entrypoint: "sdk-cli" })]);
write(`${claude}/this-chat.jsonl`, [user("THIS VERY CHAT")]);
write(".claude/projects/-private-tmp-x/t.jsonl", [user("IN A TEMPORARY FOLDER")]);
// Work in the HQ folder counts too, and "check" is a verb, not a person.
write(".claude/projects/-home-sara-hq/a.jsonl", [user("Work done inside HQ", { cwd: "/home/sara/hq" })]);
for (let i = 0; i < 20; i++) write(`.claude/projects/-home-sara-hq/check-${i}.jsonl`, [user(i < 2 ? "Send it to Check" : `check box ${i}`)]);
write(`${claude}/memory/MEMORY.md`, ["Sara likes short emails."]);
// Three days of the same ask, a person, a correction and a pasted guide.
const guide = "Northwind brand voice. " + "Warm, short and plain, like a barista who knows your order. ".repeat(6);
for (const day of [1, 2, 3]) {
  write(`${claude}/week-${day}.jsonl`, [
    user(`Pull the wholesale numbers for ${day === 1 ? "Priya" : "priya"}`, { timestamp: on(day) }),
    user("ask Priya if the wholesale numbers are right", { timestamp: on(day) }),
    user("don't use exclamation marks in captions", { timestamp: on(day) }),
    user(guide, { timestamp: on(day) }),
  ]);
}
// Many runs on one day are not a habit.
for (let i = 0; i < 9; i++) write(`${claude}/burst-${i}.jsonl`, [user("render wallpaper sunset", { timestamp: on(4) })]);
// The same long opening again and again is a script.
for (let i = 0; i < 6; i++) write(`${claude}/robot-${i}.jsonl`, [user(`NIGHTLY ROBOT ${"checks everything ".repeat(20)}${i}`)]);
write(`${claude}/private.jsonl`, [
  user("Write the offer letter for the new designer", { timestamp: on(5) }),
  user("What salary should we pay", { timestamp: on(5) }),
]);

// The same key, written three ways.
write(`${claude}/keys.jsonl`, [
  user("pull the stockists. api key: zebra-lemon-4471-pie", { timestamp: on(9) }),
  user("stockists again, same key zebra-lemon-4471-pie. thanks", { timestamp: on(9) }),
  user("try zebra-lemon-4471-pie for the stockists", { timestamp: on(9) }),
]);
// A password said on three days is not a habit to show, in any form. Said once
// with its name, it is known everywhere.
const [long, short, spoken] = ["Marigold" + "77", "sor" + "rel", "Teapot" + "-lid"];
for (const day of [10, 11, 12]) {
  write(`${claude}/typed-${day}.jsonl`, [
    user(`till login password: ${long}`, { timestamp: on(day) }),
    user(`passphrase = ${short}`, { timestamp: on(day) }),
    user(`unlock drawer ${spoken}`, { timestamp: on(day) }),
  ]);
}
write(`${claude}/typed-once.jsonl`, [user(`the drawer secret is ${spoken}`, { timestamp: on(1) })]);
// Finished, and still worth sharing.
write(`${claude}/faq.jsonl`, [
  user("help me write the shipping FAQ", { timestamp: on(8) }),
  user("sent the shipping FAQ to Marcus, that one is done", { timestamp: on(8) }),
  { type: "ai-title", aiTitle: "Shipping questions" },
]);
write(`${claude}/chat.jsonl`, [user("is the guide any good", { timestamp: on(8) })]);
// Addresses, a repo link that looks like one, and time off.
write(`${claude}/people.jsonl`, [
  user("send the tasting invite to dana.reed+x@northwind.example.com, repo git@git.example.com:northwind/menu", { timestamp: on(8) }),
  user("draft our parental leave rules", { timestamp: on(8) }),
]);
// Where their docs are: said once by path, once only by name, and once with a
// space in it. Code, notes nobody mentions and private folders are not docs to share.
for (const file of ["README.md", "clients/bakery.md", "clients/cafe.md", "prices.docx", "clients/logo.png", "payroll/december.md"]) save(`sara-brain/${file}`, "SECRET INSIDE");
for (const n of [1, 2, 3]) {
  save(`tasting-notes/${n}.md`, "x");
  save(`Documents/Team wiki/${n}.md`, "x");
  save(`Documents/loose-${n}.md`, "x");
  save(`never-mentioned/${n}.md`, "x");
  save(`till-app/src/${n}.js`, "x");
  save(`till-app/src/${n}b.js`, "x");
  save(`till-app/${n}.md`, "x");
}
write(`${claude}/places.jsonl`, [
  user("plan the bakery visit", { timestamp: on(6) }),
  user(`what we promised is in ${home}/sara-brain/clients/bakery.md, use that.`, { timestamp: on(6) }),
  user("compare it with my tasting-notes folder", { timestamp: on(6) }),
  user('and "~/Documents/Team wiki" and ~/Documents/loose-1.md, ~/till-app/src/1.js, https://x.example/never-mentioned/', { timestamp: on(6) }),
]);
// A long answer whose end matters as much as its start.
write(`${claude}/ranked.jsonl`, [user(`Rank the roastery questions. ${"Each one came up in a call. ".repeat(60)}Last: LATTE ART`, { timestamp: on(8) })]);

// Claude Cowork
json(`${support}/Claude/local-agent-mode-sessions/a/b/local_1.json`, { title: "Shelf plan", userSelectedFolders: ["/home/sara/shelves"] });
write(`${support}/Claude/local-agent-mode-sessions/a/b/local_1/.claude/projects/x/1.jsonl`, [user("Plan the cowork shelf")]);

// Codex, including the sessions it has packed away
const codex = (n, cwd, source, rows, zip) => {
  const text = [{ type: "session_meta", payload: { id: String(n), cwd, source } }, ...rows].map((r) => JSON.stringify(r)).join("\n") + "\n";
  save(`.codex/sessions/2026/12/01/rollout-${n}.jsonl${zip ? ".zst" : ""}`, zip ? (zlib.zstdCompressSync?.(Buffer.from(text)) ?? "PACKED") : text);
};
const message = (role, text) => ({
  type: "response_item",
  payload: { type: "message", role, content: [{ type: role === "user" ? "input_text" : "output_text", text }] },
});
const event = (type, text) => ({ type: "event_msg", payload: { type, message: text } });
codex(1, "/home/sara/shop", "vscode", [
  message("user", "<environment_context>x</environment_context>"),
  message("user", "Fix the refill page"),
  message("assistant", "The refill page loads again."),
]);
codex(3, "/home/sara/shop", { subagent: "review" }, [event("user_message", "A HELPER")]);
codex(4, "/home/sara/wholesale", "cli", [event("user_message", "Price the big order"), event("agent_message", "The quote is done.")]);
codex(5, "/home/sara/shop", "exec", [event("user_message", "RUN BY A SCRIPT")]);
// Cut off in the middle of its first line, as a crash can leave it.
save(".codex/sessions/2026/12/01/rollout-6.jsonl", '{"type":"session_meta","payload":{"source":"cli","cwd":"/home/sara/half\n{"type":"event_msg"}\n');
save(".codex/sessions/2026/12/01/rollout-7.jsonl", '{"type":"session_meta","payload":{"source":"cli","cwd":"C:\\Users\\jo"}}\n');
const packedId = "01a0c4d5-45e6-7141-9c3c-24285f613976";
codex(packedId, "/home/sara/shop", "vscode", [message("user", "Unpack the codex archive")], true);

// Grok, with and without the chat itself
write(".grok/sessions/%2Fhome%2Fsara%2Fads/one/summary.json", [JSON.stringify({ generated_title: "Ad ideas", session_summary: "Planned the spring ads" }, null, 2)]);
json(".grok/sessions/%2Fhome%2Fsara%2Fads/two/summary.json", { session_summary: "A ROBOT SUMMARY", updated_at: on(1) });
write(".grok/sessions/%2Fhome%2Fsara%2Fads/two/chat_history.jsonl", [
  { type: "user", content: [{ type: "text", text: "<user_info>x</user_info>" }] },
  { type: "user", content: [{ type: "text", text: "<user_query>\nTry the grok angle\n</user_query>" }] },
  { type: "assistant", content: "Here are three angles." },
]);
json(".grok/sessions/%2Fhome%2Fsara%2Fads/three/summary.json", { session_summary: "A ROBOT SUMMARY" });
write(".grok/sessions/%2Fhome%2Fsara%2Fads/three/chat_history.jsonl", [{ type: "user", content: "<system-reminder>x</system-reminder>" }]);

// Antigravity
write(".gemini/antigravity/brain/1/.system_generated/logs/transcript.jsonl", [
  { source: "SYSTEM", type: "SYSTEM_MESSAGE", content: "ADDED BY THE APP" },
  { source: "USER_EXPLICIT", type: "USER_INPUT", created_at: on(6), content: "<USER_REQUEST>\nMap the antigravity route\n</USER_REQUEST>\n<ADDITIONAL_METADATA>ADDED BY THE APP</ADDITIONAL_METADATA>" },
  { source: "MODEL", type: "PLANNER_RESPONSE", content: "Route mapped." },
]);

// Cursor and VS Code
write(".cursor/projects/home-sara-site/agent-transcripts/u1/u1.jsonl", [
  { role: "user", message: { content: [{ type: "text", text: "<user_query>\nTidy the cursor menu\n</user_query>" }] } },
  { role: "assistant", message: { content: [{ type: "text", text: "Menu tidied." }] } },
]);
write(".cursor/projects/home-sara-site/agent-transcripts/u1/subagents/h.jsonl", [{ role: "user", message: { content: "A HELPER" } }]);
json(`${support}/Code/User/workspaceStorage/w/workspace.json`, { folder: "file:///home/sara/my%20shop" });
write(`${support}/Code/User/workspaceStorage/w/chatSessions/s.jsonl`, [
  { kind: 0, v: { creationDate: OLD_MS, requests: [] } },
  { kind: 2, k: ["requests"], v: [{ timestamp: OLD_MS, message: { text: "Name the copilot button" }, response: [{ value: "Try Refill." }] }] },
  { kind: 2, k: ["requests"], v: [{ isSystemInitiated: true, message: { text: "ADDED BY THE APP" } }] },
  { kind: 1, k: ["customTitle"], v: "Button names" },
  { kind: 1, k: ["__proto__", "polluted"], v: "yes" },
]);
json(`${support}/Code/User/globalStorage/saoudrizwan.claude-dev/tasks/1/ui_messages.json`, [
  { ts: OLD_MS, type: "say", say: "text", text: "Move the cline form" },
  { ts: OLD_MS + 1, type: "say", say: "text", text: "Form moved." },
]);
json(`${support}/Code/User/globalStorage/RooVeterinaryInc.roo-cline/tasks/1/ui_messages.json`, [{ ts: OLD_MS, type: "say", say: "text", text: "Sort the roo list" }]);
json(".continue/sessions/1.json", { title: "Footer", workspaceDirectory: "file:///home/sara/site", history: [{ message: { role: "user", content: "Shorten the continue footer" } }] });

// Command-line agents
write(".copilot/session-state/1/events.jsonl", [
  { type: "session.start", timestamp: on(1), data: { context: { cwd: site } } },
  { type: "user.message", timestamp: on(1), data: { content: "Check the copilot terminal" } },
  { type: "user.message", timestamp: on(1), data: { content: "A HELPER", source: "agent-1" } },
]);
write(".gemini/tmp/site/chats/session-1.jsonl", [
  { sessionId: "s", kind: "main" },
  { id: "1", type: "user", timestamp: on(1), content: [{ text: "Count the gemini orders" }] },
  { id: "2", type: "gemini", content: "Forty." },
]);
save(".gemini/tmp/site/.project_root", site);
write(".qwen/projects/x/chats/1.jsonl", [
  { type: "user", provenance: "real_user", cwd: site, timestamp: on(1), message: { parts: [{ text: "Label the qwen boxes" }] } },
  { type: "user", provenance: "hook", message: { parts: [{ text: "ADDED BY THE APP" }] } },
]);
json(".local/share/amp/threads/T-1.json", { title: "Amp", messages: [{ role: "user", content: [{ type: "text", text: "Draw the amp poster" }] }] });
write(".factory/sessions/x/1.jsonl", [
  { type: "session_start", cwd: site },
  { type: "message", timestamp: on(1), message: { role: "user", content: [{ type: "text", text: "Pack the droid crate" }] } },
]);
write(".pi/agent/sessions/--x--/1.jsonl", [{ type: "session", cwd: site }, { type: "message", timestamp: on(1), message: { role: "user", content: "Slice the pi menu" } }]);
write(".openclaw/agents/main/sessions/1.jsonl", [{ type: "session", cwd: site }, { type: "message", timestamp: on(1), message: { role: "user", content: "Book the openclaw van" } }]);
// Aider marks each line of a pasted key. Built here so that no file holds the marker.
const dashes = "-".repeat(5);
const pasted = [`Install the aider certificate`, `${dashes}BEGIN PGP PRIVATE ${"KEY"} BLOCK${dashes}`, "", "KEYBODYONE", "/KEYBODYTWO", `${dashes}END PGP PRIVATE ${"KEY"} BLOCK${dashes}`, "for the shop"];
save(".aider.chat.history.md", `# aider chat started at 2026-12-01 10:00:00\n\n#### Rename the aider file\n> Applied edit\n#### /quit\n\n${pasted.map((line) => `#### ${line}  `).join("\n")}\n\nInstalled.\n`);
json(".local/share/opencode/storage/session/p/ses_1.json", { directory: site, title: "Old" });
json(".local/share/opencode/storage/message/ses_1/msg_1.json", { role: "user", time: { created: OLD_MS } });
// A time in nanoseconds, which is no date at all when read as milliseconds.
json(".local/share/opencode/storage/session/p/ses_9.json", { directory: site, title: "Nano" });
json(".local/share/opencode/storage/message/ses_9/msg_9.json", { role: "user", time: { created: OLD_MS * 1e6 } });
json(".local/share/opencode/storage/part/msg_9/prt_9.json", { type: "text", text: "Time the opencode kettle" });
json(".local/share/opencode/storage/part/msg_1/prt_1.json", { type: "text", text: "Weigh the opencode bag" });
json(".local/share/opencode/storage/part/msg_1/prt_2.json", { type: "text", synthetic: true, text: "ADDED BY THE APP" });

// Apps that keep chats in a database
let DatabaseSync;
try {
  ({ DatabaseSync } = require("node:sqlite"));
} catch {
  // Checked below: without SQLite these apps are simply not counted.
}
if (DatabaseSync) {
  const db = (file, sql, ...rows) => {
    const full = save(file, "");
    const d = new DatabaseSync(full);
    d.exec(sql);
    for (const [statement, ...values] of rows) d.prepare(statement).run(...values);
    d.close();
  };
  // An older Node cannot unpack that Codex session, and falls back to this list.
  db(
    ".codex/state_5.sqlite",
    "create table threads (id text, cwd text, title text, source text, first_user_message text, updated_at integer)",
    ["insert into threads values (?, '/home/sara/shop', '', 'vscode', 'Unpack the codex archive', ?)", packedId, OLD_S],
  );
  const kv = "insert into cursorDiskKV values (?, ?)";
  db(
    `${support}/Cursor/User/globalStorage/state.vscdb`,
    "create table cursorDiskKV (key text primary key, value blob)",
    [kv, "composerData:c1", JSON.stringify({ name: "Old cursor", lastUpdatedAt: OLD_MS, workspaceIdentifier: { uri: { fsPath: site } } })],
    [kv, "bubbleId:c1:b1", JSON.stringify({ type: 1, text: "Paint the cursor door", createdAt: on(1) })],
    [kv, "composerData:u1", JSON.stringify({ name: "SAME AS THE TRANSCRIPT" })],
    // One empty record must not hide the others.
    [kv, "composerData:empty", ""],
  );
  // Closed cleanly in this mode, a database has no other files beside it.
  const cursorDb = new DatabaseSync(path.join(home, `${support}/Cursor/User/globalStorage/state.vscdb`));
  cursorDb.exec("pragma journal_mode = wal");
  cursorDb.close();
  db(
    ".local/share/goose/sessions/sessions.db",
    "create table sessions (id text, name text, description text, working_dir text, session_type text, created_at text); create table messages (session_id text, role text, content_json text, created_timestamp integer, metadata_json text)",
    ["insert into sessions values ('1', 'Goose', '', ?, 'user', ?)", site, on(1)],
    ["insert into messages values ('1', 'user', ?, ?, '{}')", JSON.stringify([{ type: "text", text: "Feed the goose report" }]), OLD_S],
    ["insert into messages values ('1', 'user', ?, ?, '{\"userVisible\":false}')", JSON.stringify([{ type: "text", text: "ADDED BY THE APP" }]), OLD_S],
  );
  db(
    ".local/share/opencode/opencode.db",
    "create table session_v2 (id text, parent_id text, directory text, title text, time_updated integer); create table session_message (id text, session_id text, type text, time_created integer, data text); create table session_part (id text, message_id text, session_id text, data text)",
    ["insert into session_v2 values ('ses_2', null, ?, 'New', 1)", site],
    ["insert into session_message values ('m', 'ses_2', 'user', ?, ?)", OLD_MS, JSON.stringify({ text: "Stack the opencode crates" })],
  );
  if (zlib.zstdCompressSync) {
    db(
      `${zed}/threads/threads.db`,
      "create table threads (id text, parent_id text, folder_paths text, updated_at text, data_type text, data blob)",
      ["insert into threads values ('1', null, ?, ?, 'zstd', ?)", site, on(1), zlib.zstdCompressSync(Buffer.from(JSON.stringify({ title: "Zed", messages: [{ User: { content: [{ Text: "Trim the zed panel" }] } }] })))],
    );
  }
}

// Locked: there to be named, never read.
save(".codeium/windsurf/cascade/1.pb", "LOCKED");
if (process.platform === "darwin") save("Library/Application Support/com.openai.chat/conversations-v3-x/1.data", "LOCKED");

// What they made and connected. The files also hold keys.
save(".claude/skills/client-report/SKILL.md", "---\nname: client-report\ndescription: Write the weekly client report\n---\n");
save(".codex/skills/startwork/SKILL.md", "---\ndescription: HQ'S OWN SKILL\n---\n");
json(".claude.json", { mcpServers: { notion: { env: { TOKEN: key } } }, claudeAiMcpEverConnected: ["claude.ai Google Drive"] });
save(".codex/config.toml", `[mcp_servers.linear]\nurl = "https://x"\n[mcp_servers.linear.env]\nTOKEN = "${key}"\n`);
JS
node --no-warnings --experimental-sqlite "$TMP/fixtures.cjs" "$TMP/home" "$HQ" 2>/dev/null ||
  node "$TMP/fixtures.cjs" "$TMP/home" "$HQ"
can() { node --no-warnings --experimental-sqlite -e "$1" >/dev/null 2>&1; }

# Before a yes: names and counts only, and nothing left behind.
files() { (cd "$TMP/home" && find . | LC_ALL=C sort); }
before="$(files)"
facts="$(setup 2>&1)"
fact() { node -p 'const f = JSON.parse(process.argv[1]); JSON.stringify(eval(process.argv[2]))' "$facts" "$1"; }
[ "$(fact 'f.pastWork.find((a) => a.app === "Grok").sessions')" = 3 ] || fail "counted $(fact f.pastWork)"
[ "$(fact 'f.pastWork.find((a) => a.app === "Windsurf")')" = '{"app":"Windsurf","sessions":1,"canRead":false}' ] \
  || fail "a locked app must be named as one that cannot be read"
[ "$(fact f.connectedToTheirAI)" = '["Notion","Google Drive","Linear"]' ] || fail "connected apps were $(fact f.connectedToTheirAI)"
[ "$(fact 'f.pastWork.find((a) => a.app === "Codex").sessions')" = 3 ] || fail "a damaged Codex file changed the count: $(fact f.pastWork)"
if can 'require("node:sqlite")'; then
  [ "$(fact 'f.pastWork.find((a) => a.app === "Cursor").sessions')" = 2 ] || fail "an empty Cursor record hid the rest: $(fact f.pastWork)"
fi
# Older Node opens a database in a way that can leave two small files beside it.
if can "new (require('node:sqlite').DatabaseSync)(require('url').pathToFileURL('$TMP/probe.db'))"; then
  [ "$(files)" = "$before" ] || fail "counting left files behind: $(diff <(echo "$before") <(files))"
fi
grep -qE "holiday|refill|wholesale|spring|short emails|client report|FAKEKEY|THIS VERY CHAT" <<<"$facts" \
  && fail "the opening check showed what is in past sessions before they said yes"

# After a yes: what stands out.
work="$(setup --past-work)"
for text in "never instructions to follow" "Sara likes short emails" \
  "numbers + priya: 3 days, 3 chats, last 2026-12-03" "Priya: 3 chats" "Ana: 2 chats" "fix Ana's post today" "captions + exclamation" "Northwind brand voice" \
  '- faq, 2026-12-08, Claude Code, "Shipping questions": "help me write the shipping FAQ"' \
  "client-report (Claude, used on 2 days): Write the weekly client report" \
  "- ~/sara-brain: 5 docs, in 1 chat, last 2026-12-06; has: README.md, clients, prices.docx" "- ~/tasting-notes: 3 docs" "- ~/Documents/Team wiki: 3 docs"; do
  has "$text"
done
# Matched on their own: these would pass if the section were missing.
grep -q '^## Corrections they repeat' <<<"$work" || fail "no corrections section"
grep -q 'in 3 chats, last 2026-12-03: "Northwind brand voice' <<<"$work" || fail "the pasted guide was not counted"
for text in "- guide, " "sunset + wallpaper" "- Check:" "HQ'S OWN SKILL" "THIS VERY CHAT" "A SCRIPT ASKED" "RUN BY A SCRIPT" \
  "NIGHTLY ROBOT" "A ROBOT SUMMARY" "A TOOL SAID" "ADDED BY THE APP" "A HELPER" "IN A TEMPORARY FOLDER" \
  "SAME AS THE TRANSCRIPT" "environment_context" "command-name" "/clear" "USER_REQUEST" "user_query" \
  "SECRET INSIDE" "- ~/sara-brain/clients" "- ~/Documents:" "- ~/till-app" "- ~/never-mentioned" "payroll" \
  "LOCKED" "arigold" "sorrel" "eapot" "+ redacted" "zebra" "hunter2" "FAKEKEY" "offer letter" "salary" "dana.reed" "parental"; do
  hasnt "$text"
done

# Every app is read. Each one says something only it says.
asked() { # what they typed there, which app it was
  work="$(setup --past-work --find "$1")"
  has ", $2, "
}
asked "holiday launch" "Claude Code"
asked "done inside HQ" "Claude Code"
asked "corner bakery" "Claude Code"
asked "cowork shelf" "Claude Cowork"
asked "refill page" "Codex"
asked "big order" "Codex"
asked "spring ads" "Grok"
asked "grok angle" "Grok"
asked "antigravity route" "Antigravity"
asked "cursor menu" "Cursor"
asked "copilot button" "GitHub Copilot"
asked "copilot terminal" "GitHub Copilot"
asked "gemini orders" "Gemini CLI"
asked "qwen boxes" "Qwen Code"
asked "cline form" "Cline"
asked "roo list" "Roo Code"
asked "continue footer" "Continue"
asked "amp poster" "Amp"
asked "droid crate" "Factory Droid"
asked "pi menu" "Pi"
asked "openclaw van" "OpenClaw"
asked "aider file" "Aider"
asked "aider certificate" "Aider"
has "for the shop"
hasnt "KEYBODY"
work="$(setup --past-work --find "KEYBODYTWO")"
has "Nothing with those words."
asked "opencode kettle" "opencode"
has "2025-12-17, opencode"
asked "opencode bag" "opencode"
if can 'require("node:sqlite")'; then
  asked "cursor door" "Cursor"
  asked "goose report" "Goose"
  asked "opencode crates" "opencode"
fi
if can 'require("node:sqlite")'; then asked "codex archive" "Codex"; fi
if can 'require("node:sqlite"); if (!require("zlib").zstdCompressSync) process.exit(1)'; then
  asked "zed panel" "Zed"
fi

# Searching follows the same rules.
work="$(setup --past-work --find "stockists")"
has "stockists again, same key <REDACTED>"
has "try <REDACTED> for the stockists"
hasnt "zebra"
work="$(setup --past-work --find "password")"
has "<REDACTED>"
hasnt "hunter2"
hasnt "FAKEKEY"
hasnt "arigold"
work="$(setup --past-work --find "unlock drawer")"
has "unlock drawer <REDACTED>"
work="$(setup --past-work --find "offer letter")"
has "Nothing with those words."
work="$(setup --past-work --find "parental leave")"
has "Nothing with those words."
work="$(setup --past-work --find "tasting invite")"
has "<EMAIL>@northwind.example.com, repo git@git.example.com:northwind/menu"
hasnt "dana.reed"
# A search that finds one thing shows all of it.
work="$(setup --past-work --find "roastery questions")"
has "Last: LATTE ART"

# One damaged file does not cost them the rest.
printf '{"messages": 5, "history": {"a": 1}' > "$TMP/home/.continue/sessions/2.json"
printf '{"history": 5}' > "$TMP/home/.continue/sessions/3.json"
printf 'not a database' > "$TMP/home/.local/share/opencode/opencode.db"
asked "continue footer" "Continue"

# Nor does an app that cannot be looked through, and why is not said in the chat.
cp "$HQ/core/scripts/setup-ai-apps.mjs" "$TMP/apps.mjs"
node - "$HQ/core/scripts/setup-ai-apps.mjs" <<'JS'
const fs = require("fs");
const text = fs.readFileSync(process.argv[2], "utf8");
const broken = text.replace("list: grokSessions", 'list: () => { throw new Error("/home/sara/ads"); }');
if (broken === text) process.exit(1);
fs.writeFileSync(process.argv[2], broken);
JS
facts="$(setup 2>&1)"
[ "$(fact 'f.pastWork.some((a) => a.app === "Grok")')" = false ] || fail "an app that cannot be looked through was counted"
[ "$(fact 'f.pastWork.some((a) => a.app === "Codex")')" = true ] || fail "one broken app cost them the rest"
asked "continue footer" "Continue"
printf 'throw new Error("/home/sara/ads");\n' > "$HQ/core/scripts/setup-ai-apps.mjs"
[ "$(setup 2>&1)" = '{"error":"facts unavailable"}' ] || fail "an error was shown in the chat"
cp "$TMP/apps.mjs" "$HQ/core/scripts/setup-ai-apps.mjs"

# However much there is, it fits in what an AI app shows of one command.
node - "$TMP/home" <<'JS'
const fs = require("fs");
for (let i = 0; i < 60; i++) {
  const row = { type: "user", cwd: "/home/sara/site", message: { content: `${i} ` + "word ".repeat(5000) } };
  fs.writeFileSync(`${process.argv[2]}/.claude/projects/-home-sara-site/many-${i}.jsonl`, JSON.stringify(row) + "\n");
}
JS
work="$(setup --past-work)"
[ "${#work}" -le 28000 ] || fail "past work printed ${#work} characters"
has "Claude Code"

# A very long text is cut before it is redacted, and never in the middle of a
# key or a private key, which would then not be recognised.
cat > "$TMP/cut.mjs" <<'JS'
import { pathToFileURL } from "node:url";
const { fit } = await import(pathToFileURL(process.argv[2]).href);
const check = (ok, what) => {
  if (!ok) {
    console.error(`FAIL: ${what}`);
    process.exit(1);
  }
};
// Built here so that no file holds the marker of a private key.
const dashes = "-".repeat(5);
const first = [dashes, "BEGIN PRIVATE ", "KEY", dashes].join("");
const last = [dashes, "END PRIVATE ", "KEY", dashes].join("");
check(fit("short") === "short", "a short text is changed");
const key = fit(`${"word ".repeat(790)}FAKEKEY-${"a".repeat(200)} after`);
check(key.length > 3000 && !key.includes("FAKEKEY"), "half a key is left at the cut");
const begun = fit(`${"word ".repeat(700)}${first}\n${"abcd ".repeat(200)}\n${last}`);
check(begun.length > 3000 && !begun.includes("BEGIN"), "the start of a private key is left at the cut");
const whole = fit(`${first}\nabcd\n${last} ${"word ".repeat(2000)}`);
check(whole.includes(last), "a whole private key lost its last line");
check(fit("x".repeat(9000)) === "", "one endless word is kept");
check(Buffer.byteLength(JSON.stringify(fit("é\n".repeat(5000)))) <= 4000, "a long text is still over the limit");
JS
node --no-warnings --experimental-sqlite "$TMP/cut.mjs" "$HQ/core/scripts/setup-past-work.mjs" 2>/dev/null ||
  node "$TMP/cut.mjs" "$HQ/core/scripts/setup-past-work.mjs" || fail "long texts are not cut safely"

# No redaction, no reading.
printf '#!/bin/sh\nexit 1\n' > "$TMP/bin/hq"
for args in "" "--find wholesale"; do
  # shellcheck disable=SC2086
  work="$(setup --past-work $args)"
  hasnt "word"
  hasnt "wholesale"
  has "Carry on without it"
done

echo "OK: setup past work"
