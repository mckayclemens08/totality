import { test } from "node:test";
import assert from "node:assert/strict";
import { build } from "esbuild";

const { outputFiles } = await build({ entryPoints: ["src/bot-protection.ts"], bundle: true, format: "esm", write: false });
const { checkAnswer } = await import("data:text/javascript;base64," + Buffer.from(outputFiles[0].contents).toString("base64"));
const from = "https://invite.usetotality.com";

test("a pass is taken only from the check page, and only when it makes sense", () => {
  assert.deepEqual(checkAnswer(from, { check: { state: "passed", token: "abc" } }), { state: "passed", token: "abc" });
  assert.deepEqual(checkAnswer(from, { check: { state: "off", token: "x" } }), { state: "off" });
  assert.equal(checkAnswer("https://elsewhere.example", { check: { state: "passed", token: "abc" } }), undefined);
  for (const odd of [null, "passed", {}, { check: null }, { check: { state: "passed" } }, { check: { state: "passed", token: "" } },
    { check: { state: "passed", token: "x".repeat(3_000) } }, { check: { state: "won" } }]) assert.equal(checkAnswer(from, odd), undefined);
});
