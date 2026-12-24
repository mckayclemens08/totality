import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { build } from "esbuild";

const { outputFiles } = await build({
  entryPoints: ["src/net.ts"], bundle: true, format: "esm", write: false,
  define: { __SUPABASE_URL__: '"https://abc.supabase.co"', __SUPABASE_KEY__: '"key"', __BLOB_URL__: '"https://blobs.example/"', __MAIL_URL__: '"https://mail.example/"' },
});
const net = await import("data:text/javascript;base64," + Buffer.from(outputFiles[0].contents).toString("base64"));

// Acts like the account server: a right password answers at once with the account's authenticators, and only a
// right code on a challenge that hasn't been used gives a session that passed the second step.
function server({ factors = [{ id: "first", status: "verified" }], good = { first: "492017" }, refuse = {} } = {}) {
  const asked = [];
  const challenges = new Map();
  const user = { id: "0F0E0D0C-0B0A-4908-8706-050403020100", email: "mckayclemens", factors };
  const answer = (status, body) => new Response(JSON.stringify(body), { status });
  globalThis.fetch = async (url, init) => {
    const path = String(url).replace(/^https?:\/\/[^/]+/, ""), body = JSON.parse(init.body ?? "{}");
    asked.push({ path, body, token: init.headers.authorization });
    if (refuse[path]) return answer(...refuse[path]);
    if (path.startsWith("/auth/v1/token")) return answer(200, { access_token: "half", refresh_token: "half-refresh", expires_in: 3600, user });
    const [, factor, step] = /^\/auth\/v1\/factors\/([^/]+)\/(challenge|verify)$/.exec(path) ?? assert.fail(path);
    if (step === "challenge") { const id = `c${challenges.size}`; challenges.set(id, factor); return answer(200, { id }); }
    if (challenges.get(body.challenge_id) !== factor) return answer(422, { error_code: "mfa_challenge_expired" });
    if (body.code !== good[factor]) return answer(422, { error_code: "mfa_verification_failed" });
    challenges.delete(body.challenge_id);
    return answer(200, { access_token: "whole", refresh_token: "whole-refresh", expires_in: 3600, user });
  };
  return asked;
}
const kind = (k) => (e) => e.kind === k;

test("without two-factor, the password signs in as before", async () => {
  for (const factors of [undefined, [], [{ id: "x", status: "unverified" }]]) {
    server({ factors: factors ?? null });
    const got = await net.signIn("mckayclemens", "correct horse battery");
    assert.equal(got.accessToken, "half");
    assert.ok(!("waiting" in got));
  }
});

test("with two-factor on, the password alone isn't a session, and a code makes one", async () => {
  const asked = server();
  const half = await net.signIn("mckayclemens", "correct horse battery");
  assert.equal(half.accessToken, undefined);
  assert.deepEqual(half.factors, ["first"]);
  await assert.rejects(net.verifyCode(half, "111111"), kind("wrongCode"));
  const session = await net.verifyCode(half, "492017");
  assert.equal(session.accessToken, "whole");
  assert.equal(session.refreshToken, "whole-refresh");
  assert.ok(asked.slice(1).every((a) => a.token === "Bearer half"));
  assert.equal(asked.filter((a) => JSON.stringify(a).includes("correct horse battery")).length, 1);
  assert.equal(asked.filter((a) => a.body.code === "492017").length, 1);
});

test("while there are two authenticators, either one's code works", async () => {
  server({ factors: [{ id: "first", status: "verified" }, { id: "second", status: "verified" }], good: { first: "111222", second: "492017" } });
  const half = await net.signIn("mckayclemens", "correct horse battery");
  assert.equal((await net.verifyCode(half, "492017")).accessToken, "whole");
  await assert.rejects(net.verifyCode(half, "000000"), kind("wrongCode"));
});

test("each refusal is told apart", async () => {
  const at = "/auth/v1/factors/first/verify";
  for (const [answer, expected] of [
    [[422, { error_code: "mfa_challenge_expired" }], "codeExpired"], [[422, { error_code: "mfa_ip_address_mismatch" }], "codeExpired"],
    [[429, {}], "rateLimited"], [[403, { error_code: "session_not_found" }], "wrongPassword"], [[401, {}], "wrongPassword"], [[500, {}], "failed"],
  ]) {
    server({ refuse: { [at]: answer } });
    await assert.rejects(net.verifyCode(await net.signIn("mckayclemens", "correct horse battery"), "492017"), kind(expected));
  }
  const half = await (server(), net.signIn("mckayclemens", "correct horse battery"));
  globalThis.fetch = async () => { throw new TypeError("offline"); };
  await assert.rejects(net.verifyCode(half, "492017"), kind("offline"));
});

test("the page keeps no session until the code is right, and never asks for the recovery key", () => {
  const main = readFileSync("src/main.ts", "utf8");
  assert.match(main, /if \("waiting" in signed\) \{ show\(codeScreen\(signed\)\); return; \}\s*session = signed;/);
  const screen = main.slice(main.indexOf("function codeScreen"), main.indexOf("function modeChoice"));
  assert.equal(screen.match(/session = /g).length, 1);
  assert.match(screen, /await net\.verifyCode\(half, typed\);\s*code\.value = "";\s*session = passed;/);
  assert.doesNotMatch(screen, /vault\.|localStorage|sessionStorage/);
  assert.equal(screen.match(/h\("input"/g).length, 1);
});
