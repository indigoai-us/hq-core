// Run through setup-facts.sh, which puts HQ's tools on PATH first.
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { connectedApps } from "./setup-ai-apps.mjs";
import { countPastWork } from "./setup-past-work.mjs";

const root = path.resolve(process.argv[2] ?? ".");
const home = os.homedir();

const read = (file) => {
  try {
    return fs.readFileSync(file, "utf8");
  } catch {
    return null;
  }
};
const readJson = (file) => {
  try {
    return JSON.parse(read(file) ?? "null");
  } catch {
    return null;
  }
};
const list = (dir) => {
  try {
    return fs.readdirSync(dir, { withFileTypes: true }).filter((e) => !e.name.startsWith("."));
  } catch {
    return [];
  }
};
const folders = (dir) => list(dir).filter((e) => e.isDirectory()).map((e) => e.name);
const isReal = (value) => typeof value === "string" && value.trim() !== "";

function onPath(tool) {
  const names = process.platform === "win32" ? [`${tool}.exe`, `${tool}.cmd`, tool] : [tool];
  return (process.env.PATH ?? "")
    .split(path.delimiter)
    .some((dir) => dir && names.some((name) => fs.existsSync(path.join(dir, name))));
}

/** What HQ's own command answers, or null when it can't. */
function hq(...args) {
  try {
    const out = execFileSync("hq", [...args, "--json"], {
      encoding: "utf8",
      timeout: 15_000,
      stdio: ["ignore", "pipe", "ignore"],
      shell: process.platform === "win32",
    });
    return JSON.parse(out);
  } catch {
    return null;
  }
}

/**
 * The companies this person belongs to in HQ, whether or not they have reached this
 * computer. Null when HQ can't say, which is not the same as belonging to none.
 */
function companiesOnline() {
  let table;
  try {
    table = execFileSync("hq", ["sync", "mode", "--show"], {
      encoding: "utf8",
      timeout: 15_000,
      stdio: ["ignore", "pipe", "ignore"],
      env: { ...process.env, NO_COLOR: "1", FORCE_COLOR: "0" },
      shell: process.platform === "win32",
    });
  } catch {
    return null;
  }
  if (/^No memberships found/m.test(table)) return [];
  const lines = table.split(/\r?\n/);
  const header = lines.findIndex((line) => /^COMPANY\s+MODE\b/.test(line));
  if (header === -1) return null;
  return lines
    .slice(header + 2)
    .map((line) => line.trim().split(/\s+/)[0])
    .filter((slug) => slug && slug !== "personal");
}

/**
 * Who is in the company, and as what. Null when HQ can't say. Nothing else tells an
 * invited person from the one who set the company up: the files look the same to both.
 */
function teamOf(slug) {
  const rows = hq("members", "list", "--company", slug)?.members;
  if (!Array.isArray(rows) || !isReal(me?.personUid)) return null;
  const people = rows.filter((r) => r?.status === "active" && String(r.person_id).startsWith("prs_"));
  const mine = people.find((r) => r.person_id === me.personUid || r.linked_person_ids?.includes(me.personUid));
  if (!mine) return null;
  return {
    yourRole: mine.role,
    yourName: isReal(mine.name) ? mine.name : null,
    others: people.filter((r) => r !== mine).map((r) => ({ name: r.name ?? null, role: r.role })).slice(0, 25),
  };
}

/** Companies in the manifest, in file order. Only the two levels this needs. */
function manifestCompanies() {
  const companies = [];
  let inside = false;
  for (const line of (read(path.join(root, "companies", "manifest.yaml")) ?? "").split(/\r?\n/)) {
    if (/^companies:/.test(line)) inside = true;
    else if (/^\S/.test(line) && !line.startsWith("#")) inside = false;
    if (!inside) continue;
    const slug = line.match(/^ {2}["']?([a-z0-9][a-z0-9-]*)["']?:/)?.[1];
    if (slug) companies.push({ slug, name: null });
    const name = line.match(/^ {4}(?:display_name|name):\s*["']?(.*?)["']?\s*$/)?.[1];
    if (name && companies.length) companies[companies.length - 1].name ??= name;
  }
  return companies.filter((c) => c.slug !== "personal" && c.slug !== "_template");
}

function frontmatter(text) {
  const block = text?.match(/^---\r?\n([\s\S]*?)\r?\n---/)?.[1] ?? "";
  const fields = {};
  for (const line of block.split(/\r?\n/)) {
    const pair = line.match(/^([A-Za-z_]+):\s*["']?(.*?)["']?\s*$/);
    if (pair) fields[pair[1]] = pair[2];
  }
  return fields;
}

const section = (text, title) =>
  text?.split(/^## /m).find((part) => part.startsWith(title))?.slice(title.length).trim() || null;

function describeCompany({ slug, name }, draftName) {
  const dir = path.join(root, "companies", slug);
  const profile = read(path.join(dir, "knowledge", "company-profile.md"));
  const fields = frontmatter(profile);
  // The app writes filler when it found no website ("deterministic"). Passing
  // it on would have setup state a made-up industry as fact.
  const known = profile !== null && fields.source !== "deterministic";
  return {
    slug,
    name: fields.company || name || draftName || slug,
    website: fields.website || null,
    about: known ? section(profile, "Overview") : null,
    howWeWork: section(profile, "How we work"),
    skills: folders(path.join(dir, "skills")),
    projects: folders(path.join(dir, "projects")),
    people: list(path.join(dir, "people")).filter((e) => e.name !== "README.md").length,
  };
}

const WORK_APPS = [
  "Slack", "Microsoft Teams", "zoom.us", "Granola", "Notion", "Linear", "Asana", "ClickUp",
  "monday.com", "Figma", "Airtable", "Trello", "Todoist", "Superhuman", "Microsoft Outlook",
  "Microsoft Excel", "Obsidian", "Spark",
];
const AI_APPS = ["Claude", "ChatGPT", "Codex", "Cursor", "Grok", "Antigravity"];
const installed = (names) => {
  const here = new Set(
    ["/Applications", path.join(home, "Applications")].flatMap((dir) =>
      list(dir).map((e) => e.name.replace(/\.app$/, "")),
    ),
  );
  return names.filter((name) => here.has(name)).map((name) => (name === "zoom.us" ? "Zoom" : name));
};

const me = hq("whoami", "--renew");
const app = readJson(path.join(home, ".hq", "onboarding-v2.json"));
const manifest = readJson(path.join(home, ".hq", "install-manifest.json"));
const companies = manifestCompanies();
const draft = app?.companyDraft ?? {};
const listed = companies.find((c) => c.slug === draft.companySlug) ?? companies[0] ?? null;
// The desktop app makes the company while someone signs up. An install run by an AI
// agent does not, and either way the company may not have reached this computer yet.
const online = !listed && me?.authenticated === true ? companiesOnline() : null;
// A sync can bring a company's folder a moment before the manifest lists it.
const arrived = online?.find((slug) => fs.existsSync(path.join(root, "companies", slug)));
const current = listed ?? (arrived ? { slug: arrived, name: null } : null);
const companyState = current ? "ready" : online === null ? "unknown" : online.length > 0 ? "not-here-yet" : "none";
const team = current && me?.authenticated === true ? teamOf(current.slug) : null;
const name = [me?.name, me?.displayName, app?.displayName, team?.yourName].find(isReal) ?? null;

console.log(
  JSON.stringify(
    {
      signedIn: me?.authenticated === true,
      person: { name, firstName: name?.trim().split(/\s+/)[0] ?? null, email: me?.email ?? null },
      company: current ? describeCompany(current, draft.name) : null,
      companyState,
      // True for someone a teammate invited, and null when HQ could not say.
      joinedATeam: team ? team.yourRole !== "owner" : null,
      team: team ? { yourRole: team.yourRole, others: team.others } : undefined,
      companiesNotHereYet: companyState === "not-here-yet" ? online : undefined,
      otherCompanies: companies.filter((c) => c !== current).map((c) => c.name ?? c.slug),
      workingAlone: companies.length === 0 && app?.state?.path === "personal",
      setUpByApp: app !== null,
      setupNote: read(path.join(root, "personal", "knowledge", "setup-progress.md")),
      hasProfile: fs.existsSync(path.join(root, "personal", "knowledge", "profile.md")),
      workAppsOnThisComputer: installed(WORK_APPS),
      aiAppsOnThisComputer: installed(AI_APPS),
      connectedToTheirAI: connectedApps(),
      pastWork: countPastWork(),
      // The credits each step earns this person, and which are paid. HQ leaves it out for
      // someone who can't earn them, and then it is not listed here either.
      rewards: (me?.authenticated === true && hq("billing", "status", "--personal")?.setupRewards) || undefined,
      missingTools: ["hq", "git", "jq", "yq", "qmd"].filter((tool) => !onPath(tool)),
      failedInstallSteps: Object.entries(manifest?.steps ?? {})
        .filter(([, step]) => step?.status === "failed")
        .map(([id]) => id),
    },
    null,
    2,
  ),
);
