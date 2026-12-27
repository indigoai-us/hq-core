/**
 * Native fail-open ClickHouse error telemetry helper for HQ core scripts & hooks.
 *
 * Emits scrubbed JSON payloads to `POST /v1/telemetry/errors` with strict
 * timeouts and zero external dependencies. Never throws or blocks normal execution.
 */

import { randomUUID } from "node:crypto";

export const DEFAULT_SERVICE_NAME = "hq-core";
const TARGET_PATH = "/v1/telemetry/errors";
const DEFAULT_TIMEOUT_MS = 1500;
const MIN_TIMEOUT_MS = 100;
const MAX_TIMEOUT_MS = 5000;
const MAX_MESSAGE_CHARS = 1500;
const MAX_STACK_FRAMES = 32;
const MAX_TAGS = 24;

let reportingInFlight = false;

function isPlaceholder(value) {
  const lower = String(value || "").trim().toLowerCase();
  return lower.length === 0 || lower === "placeholder" || lower.startsWith("placeholder-");
}

export function normalizeTelemetryUrl(rawUrl) {
  const trimmed = String(rawUrl || "").trim();
  if (!trimmed) return undefined;
  let parsed;
  try {
    parsed = new URL(trimmed);
  } catch {
    return undefined;
  }
  if (parsed.protocol !== "https:" && parsed.protocol !== "http:") {
    return undefined;
  }
  const cleanPath = parsed.pathname.replace(/\/+$/, "");
  if (cleanPath === "" || cleanPath === "/") {
    parsed.pathname = TARGET_PATH;
  } else if (!cleanPath.endsWith(TARGET_PATH)) {
    parsed.pathname = `${cleanPath}${TARGET_PATH}`;
  } else {
    parsed.pathname = cleanPath;
  }
  return parsed.toString();
}

export function resolveTelemetryConfig(env = process.env) {
  if (env.HQ_ERROR_TELEMETRY_DISABLED === "1") return undefined;
  const rawUrl = env.HQ_ERROR_TELEMETRY_URL || env.HQ_ERROR_TELEMETRY_ENDPOINT || "";
  const url = normalizeTelemetryUrl(rawUrl);
  const token = String(env.HQ_TELEMETRY_SERVICE_TOKEN || "").trim();
  if (!url || isPlaceholder(token)) return undefined;

  const stage = String(env.SST_STAGE || env.HQ_STAGE || env.STAGE || "prod").trim() || "prod";
  const parsedTimeout = Number(env.HQ_ERROR_TELEMETRY_TIMEOUT_MS);
  const timeoutMs = Number.isFinite(parsedTimeout)
    ? Math.max(MIN_TIMEOUT_MS, Math.min(MAX_TIMEOUT_MS, Math.floor(parsedTimeout)))
    : DEFAULT_TIMEOUT_MS;

  const rawSha = String(
    env.GIT_SHA || env.COMMIT_SHA || env.HQ_CORE_SHA || env.SENTRY_RELEASE || "",
  ).trim();
  const shaMatch = /(?:@|^)([0-9a-f]{7,40})$/i.exec(rawSha);
  const releaseSha = shaMatch && shaMatch[1] ? shaMatch[1].toLowerCase() : undefined;
  const releaseVersion = String(env.HQ_CORE_VERSION || env.RELEASE_VERSION || "").trim() || undefined;

  return {
    url,
    token,
    timeoutMs,
    stage,
    ...(releaseSha ? { releaseSha } : {}),
    ...(releaseVersion ? { releaseVersion } : {}),
  };
}

export function scrubSensitiveText(input, maxLen = MAX_MESSAGE_CHARS) {
  let out = String(input || "")
    .replace(/\b(Authorization\s*[:=]\s*Bearer)\s+[A-Za-z0-9._~+/=-]+/gi, "$1 [REDACTED]")
    .replace(/\bBearer\s+[A-Za-z0-9._~+/=-]{8,}\b/gi, "Bearer [REDACTED]")
    .replace(/\b(?:x-hq-telemetry(?:-service)?-token|x-api-key)\s*[:=]\s*[^\s,;]+/gi, "[REDACTED_HEADER]")
    .replace(/\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}(?:\.[A-Za-z0-9_-]{4,})?\b/g, "[REDACTED_JWT]")
    .replace(/\b(?:hqk|ghp|gho|ghs|ghu|xoxb|xoxp|xoxa|xoxr|sk|pk|rk)_[A-Za-z0-9_-]{8,}\b/g, "[REDACTED_TOKEN]")
    .replace(/\bgithub_pat_[A-Za-z0-9_]{12,}\b/g, "[REDACTED_TOKEN]")
    .replace(/\bsk-(?:ant-|proj-)?[A-Za-z0-9_-]{16,}\b/g, "[REDACTED_KEY]")
    .replace(/\bAKIA[0-9A-Z]{16}\b/g, "[REDACTED_AWS_KEY]")
    .replace(/([?&](?:token|sig|signature|x-amz-signature|x-amz-security-token|x-amz-credential|code|secret|password|key)=)[^&\s]+/gi, "$1[REDACTED]")
    .replace(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g, "[REDACTED_EMAIL]")
    .replace(/-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----/g, "[REDACTED_PRIVATE_KEY]")
    .replace(/\/(?:Users|home)\/[^/\s:]+/g, "~");

  if (out.length > maxLen) {
    out = `${out.slice(0, Math.max(0, maxLen - 3))}...`;
  }
  return out;
}

export function parseStackFrames(stack) {
  if (!stack) return [];
  const frames = [];
  for (const rawLine of String(stack).split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line.startsWith("at ")) continue;
    const body = line.slice(3).trim();
    const withFn = /^(.*?)\s+\((.+?):(\d+):(\d+)\)$/.exec(body);
    const bare = /^(.+?):(\d+):(\d+)$/.exec(body);
    const match = withFn || bare;
    if (!match) continue;
    const fn = withFn ? match[1]?.trim() : undefined;
    const filenameRaw = withFn ? match[2] : match[1];
    const lineno = Number(withFn ? match[3] : match[2]);
    const colno = Number(withFn ? match[4] : match[3]);
    if (!filenameRaw) continue;
    const filename = scrubSensitiveText(filenameRaw.replace(/^file:\/\//, ""), 300);
    frames.push({
      filename,
      ...(fn ? { function: scrubSensitiveText(fn, 160) } : {}),
      ...(Number.isInteger(lineno) && lineno > 0 ? { lineno } : {}),
      ...(Number.isInteger(colno) && colno > 0 ? { colno } : {}),
      in_app: !filename.includes("node_modules"),
    });
    if (frames.length >= MAX_STACK_FRAMES) break;
  }
  return frames;
}

function isSelfLoop(err, message, url) {
  if (message.includes(TARGET_PATH) || message.includes(url)) return true;
  if (err && typeof err === "object" && err.__hqTelemetryInternal) return true;
  return false;
}

function sanitizeTags(raw) {
  if (!raw || typeof raw !== "object") return undefined;
  const clean = {};
  let count = 0;
  for (const [key, value] of Object.entries(raw)) {
    const cleanKey = String(key).trim().slice(0, 64);
    if (!cleanKey || typeof value !== "string") continue;
    clean[cleanKey] = scrubSensitiveText(value, 200);
    count += 1;
    if (count >= MAX_TAGS) break;
  }
  return count > 0 ? clean : undefined;
}

export function buildErrorPayload(err, opts = {}, config) {
  const resolved = config || resolveTelemetryConfig(opts.env);
  if (!resolved) return undefined;
  const errorObj = err instanceof Error ? err : new Error(typeof err === "string" ? err : String(err));
  const rawMessage = errorObj.message || (typeof err === "string" ? err : "Unknown error");
  if (isSelfLoop(err, rawMessage, resolved.url)) return undefined;

  const frames = parseStackFrames(errorObj.stack);
  const now = typeof opts.now === "function" ? opts.now : () => new Date();
  const errorType = scrubSensitiveText(errorObj.name || "Error", 120) || "Error";
  const message = scrubSensitiveText(rawMessage, MAX_MESSAGE_CHARS) || errorType;
  const tags = sanitizeTags(opts.tags);
  const sha = opts.releaseSha || resolved.releaseSha;
  const ver = opts.releaseVersion || resolved.releaseVersion;

  return {
    event_id: randomUUID(),
    event_ts: now().toISOString().replace("T", " ").replace(/\.\d{3}Z$/, ".000"),
    service: opts.service || DEFAULT_SERVICE_NAME,
    stage: resolved.stage,
    ...(sha ? { release_sha: sha } : {}),
    ...(ver ? { release_version: ver } : {}),
    level: opts.level || "error",
    error_type: errorType,
    message,
    ...(frames.length > 0 ? { frames } : {}),
    symbolicated: false,
    ...(opts.routeOrCmd ? { route_or_cmd: scrubSensitiveText(opts.routeOrCmd, 160) } : {}),
    ...(tags ? { tags } : {}),
  };
}

export async function reportErrorEvent(err, opts = {}) {
  if (reportingInFlight) return false;
  reportingInFlight = true;
  try {
    const config = resolveTelemetryConfig(opts.env);
    if (!config) return false;
    const payload = buildErrorPayload(err, opts, config);
    if (!payload) return false;

    const fetcher = opts.fetchImpl || fetch;
    const res = await fetcher(config.url, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        // The header the error ingest reads; a request without it is refused.
        "x-hq-telemetry-service-token": config.token,
      },
      body: JSON.stringify(payload),
      signal: AbortSignal.timeout(config.timeoutMs),
    });
    return Boolean(res && res.ok);
  } catch {
    return false;
  } finally {
    reportingInFlight = false;
  }
}

async function runCli() {
  const args = process.argv.slice(2);
  let routeOrCmd = "core-script";
  let level = "error";
  let errorType = "ScriptError";
  const messageParts = [];

  for (let i = 0; i < args.length; i += 1) {
    const arg = args[i];
    if (arg === "--route" && args[i + 1]) {
      routeOrCmd = args[++i];
    } else if (arg === "--level" && args[i + 1]) {
      level = args[++i];
    } else if (arg === "--type" && args[i + 1]) {
      errorType = args[++i];
    } else {
      messageParts.push(arg);
    }
  }

  const err = new Error(messageParts.join(" ").trim() || "core script failure");
  err.name = errorType;
  await reportErrorEvent(err, { routeOrCmd, level });
}

if (import.meta.url === `file://${process.argv[1]}`) {
  await runCli();
}
