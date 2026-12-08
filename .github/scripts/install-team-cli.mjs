#!/usr/bin/env node
/**
 * install-team-cli.mjs — stage one exact hq CLI team build for the start check.
 *
 *   node install-team-cli.mjs --stable-cli <dir> --version <ver> \
 *     --manifest-sha256 <hex> --git-sha <sha> --dest <dir>
 *
 * channels/team.json needs a staff sign-in that CI does not have, so the hq-cli
 * team-channel run tells this repo which version it published (event
 * hq-cli-team-published). The release files under releases/v<ver>/ are public.
 *
 * Verification uses the code and trusted keys of the public stable CLI from
 * npm (--stable-cli, its package root), the same code a machine's updater runs:
 *   1. release-manifest.json must hash to --manifest-sha256 and carry a valid
 *      Ed25519 signature (release-manifest.sig) from a trusted release key;
 *   2. the manifest must name --version and --git-sha;
 *   3. the CLI, hook engine and qmd archives must match the manifest's sha256
 *      and size.
 * Then it lays the build out the way the updater does: qmd linked into the CLI,
 * the hook engine bundled as the CLI's engine package. Prints the CLI package
 * root (holding dist/index.js) on stdout. Any failure exits non-zero.
 */
import * as fs from "node:fs";
import * as path from "node:path";
import { pathToFileURL } from "node:url";

function arg(name) {
  const i = process.argv.indexOf(name);
  if (i === -1 || !process.argv[i + 1]) throw new Error(`${name} is required`);
  return process.argv[i + 1];
}

const TEAM_VERSION_RE = /^\d+\.\d+\.\d+-team\.\d+\.g[0-9a-f]{7,40}$/;

function locateRoot(dir, markerRel) {
  if (fs.existsSync(path.join(dir, markerRel))) return dir;
  const subdirs = fs.readdirSync(dir, { withFileTypes: true }).filter((e) => e.isDirectory());
  if (subdirs.length === 1 && fs.existsSync(path.join(dir, subdirs[0].name, markerRel))) {
    return path.join(dir, subdirs[0].name);
  }
  throw new Error(`${markerRel} not found in the extracted archive`);
}

function locateHookBinary(dir) {
  const bin = process.platform === "win32" ? "hq-hook.exe" : "hq-hook";
  const app = path.join("hq-hook.app", "Contents", "MacOS", "hq-hook");
  const candidates = [];
  if (process.platform === "darwin") {
    candidates.push(path.join(dir, app), path.join(dir, "bin", app), path.join(dir, "package", "bin", app));
  }
  candidates.push(path.join(dir, bin), path.join(dir, "bin", bin), path.join(dir, "package", "bin", bin));
  const found = candidates.find((c) => fs.existsSync(c));
  if (!found) throw new Error("the hook engine archive has no hq-hook binary");
  return found;
}

function artifactUrl(baseUrl, version, artifactPath) {
  if (/^https?:\/\//i.test(artifactPath)) {
    if (!artifactPath.startsWith(`${baseUrl}/`)) throw new Error(`artifact outside the release host: ${artifactPath}`);
    return artifactPath;
  }
  const cleaned = artifactPath.replace(/^\/+/, "");
  if (cleaned.startsWith("releases/") || cleaned.startsWith("qmd/")) return `${baseUrl}/${cleaned}`;
  return `${baseUrl}/releases/v${version}/${cleaned}`;
}

async function main() {
  const stableCli = path.resolve(arg("--stable-cli"));
  const version = arg("--version");
  const manifestSha = arg("--manifest-sha256");
  const gitSha = arg("--git-sha");
  const dest = path.resolve(arg("--dest"));
  if (!TEAM_VERSION_RE.test(version)) throw new Error(`not a team version: ${version}`);
  if (!/^[0-9a-f]{64}$/.test(manifestSha)) throw new Error("--manifest-sha256 must be 64 hex characters");
  if (!/^[0-9a-f]{40}$/.test(gitSha)) throw new Error("--git-sha must be a full commit");

  const mod = await import(pathToFileURL(path.join(stableCli, "dist", "utils", "cli-s3-update.js")).href);
  for (const fn of [
    "fetchAndVerifyReleaseManifest",
    "downloadVerifiedArtifact",
    "extractTarGz",
    "bundleHookEnginePackage",
    "resolveCurrentPlatform",
    "resolveCliReleaseBaseUrl",
  ]) {
    if (typeof mod[fn] !== "function") throw new Error(`the stable CLI has no ${fn}; cannot verify the team build`);
  }

  const baseUrl = mod.resolveCliReleaseBaseUrl(process.env).replace(/\/+$/, "");
  // The pointer team.json would give, built from what the publish run sent.
  // channel only decides whether a Cognito header is sent; releases/* is public.
  const pointer = { version, manifest_sha256: manifestSha, channel: "stable" };
  const manifest = await mod.fetchAndVerifyReleaseManifest(pointer, { baseUrl, env: process.env });
  if (manifest.git_sha !== gitSha) {
    throw new Error(`the signed manifest names commit ${manifest.git_sha}, not ${gitSha}`);
  }

  const platformKey = mod.resolveCurrentPlatform(process.platform, process.arch);
  const art = manifest.artifacts[platformKey];
  const qmdArt = manifest.qmd_pack.artifacts[platformKey];
  if (!art) throw new Error(`v${version} has no build for ${platformKey}`);
  if (!qmdArt) throw new Error(`v${version} has no qmd pack for ${platformKey}`);

  fs.rmSync(dest, { recursive: true, force: true });
  const downloads = path.join(dest, "downloads");
  fs.mkdirSync(downloads, { recursive: true });
  const fetchOne = async (file, sha, size) => {
    const out = path.join(downloads, path.basename(file));
    await mod.downloadVerifiedArtifact(artifactUrl(baseUrl, version, file), out, sha, size, {});
    return out;
  };
  const cliTar = await fetchOne(art.cli_tarball, art.cli_sha256, art.cli_size);
  const hookTar = await fetchOne(art.hook_tarball, art.hook_sha256, art.hook_size);
  const qmdTar = await fetchOne(qmdArt.file, qmdArt.sha256, qmdArt.size);

  mod.extractTarGz(cliTar, path.join(dest, "cli"));
  mod.extractTarGz(hookTar, path.join(dest, "hook"));
  mod.extractTarGz(qmdTar, path.join(dest, "qmd"));
  const cliRoot = locateRoot(path.join(dest, "cli"), path.join("dist", "index.js"));
  const qmdRoot = locateRoot(path.join(dest, "qmd"), "package.json");

  const qmdLink = path.join(cliRoot, "node_modules", "@tobilu", "qmd");
  fs.mkdirSync(path.dirname(qmdLink), { recursive: true });
  fs.rmSync(qmdLink, { recursive: true, force: true });
  fs.symlinkSync(qmdRoot, qmdLink, process.platform === "win32" ? "junction" : undefined);

  const hookBin = locateHookBinary(path.join(dest, "hook"));
  if (process.platform !== "win32") fs.chmodSync(hookBin, 0o755);
  const hookVersion = art.hook_build_version || version;
  const bundled = mod.bundleHookEnginePackage(cliRoot, hookBin, hookVersion, platformKey, process.platform, (m) =>
    console.error(m),
  );
  if (!bundled) throw new Error("the hook engine in the release does not match the CLI");

  console.error(`verified and staged hq ${version} (${platformKey}, commit ${gitSha.slice(0, 12)})`);
  process.stdout.write(`${cliRoot}\n`);
}

main().catch((err) => {
  console.error(`team build not installed: ${err instanceof Error ? err.message : String(err)}`);
  process.exit(1);
});
