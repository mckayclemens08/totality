import { test } from "node:test";
import assert from "node:assert/strict";
import { build } from "esbuild";

await build({ entryPoints: ["src/hike-board-rules.ts"], bundle: true, format: "esm", outfile: "dist-test/hike-board-rules.mjs", platform: "node", logLevel: "silent" });
const { parseBoard, currentSeason, clock } = await import("../dist-test/hike-board-rules.mjs");

test("board paths name an OpenStreetMap way or relation", () => {
  assert.deepEqual(parseBoard("way-123", "mount-sanitas"), { ref: "osm:way/123", title: "Mount Sanitas" });
  assert.deepEqual(parseBoard("relation-9", null), { ref: "osm:relation/9", title: "Trail board" });
  assert.deepEqual(parseBoard("way-9", "<b>"), { ref: "osm:way/9", title: "Trail board" });
  assert.equal(parseBoard("node-1", "x"), null);
  assert.equal(parseBoard("way-12a", null), null);
  assert.equal(parseBoard(null, null), null);
});

test("seasons are UTC quarters and times read as clocks", () => {
  assert.equal(currentSeason(new Date(Date.UTC(2026, 11, 17))), "2026-Q4");
  assert.equal(currentSeason(new Date(Date.UTC(2027, 0, 1))), "2027-Q1");
  assert.equal(clock(1696), "28:16");
  assert.equal(clock(3849), "1:04:09");
});
