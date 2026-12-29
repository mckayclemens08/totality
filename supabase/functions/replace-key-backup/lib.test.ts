import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { backupDigest, type BackupPayload, type Caller, type Deps, handle, signedMessage } from "./lib.ts";

const OWNER = "0f0e0d0c-0b0a-4908-8706-050403020100";
const OTHER = "11111111-2222-3333-4444-555555555555";
const OLD_ID = "a".repeat(32);
const NEW_ID = "b".repeat(32);
const NEW_RESET = "c".repeat(64);
const NEW_TF = "d".repeat(64);

const hex = (b: ArrayBuffer) => Buffer.from(b).toString("hex");
const oldPair = await crypto.subtle.generateKey("Ed25519", true, ["sign", "verify"]) as CryptoKeyPair;
const strangerPair = await crypto.subtle.generateKey("Ed25519", true, ["sign", "verify"]) as CryptoKeyPair;
const oldResetKey = hex(await crypto.subtle.exportKey("raw", oldPair.publicKey));

const backup = (keyID = NEW_ID, ciphertext = "Y2lwaGVy"): BackupPayload => ({
  keyID,
  check: { iv: "aXY=", ciphertext: "", mac: "bWFj" },
  secret: { iv: "aXYy", ciphertext, mac: "bWFjMg==" },
});

function server(caller: Partial<Caller> = {}, overrides: Partial<Deps> = {}) {
  const used = new Set<string>();
  const clock = { now: 1_800_000_000_000 };
  let currentKeyID = OLD_ID;
  let currentReset = oldResetKey;
  const log: string[] = [];

  const deps: Deps = {
    secret: "test secret",
    now: () => clock.now,
    lookup: async (owner) => owner === OWNER && currentReset ? { key_id: currentKeyID, reset_key: currentReset } : null,
    replace: async (args) => {
      if (args.owner !== OWNER || args.expectedResetKey !== currentReset) return "refused";
      if (args.expectedKeyID !== currentKeyID) return "conflict";
      if (used.has(args.challengeHash)) return "replayed";
      used.add(args.challengeHash);
      currentKeyID = args.keyID;
      currentReset = args.resetKey;
      log.push("replaced");
      return "replaced";
    },
    ...overrides,
  };
  const who: Caller = { owner: OWNER, hasTwoFactor: false, hasFreshTotp: false, ...caller };
  const ask = (body: unknown, asCaller = who) =>
    handle(new Request("https://example.test", { method: "POST", body: JSON.stringify(body) }), asCaller, deps);
  const begin = async (oldKeyID = OLD_ID, asCaller = who) =>
    (await (await ask({ step: "begin", oldKeyID }, asCaller)).json() as { challenge: string }).challenge;
  const sign = async (
    challenge: string,
    opts: { owner?: string; oldKeyID?: string; payload?: BackupPayload; resetKey?: string; tfKey?: string | null; by?: CryptoKey } = {},
  ) => {
    const payload = opts.payload ?? backup();
    const msg = await signedMessage(
      opts.owner ?? OWNER,
      challenge,
      opts.oldKeyID ?? OLD_ID,
      payload.keyID,
      await backupDigest(payload),
      opts.resetKey ?? NEW_RESET,
      opts.tfKey === undefined ? NEW_TF : opts.tfKey,
    );
    return hex(await crypto.subtle.sign("Ed25519", opts.by ?? oldPair.privateKey, msg));
  };
  const finish = async (challenge: string, over: Record<string, unknown> = {}, by = oldPair.privateKey) => {
    const payload = (over.backup as BackupPayload | undefined) ?? backup();
    const signature = (over.signature as string | undefined) ?? await sign(challenge, { payload, by });
    return ask({
      step: "finish",
      oldKeyID: OLD_ID,
      challenge,
      backup: payload,
      newResetKey: NEW_RESET,
      newTwoFactorResetKey: NEW_TF,
      signature,
      ...over,
    });
  };
  return { log, clock, ask, begin, sign, finish, setKeyID: (id: string) => { currentKeyID = id; } };
}

test("session alone without signature is refused", async () => {
  const s = server();
  const challenge = await s.begin();
  const res = await s.ask({ step: "finish", oldKeyID: OLD_ID, challenge, backup: backup(), newResetKey: NEW_RESET });
  assert.equal(res.status, 400);
  assert.deepEqual(s.log, []);
});

test("wrong key signature is refused", async () => {
  const s = server();
  const challenge = await s.begin();
  const res = await s.finish(challenge, {}, strangerPair.privateKey);
  assert.equal(res.status, 403);
  assert.deepEqual(s.log, []);
});

test("valid signature replaces once, and replaying the challenge is refused", async () => {
  const s = server();
  const challenge = await s.begin();
  const sig = await s.sign(challenge);
  assert.equal((await s.finish(challenge, { signature: sig })).status, 200);
  assert.deepEqual(s.log, ["replaced"]);
  // Even if the backup key ID reverted, the challenge hash is permanently spent.
  s.setKeyID(OLD_ID);
  assert.equal((await s.finish(challenge, { signature: sig })).status, 403);
  assert.deepEqual(s.log, ["replaced"]);
});

test("signature for another account is refused", async () => {
  const s = server();
  const challenge = await s.begin(OLD_ID, { owner: OTHER, hasTwoFactor: false, hasFreshTotp: false });
  const sig = await s.sign(challenge, { owner: OTHER });
  assert.equal((await s.finish(challenge, { signature: sig })).status, 410);
  assert.deepEqual(s.log, []);
});

test("signature for another backup or altered reset key is refused", async () => {
  const s = server();
  const c1 = await s.begin();
  const sig = await s.sign(c1, { payload: backup(NEW_ID, "ZGlmZmVyZW50") });
  assert.equal((await s.finish(c1, { signature: sig })).status, 403);
  const c2 = await s.begin();
  const sig2 = await s.sign(c2, { resetKey: "e".repeat(64) });
  assert.equal((await s.finish(c2, { signature: sig2 })).status, 403);
  assert.deepEqual(s.log, []);
});

test("expired challenge is rejected", async () => {
  const s = server();
  const challenge = await s.begin();
  s.clock.now += 5 * 60_000 + 1;
  assert.equal((await s.finish(challenge)).status, 410);
  assert.deepEqual(s.log, []);
});

test("two-factor requires a fresh TOTP code", async () => {
  const s = server({ hasTwoFactor: true, hasFreshTotp: false });
  const c1 = await s.begin();
  const r1 = await s.finish(c1);
  assert.equal(r1.status, 403);
  assert.deepEqual(await r1.json(), { error: "fresh_code_needed" });
  assert.deepEqual(s.log, []);

  const ok = server({ hasTwoFactor: true, hasFreshTotp: true });
  const c2 = await ok.begin();
  assert.equal((await ok.finish(c2)).status, 200);
  assert.deepEqual(ok.log, ["replaced"]);
});

test("concurrent key ID conflict returns 409 and changes nothing", async () => {
  const s = server();
  const challenge = await s.begin();
  s.setKeyID("f".repeat(32));
  assert.equal((await s.finish(challenge)).status, 409);
  assert.deepEqual(s.log, []);
});

test("it logs nothing", () => {
  for (const file of ["lib.ts", "index.ts"]) {
    assert.doesNotMatch(readFileSync(new URL(file, import.meta.url), "utf8"), /console\./);
  }
});
