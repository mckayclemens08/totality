import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { type Deps, handle, signedMessage } from "./lib.ts";

const USER = "0f0e0d0c-0b0a-4908-8706-050403020100", NAME = "maddie_h", NEW = "lake loop at dawn";
const hex = (b: ArrayBuffer) => Buffer.from(b).toString("hex");
const pair = await crypto.subtle.generateKey("Ed25519", true, ["sign", "verify"]) as CryptoKeyPair;
const key = hex(await crypto.subtle.exportKey("raw", pair.publicKey));

/** The key goes off file as the password changes, as the database's trigger does. */
function server(changes: Partial<Deps> = {}) {
  const log: string[] = [];
  let onFile: string | null = key;
  const used = new Set<string>();
  const clock = { now: 1_800_000_000_000 };
  const deps: Deps = {
    attempt: async () => true, secret: "test secret", now: () => clock.now,
    lookup: async (name) => name === NAME && onFile ? { user: USER, key: onFile } : null,
    claim: async (user, by, challenge) => {
      if (by !== onFile || used.has(challenge)) return false;
      used.add(challenge);
      log.push(`claim ${user === USER}`);
      return true;
    },
    refused: async () => { log.push("refused"); },
    setPassword: async (user, password) => { log.push(`password ${user === USER} ${password === NEW}`); onFile = null; return true; },
    ...changes,
  };
  const ask = (body: unknown) => handle(new Request("https://example.test", { method: "POST", body: JSON.stringify(body) }), deps);
  const begin = async (username = NAME) => (await (await ask({ step: "begin", username })).json() as { challenge: string }).challenge;
  const finish = async (challenge: string, over: Record<string, string> = {}, by = pair.privateKey) => ask({
    step: "finish", username: NAME, challenge, password: NEW,
    signature: hex(await crypto.subtle.sign("Ed25519", by, await signedMessage(NAME, challenge, NEW))), ...over,
  });
  return { log, clock, ask, begin, finish, putBack: () => { onFile = key; } };
}

test("the recovery key's signature sets the new password, once", async () => {
  const s = server();
  const challenge = await s.begin();
  assert.equal((await s.finish(challenge)).status, 204);
  assert.deepEqual(s.log, ["claim true", "password true true"]);
  assert.equal((await s.finish(challenge)).status, 403, "the same answer never works twice");
  s.putBack();
  assert.equal((await s.finish(challenge)).status, 403, "nor once the owner's iPhone has put the key back");
  assert.equal((await s.finish(await s.begin())).status, 204);
});

test("a wrong key, no key, and no such account all look the same, and change nothing", async () => {
  const s = server();
  const stranger = await crypto.subtle.generateKey("Ed25519", true, ["sign", "verify"]) as CryptoKeyPair;
  const answers = [await s.finish(await s.begin(), {}, stranger.privateKey), await s.finish(await s.begin("nobody_here"), { username: "nobody_here" })];
  const none = server({ lookup: async () => null });
  answers.push(await none.finish(await none.begin()));
  for (const answer of answers) {
    assert.equal(answer.status, 403);
    assert.equal(await answer.text(), "");
  }
  assert.deepEqual([...s.log, ...none.log], []);
});

test("starting says nothing about whether a username exists", async () => {
  const s = server({ lookup: async () => { throw new Error("looked up"); } });
  for (const username of [NAME, "nobody_here"]) assert.match(await s.begin(username), /^[0-9a-f]{108}$/);
});

test("a signature sets the password it was made for and no other", async () => {
  const s = server();
  assert.equal((await s.finish(await s.begin(), { password: "someone else's words" })).status, 403);
  assert.deepEqual(s.log, []);
});

test("a challenge is this function's own, for this username, for five minutes", async () => {
  const s = server();
  const good = await s.begin();
  s.clock.now += 5 * 60_000 + 1;
  assert.equal((await s.finish(good)).status, 410);
  assert.equal((await s.finish(await s.begin("nobody_here"))).status, 410);
  const later = await s.begin();
  assert.equal((await s.finish("f".repeat(12) + later.slice(12))).status, 410, "its end can't be moved");
  assert.equal((await s.finish("0".repeat(108))).status, 410);
  assert.deepEqual(s.log, []);
});

test("a password the account server wouldn't take is refused before the account is touched", async () => {
  const s = server();
  for (const password of ["short", "x".repeat(73), "é".repeat(37)]) assert.equal((await s.finish(await s.begin(), { password })).status, 422);
  assert.deepEqual(s.log, []);
  const weak = server({ setPassword: async () => false });
  assert.equal((await weak.finish(await weak.begin())).status, 422);
  assert.deepEqual(weak.log, ["claim true", "refused"]);
});

test("nothing changes the password if the challenge can't be taken first", async () => {
  const s = server({ claim: async () => { throw new Error("down"); } });
  assert.equal((await s.finish(await s.begin())).status, 502);
  assert.deepEqual(s.log, []);
});

test("bad requests are refused", async () => {
  const s = server();
  for (const body of [null, {}, { step: "begin" }, { step: "begin", username: "Maddie H" }, { step: "begin", username: ["a"] }, { step: "finish", username: NAME }]) {
    assert.equal((await s.ask(body)).status, 400);
  }
  assert.equal((await s.ask({ step: "begin", username: "x".repeat(3_000) })).status, 413);
  assert.equal((await handle(new Request("https://example.test"), {} as Deps)).status, 405);
});

test("it logs nothing", () => {
  for (const file of ["lib.ts", "index.ts"]) assert.doesNotMatch(readFileSync(new URL(file, import.meta.url), "utf8"), /console\./);
});

test("rejects declared and streamed oversize before charging attempts", async () => {
  let calls = 0;
  const deps = { attempt: async () => { calls++; return false; } } as Deps;
  for (const length of ["3000", "1"]) {
    const request = new Request("https://example.test", { method: "POST", headers: { "content-length": length },
      body: length === "1" ? "é".repeat(1025) : "{}" });
    assert.equal((await handle(request, deps)).status, 413);
    if (length === "3000") assert.equal(request.bodyUsed, false);
  }
  assert.equal(calls, 0);
});

test("only keyed hashes reach the counter and a refusal stops lookup", async () => {
  const attempts: string[][] = [];
  const s = server({ attempt: async (...args) => { attempts.push(args); return attempts.length <= 5; } });
  for (let i = 0; i < 5; i++) await s.begin();
  assert.equal((await s.ask({step:"begin",username:NAME})).status,429);
  assert.deepEqual(attempts[0], attempts[5]);
  for (const hash of attempts[0]) assert.match(hash, /^[a-f0-9]{64}$/);
  assert.notEqual(attempts[0][0], attempts[0][1]);
});

test("the sixth proof stops before lookup even when it reuses one challenge", async () => {
  let lookedUp = 0;
  const counts = new Map<string, number>();
  const s = server({
    attempt: async (account) => {
      const count = (counts.get(account) ?? 0) + 1;
      counts.set(account, count);
      return count <= 5;
    },
    lookup: async () => { lookedUp++; return null; },
  });
  const challenge = await s.begin();
  for (let i = 0; i < 5; i++) assert.equal((await s.finish(challenge)).status, 403);
  assert.equal((await s.finish(challenge)).status, 429);
  assert.equal(lookedUp, 5);
});
