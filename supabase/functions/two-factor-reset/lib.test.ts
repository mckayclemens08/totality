import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { type Deps, handle, signedMessage } from "./lib.ts";
import { passedSecondStep } from "../_shared/second-step.ts";

const USER = "0f0e0d0c-0b0a-4908-8706-050403020100", SESSION = "1f0e0d0c-0b0a-4908-8706-050403020100";
const token = (claims: unknown) => `Bearer h.${Buffer.from(JSON.stringify(claims)).toString("base64url")}.s`;
const hex = (b: ArrayBuffer) => Buffer.from(b).toString("hex");
const pair = await crypto.subtle.generateKey("Ed25519", true, ["sign", "verify"]) as CryptoKeyPair;
const key = hex(await crypto.subtle.exportKey("raw", pair.publicKey));

/** Keeps challenges and authenticators as the database does: one challenge a session, gone once it's taken. */
function server(state = "ready") {
  const log: string[] = [];
  const open = new Map<string, string>();
  const factors = new Set(["f1", "f2"]);
  const deps: Deps = {
    ready: async () => true,
    user: async (a) => a.endsWith(".s") ? { id: USER, factors: [{ id: "f1", status: "verified" }, { id: "f2", status: "unverified" }] } : null,
    begin: async (_user, session) => {
      if (state !== "ready") return { state };
      const challenge = hex(crypto.getRandomValues(new Uint8Array(32)).buffer);
      open.set(session, challenge);
      return { state, challenge };
    },
    take: async (_user, session) => {
      const challenge = open.get(session);
      open.delete(session);
      return challenge ? { challenge, key } : null;
    },
    endOthers: async (user, session) => { log.push(`end others ${user === USER} ${session === SESSION}`); return [...factors]; },
    removeFactor: async (_user, factor) => { log.push(`remove ${factor}`); factors.delete(factor); },
    finish: async () => factors.size === 0,
  };
  const ask = (body: unknown, authorization = token({ aal: "aal1", session_id: SESSION })) =>
    handle(new Request("https://example.test", { method: "POST", headers: { Authorization: authorization }, body: JSON.stringify(body) }), deps);
  return { deps, log, ask, factors };
}
const sign = async (challenge: string, user = USER, by = pair.privateKey) => hex(await crypto.subtle.sign("Ed25519", by, signedMessage(user, challenge)));
const challengeFrom = async (r: Response) => (await r.json() as { challenge: string }).challenge;

test("a password and the recovery key's signature end other sessions, then remove the authenticator", async () => {
  const s = server();
  const challenge = await challengeFrom(await s.ask({ step: "begin" }));
  const signature = await sign(challenge);
  assert.equal((await s.ask({ step: "finish", signature })).status, 204);
  assert.deepEqual(s.log, ["end others true true", "remove f1", "remove f2"]);
  assert.equal((await s.ask({ step: "finish", signature })).status, 410, "the same answer never works twice");
});

test("a stolen password alone changes nothing", async () => {
  const s = server();
  const stranger = await crypto.subtle.generateKey("Ed25519", true, ["sign", "verify"]) as CryptoKeyPair;
  for (const wrong of [
    async (c: string) => await sign(c, USER, stranger.privateKey),
    async (c: string) => await sign(c, SESSION),
    async () => await sign("00".repeat(32)),
    async () => "00".repeat(64),
  ]) {
    const challenge = await challengeFrom(await s.ask({ step: "begin" }));
    assert.equal((await s.ask({ step: "finish", signature: await wrong(challenge) })).status, 403);
    assert.equal((await s.ask({ step: "finish", signature: await sign(challenge) })).status, 410, "a wrong answer uses the challenge up");
  }
  assert.deepEqual(s.log, []);
});

test("someone else with the password can't use up or replace the owner's challenge", async () => {
  const s = server();
  const thief = token({ aal: "aal1", session_id: "2f0e0d0c-0b0a-4908-8706-050403020100" });
  const challenge = await challengeFrom(await s.ask({ step: "begin" }));
  for (let i = 0; i < 9; i++) {
    await s.ask({ step: "begin" }, thief);
    assert.equal((await s.ask({ step: "finish", signature: "00".repeat(64) }, thief)).status, 403);
  }
  assert.equal((await s.ask({ step: "finish", signature: await sign(challenge) })).status, 204);
});

test("it only reports success when no authenticator is left", async () => {
  const s = server();
  // An admin address that answers but removes nothing.
  s.deps.removeFactor = async () => {};
  const challenge = await challengeFrom(await s.ask({ step: "begin" }));
  assert.equal((await s.ask({ step: "finish", signature: await sign(challenge) })).status, 502);

  // One added since the caller was looked up is removed too.
  const later = server();
  later.factors.add("f3");
  const next = await challengeFrom(await later.ask({ step: "begin" }));
  assert.equal((await later.ask({ step: "finish", signature: await sign(next) })).status, 204);
  assert.ok(later.log.includes("remove f3"));
});

test("the challenge belongs to the session that asked", async () => {
  const s = server();
  const challenge = await challengeFrom(await s.ask({ step: "begin" }));
  const other = token({ aal: "aal1", session_id: "2f0e0d0c-0b0a-4908-8706-050403020100" });
  assert.equal((await s.ask({ step: "finish", signature: await sign(challenge) }, other)).status, 410);
  assert.deepEqual(s.log, []);
});

test("signed out, no session, nonsense, and the states the database reports", async () => {
  const s = server();
  assert.equal((await s.ask({ step: "begin" }, "")).status, 401);
  assert.equal((await s.ask({ step: "begin" }, "Bearer nope")).status, 401);
  assert.equal((await s.ask({ step: "begin" }, token({ aal: "aal1" }))).status, 401);
  for (const bad of [null, {}, { step: "remove" }, { step: "finish" }, { step: "finish", signature: "xyz" }]) assert.equal((await s.ask(bad)).status, 400);
  assert.equal((await s.ask({ step: "x".repeat(2_000) })).status, 413);
  assert.equal((await server("limited").ask({ step: "begin" })).status, 429);
  for (const state of ["off", "no_key"]) {
    const r = await server(state).ask({ step: "begin" });
    assert.equal(r.status, 409);
    assert.deepEqual(await r.json(), { error: state });
  }
});

test("if other sessions can't be ended, the authenticator stays", async () => {
  const s = server();
  s.deps.endOthers = async () => { throw new Error(); };
  const challenge = await challengeFrom(await s.ask({ step: "begin" }));
  assert.equal((await s.ask({ step: "finish", signature: await sign(challenge) })).status, 502);
  assert.deepEqual(s.log, []);
});

test("says whether it's set up, for the app to ask before turning two-factor on", async () => {
  const s = server();
  const ask = (deps: Deps, authorization = token({ session_id: SESSION })) =>
    handle(new Request("https://example.test", { headers: { Authorization: authorization } }), deps).then((r) => r.status);
  assert.equal(await ask(s.deps), 204);
  assert.equal(await ask(s.deps, "Bearer nope"), 401);
  assert.equal(await ask({ ...s.deps, ready: async () => false }), 503);
  assert.equal(await ask({ ...s.deps, ready: async () => { throw new Error(); } }), 503);
  const index = readFileSync(new URL("index.ts", import.meta.url), "utf8");
  for (const part of ["rpc/two_factor_ready", "admin/users/", "matrix-login", "group-invites", "SECOND_STEP_HEADER"]) assert.ok(index.includes(part), part);
  for (const name of ["matrix-login", "group-invites"]) {
    assert.match(readFileSync(new URL(`../${name}/index.ts`, import.meta.url), "utf8"), /SECOND_STEP_HEADER\]?(: |, )"1"/, name);
  }
});

test("a password-only session doesn't pass the second step, and both sign-in functions ask", () => {
  const on = { id: USER, factors: [{ id: "f1", status: "verified" }] };
  assert.equal(passedSecondStep({ id: USER }, token({ aal: "aal1" })), true);
  assert.equal(passedSecondStep({ id: USER, factors: [{ id: "f2", status: "unverified" }] }, token({ aal: "aal1" })), true);
  assert.equal(passedSecondStep(on, token({ aal: "aal2" })), true);
  for (const bad of [token({ aal: "aal1" }), token({}), token(null), "Bearer nope", ""]) assert.equal(passedSecondStep(on, bad), false);
  for (const name of ["matrix-login", "group-invites"]) {
    assert.match(readFileSync(new URL(`../${name}/index.ts`, import.meta.url), "utf8"), /passedSecondStep\((account|body), \w+\)/, name);
  }
});

test("nothing here logs", () => {
  for (const file of ["lib.ts", "index.ts"]) assert.doesNotMatch(readFileSync(new URL(file, import.meta.url), "utf8"), /console\./);
});
