import { test } from "node:test";
import assert from "node:assert/strict";
import { build } from "esbuild";

await build({ entryPoints: ["src/clipboard.ts"], bundle: true, format: "esm", outfile: "dist-test/clipboard.mjs", platform: "node", logLevel: "silent" });
const { copyText } = await import("../dist-test/clipboard.mjs");

test("copy reports completion, denial and unavailable clipboard without retries", async () => {
  const saved = [];
  assert.equal(await copyText("fixture", async text => { saved.push(text); }), true);
  assert.deepEqual(saved, ["fixture"]);
  assert.equal(await copyText("fixture", async () => { throw new Error("denied"); }), false);
  assert.equal(await copyText("fixture", () => { throw new TypeError(); }), false);
});
