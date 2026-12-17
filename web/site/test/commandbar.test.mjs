import { test } from "node:test";
import assert from "node:assert/strict";
import { build } from "esbuild";

await build({ entryPoints: ["src/commandbar-rules.ts"], bundle: true, format: "esm", outfile: "dist-test/commandbar-rules.mjs", platform: "node", logLevel: "silent" });
const { rank, step } = await import("../dist-test/commandbar-rules.mjs");

const hit = (title) => ({ title, detail: "", href: "#" });
const items = [hit("Flatirons field guide"), hit("Pack for the Flatirons"), hit("Café notes"), hit("Mail"), hit("Boulder flatiron loop")];

test("titles that start with the query come first, then ones that contain it, then all-words matches", () => {
  assert.deepEqual(rank(items, "flatiron").map((h) => h.title), ["Flatirons field guide", "Boulder flatiron loop", "Pack for the Flatirons"]);
  assert.deepEqual(rank(items, "pack flatirons").map((h) => h.title), ["Pack for the Flatirons"]);
  assert.deepEqual(rank(items, "cafe").map((h) => h.title), ["Café notes"]);
  assert.deepEqual(rank(items, "  "), []);
  assert.deepEqual(rank(items, "zzz"), []);
  assert.equal(rank(Array.from({ length: 50 }, (_, i) => hit(`Note ${i}`)), "note").length, 20);
});

test("arrow keys wrap", () => {
  assert.equal(step(-1, 3, 1), 0);
  assert.equal(step(2, 3, 1), 0);
  assert.equal(step(0, 3, -1), 2);
  assert.equal(step(0, 0, 1), -1);
});
