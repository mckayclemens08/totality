import assert from "node:assert/strict";
import test from "node:test";
import { build } from "esbuild";

await build({
  entryPoints: ["src/bot-protection.ts"],
  bundle: true,
  format: "esm",
  outfile: "dist-test/bot-protection.mjs",
  platform: "node",
  logLevel: "silent",
});
const { attachTurnstileHeader, isBotProtectionEnabled, isRateLimitedStatus, rateLimitMessage } =
  await import("../dist-test/bot-protection.mjs");

test("B11 bot protection stays inactive until Cloudflare site key is configured", () => {
  delete globalThis.__TOTALITY_TURNSTILE_SITE_KEY__;
  assert.equal(isBotProtectionEnabled(), false);
  assert.deepEqual(attachTurnstileHeader({ "Content-Type": "application/json" }, "tok-ignored"), { "Content-Type": "application/json" });
});

test("B11 attaches Turnstile header and recognizes 429 rate limits", () => {
  globalThis.__TOTALITY_TURNSTILE_SITE_KEY__ = "0x4AAAAAAAexample";
  assert.equal(isBotProtectionEnabled(), true);
  assert.deepEqual(
    attachTurnstileHeader({ Accept: "application/json" }, "tok-123"),
    { Accept: "application/json", "CF-Turnstile-Response": "tok-123" },
  );
  assert.equal(isRateLimitedStatus(429), true);
  assert.equal(isRateLimitedStatus(200), false);
  assert.ok(rateLimitMessage("public_form").includes("Wait a moment"));
  delete globalThis.__TOTALITY_TURNSTILE_SITE_KEY__;
});
