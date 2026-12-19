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

test("flagging reviews the selected time and reason before sending", async (t) => {
  const { outputFiles } = await build({
    entryPoints: ["src/hiking/board.ts"], bundle: true, format: "esm", platform: "node", write: false,
    define: Object.fromEntries(["SUPABASE_URL", "SUPABASE_KEY", "MAIL_URL", "BLOB_URL"].map(k => [`__${k}__`, '""'])),
  });
  const { showHikeBoard } = await import("data:text/javascript;base64," + Buffer.from(outputFiles[0].contents).toString("base64"));
  class Element {
    children = [];
    setAttribute() {}
    focus() {}
    addEventListener(name, fn) { this[name] = fn; }
    append(child) {
      if (typeof child === "string") this.textContent = child;
      else { child.parent = this; this.children.push(child); }
    }
    remove() { if (this.parent) this.parent.children = this.parent.children.filter(c => c !== this); }
    replaceChildren(...children) { this.children = []; children.forEach(c => this.append(c)); }
    querySelectorAll(tag) { return this.children.flatMap(c => [...(c.tag === tag ? [c] : []), ...c.querySelectorAll(tag)]); }
  }
  globalThis.document = { createElement: tag => Object.assign(new Element(), { tag }) };
  t.after(() => { delete globalThis.document; });
  const time = "11111111-1111-4111-8111-111111111111";
  const row = { time_id: time, rank: 1, handle: "jordan", display_name: "Jordan Lee", seconds: 1696, mine: false };
  const reports = [];
  t.mock.method(globalThis, "fetch", async (path, init) => {
    if (path.endsWith("/hike_board")) return Response.json([row, { ...row, mine: true, rank: 2 }]);
    reports.push([path, JSON.parse(init.body)]);
    return new Response();
  });
  const root = new Element();
  await showHikeBoard(root, { token: async () => "" }, "way-123", "mount-sanitas");
  const buttons = label => root.querySelectorAll("button").filter(b => b.textContent === label);
  const press = label => buttons(label)[0].click();
  assert.equal(buttons("Flag time").length, 1);
  press("Flag time");
  press("Other issue");
  press("Cancel");
  assert.equal(buttons("Send report").length, 0);
  press("Flag time");
  press("Wrong climb");
  assert.deepEqual(reports, []);
  await press("Send report");
  assert.deepEqual(reports, [["/rest/v1/rpc/flag_hike_time", { p_time: time, p_reason: "wrong_climb" }]]);
  assert.equal(buttons("Send report").length, 0);
});
