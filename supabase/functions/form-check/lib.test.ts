import assert from "node:assert/strict";
import { test } from "node:test";
import { handle } from "./lib.ts";

const good = { success: true, hostname: "invite.usetotality.com", action: "form" };
const ask = (body: unknown, answer: Record<string, unknown> = good, secret: string | undefined = "secret") => {
  const passes: string[] = [];
  return handle(new Request("https://x.example/", { method: "POST", body: JSON.stringify(body) }), {
    secret, verify: () => Promise.resolve(answer), addPass: (pass) => { passes.push(pass); return Promise.resolve(true); },
  }).then(async (response) => ({ status: response.status, body: await response.json().catch(() => null), passes }));
};
const same = assert.deepEqual;

test("a good answer becomes a single-use pass", async () => {
  const { status, body, passes } = await ask({ token: "t" });
  same(status, 200);
  same(passes, [body.pass]);
  same(/^[0-9a-f]{64}$/.test(body.pass), true);
});

test("a failed check, another page or another purpose gets nothing", async () => {
  for (const wrong of [{ success: false }, { hostname: "elsewhere.example" }, { action: "account" }]) {
    const { status, passes } = await ask({ token: "t" }, { ...good, ...wrong });
    same([status, passes], [403, []]);
  }
});

test("nonsense is refused, and it's off without its secret", async () => {
  for (const body of [null, {}, { token: "" }, { token: 3 }, { token: "x".repeat(3_000) }]) same((await ask(body)).status, 400);
  same((await ask({ token: "t" }, good, "")).status, 503);
});
