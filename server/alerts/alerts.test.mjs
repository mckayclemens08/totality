import assert from "node:assert/strict";
import test from "node:test";
import { buildSecurityAlert, dispatchSecurityAlert, shouldSendAlert } from "./alerts.mjs";

test("B8 destination is switched off by default and sends nothing", async () => {
  assert.equal(shouldSendAlert({}), false);
  let pushed = false;
  let emailed = false;
  const out = await dispatchSecurityAlert(
    { kind: "server_down", service: "matrix-guard", summary: "Health check failed 3 times" },
    { env: {}, sendPush: async () => { pushed = true; }, sendEmail: async () => { emailed = true; } },
  );
  assert.equal(out.sent, false);
  assert.equal(out.reason, "destination_disabled");
  assert.equal(pushed, false);
  assert.equal(emailed, false);
});

test("B8 sends push and email only when explicitly enabled", async () => {
  let pushed = false;
  let emailed = false;
  const out = await dispatchSecurityAlert(
    { kind: "attack_sign", service: "auth", summary: "Repeated invalid credentials" },
    {
      env: { ALERT_DESTINATION_ENABLED: "true" },
      sendPush: async () => { pushed = true; },
      sendEmail: async () => { emailed = true; },
    },
  );
  assert.equal(out.sent, true);
  assert.equal(pushed, true);
  assert.equal(emailed, true);
});

test("B8 rejects unknown alert kinds", () => {
  assert.throws(() => buildSecurityAlert({ kind: "other", service: "api", summary: "test" }));
});

test("B8 still sends email when push rejects", async () => {
  let emailed = false;
  const out = await dispatchSecurityAlert(
    { kind: "server_down", service: "mail", summary: "Timeout" },
    {
      env: { ALERT_DESTINATION_ENABLED: "true" },
      sendPush: async () => { throw new Error("apns unavailable"); },
      sendEmail: async () => { emailed = true; },
    },
  );
  assert.equal(out.sent, true);
  assert.equal(out.results.push, false);
  assert.equal(out.results.email, true);
  assert.equal(emailed, true);
});
