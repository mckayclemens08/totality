import { test } from "node:test";
import assert from "node:assert/strict";
import { build } from "esbuild";

await build({ entryPoints: ["src/hike-board-rules.ts"], bundle: true, format: "esm", outfile: "dist-test/hike-board-rules.mjs", platform: "node", logLevel: "silent" });
const { parseBoardPath, currentSeason, clock } = await import("../dist-test/hike-board-rules.mjs");

test("board paths name an OpenStreetMap way or relation", () => {
  assert.deepEqual(parseBoardPath("/hiking/way-123/mount-sanitas"), { ref: "osm:way/123", title: "Mount Sanitas" });
  assert.deepEqual(parseBoardPath("/hiking/relation-9"), { ref: "osm:relation/9", title: "Trail board" });
  assert.equal(parseBoardPath("/hiking/node-1/x"), null);
  assert.equal(parseBoardPath("/hiking/way-12a"), null);
  assert.equal(parseBoardPath("/@ana/post"), null);
});

test("seasons are UTC quarters and times read as clocks", () => {
  assert.equal(currentSeason(new Date(Date.UTC(2026, 11, 17))), "2026-Q4");
  assert.equal(currentSeason(new Date(Date.UTC(2027, 0, 1))), "2027-Q1");
  assert.equal(clock(1696), "28:16");
  assert.equal(clock(3849), "1:04:09");
});
