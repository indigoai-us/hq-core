import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { resolve } from "node:path";
import {
  buildErrorPayload,
  reportErrorEvent,
  resolveTelemetryConfig,
  scrubSensitiveText,
} from "../lib/error-telemetry.mjs";

const SAMPLE_BEARER = ["Authori", "zation: ", "Bearer ", "example_bearer_token_123"].join("");
const SAMPLE_GH_TOKEN = ["ghp", "example0123456789abcdefghij"].join("_");
const SAMPLE_AWS_KEY = ["AKIA", "EXAMPLEKEY000001"].join("");
const SAMPLE_JWT = [
  "eyJhbGciOiJIUzI1NiJ9",
  "eyJzdWIiOiJ1MSJ9",
  "c2lnbmF0dXJlMTIzNA",
].join(".");

test("resolveTelemetryConfig returns undefined when unconfigured, disabled, or placeholder", () => {
  assert.equal(resolveTelemetryConfig({}), undefined);
  assert.equal(
    resolveTelemetryConfig({
      HQ_ERROR_TELEMETRY_URL: "https://telemetry.example.com",
      HQ_TELEMETRY_SERVICE_TOKEN: "placeholder-token",
    }),
    undefined,
  );
  assert.equal(
    resolveTelemetryConfig({
      HQ_ERROR_TELEMETRY_URL: "https://telemetry.example.com",
      HQ_TELEMETRY_SERVICE_TOKEN: "tok_live",
      HQ_ERROR_TELEMETRY_DISABLED: "1",
    }),
    undefined,
  );
});

test("scrubSensitiveText redacts tokens, JWTs, AWS keys, emails, home paths, and query params", () => {
  const dirty = [
    SAMPLE_BEARER,
    SAMPLE_GH_TOKEN,
    SAMPLE_AWS_KEY,
    SAMPLE_JWT,
    "mailto:user@example.org",
    "/Users/alice/hq/core/scripts/setup.sh:44",
    "https://example.com/item?token=secret99&sig=deadbeef",
  ].join(" | ");

  const clean = scrubSensitiveText(dirty);
  assert.equal(clean.includes("example_bearer_token_123"), false);
  assert.equal(clean.includes("example0123456789"), false);
  assert.equal(clean.includes(SAMPLE_AWS_KEY), false);
  assert.equal(clean.includes("eyJhbGciOiJIUzI1NiJ9"), false);
  assert.equal(clean.includes("user@example.org"), false);
  assert.equal(clean.includes("/Users/alice/"), false);
  assert.equal(clean.includes("secret99"), false);
  assert.equal(clean.includes("deadbeef"), false);
  assert.ok(clean.includes("~"));
});

test("scrubSensitiveText redacts the telemetry token under both header names", () => {
  const value = ["tok", "core", "abc123"].join("_");
  for (const header of ["x-hq-telemetry-service-token", "x-hq-telemetry-token"]) {
    for (const separator of [": ", "="]) {
      assert.equal(
        scrubSensitiveText(`request failed ${header}${separator}${value} retrying`),
        "request failed [REDACTED_HEADER] retrying",
      );
    }
  }
});

test("reportErrorEvent posts scrubbed ClickHouse payload and fails open", async () => {
  const calls = [];
  const ok = await reportErrorEvent(new Error(`hook crashed for /Users/bob/hq with ${SAMPLE_GH_TOKEN}`), {
    routeOrCmd: "hook:pre-tool",
    env: {
      HQ_ERROR_TELEMETRY_URL: "https://telemetry.example.com",
      HQ_TELEMETRY_SERVICE_TOKEN: "tok_core_1",
      HQ_CORE_SHA: "0123456789abcdef0123456789abcdef01234567",
      HQ_CORE_VERSION: "2.1.0",
    },
    fetchImpl: async (url, init) => {
      calls.push({ url, init });
      return new Response("{}", { status: 202 });
    },
  });

  assert.equal(ok, true);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].url, "https://telemetry.example.com/v1/telemetry/errors");
  assert.equal(calls[0].init.headers["x-hq-telemetry-service-token"], "tok_core_1");
  assert.equal(Object.hasOwn(calls[0].init.headers, "x-hq-telemetry-token"), false);
  const body = JSON.parse(String(calls[0].init.body));
  assert.equal(body.service, "hq-core");
  assert.equal(body.release_sha, "0123456789abcdef0123456789abcdef01234567");
  assert.equal(body.symbolicated, false);
  assert.equal(body.message.includes("/Users/bob/"), false);
  assert.equal(body.message.includes("example0123456789"), false);

  const failed = await reportErrorEvent(new Error("offline"), {
    env: {
      HQ_ERROR_TELEMETRY_URL: "https://telemetry.example.com",
      HQ_TELEMETRY_SERVICE_TOKEN: "tok_core_1",
    },
    fetchImpl: async () => {
      throw new Error("ECONNREFUSED");
    },
  });
  assert.equal(failed, false);
});

test("buildErrorPayload suppresses self-telemetry loops", () => {
  const payload = buildErrorPayload(
    new Error("POST https://telemetry.example.com/v1/telemetry/errors failed"),
    {
      env: {
        HQ_ERROR_TELEMETRY_URL: "https://telemetry.example.com",
        HQ_TELEMETRY_SERVICE_TOKEN: "tok_core_1",
      },
    },
  );
  assert.equal(payload, undefined);
});

test("bash fail-open wrapper exits 0 when telemetry env is unset", () => {
  const shPath = resolve(import.meta.dirname, "../lib/error-telemetry.sh");
  execFileSync("bash", ["-c", `source "${shPath}" && hq_report_error "hook:test" "noop"`], {
    env: { PATH: process.env.PATH || "/usr/bin:/bin" },
  });
});
