import { test } from "node:test";
import assert from "node:assert/strict";
import { build } from "esbuild";

await build({ entryPoints: ["src/groups/ask.ts"], outfile: "dist-test/groups/ask.mjs", format: "esm", bundle: true, platform: "neutral", logLevel: "silent" });
const A = await import("../dist-test/groups/ask.mjs");

test("the Ask card links the iPhone app to the group", () => {
  assert.equal(A.askCardLink("!abc:usetotality.com"), "totality://open/groups?item=!abc%3Ausetotality.com");
});
