import { test } from "node:test";
import assert from "node:assert/strict";
import { build } from "esbuild";

await build({ entryPoints: ["src/groups/channel.ts"], outfile: "dist-test/groups/channel.mjs", format: "esm", bundle: true, platform: "neutral", logLevel: "silent" });
const C = await import("../dist-test/groups/channel.mjs");

const change = (sender, target, pinned = true) => ({ type: "change", sender, body: C.pinBody(target, pinned) });

test("pins count only from managers at the time, newest first, and unpin removes", () => {
  const events = [
    { type: "levels", levels: { ana: 75, jo: 0 } },
    change("ana", "$one"), change("jo", "$sneaky"), change("ana", "$two"),
    { type: "levels", levels: { ana: 0, jo: 75 } },
    change("ana", "$late"), change("jo", "$three"), change("jo", "$one", false),
  ];
  assert.deepEqual(C.pinTargets(events, new Set()), [{ id: "$three", by: "jo" }, { id: "$two", by: "ana" }]);
  assert.deepEqual(C.pinTargets([change("owner", "$x")], new Set(["owner"])), [{ id: "$x", by: "owner" }]);
});

test("malformed pin changes are ignored", () => {
  const bad = (body) => ({ type: "change", sender: "o", body });
  const creators = new Set(["o"]);
  for (const b of ["nope", "{}", '{"v":2,"pin":"$a"}', '{"v":1,"pin":"$a","unpin":"$b"}', '{"v":1,"pin":"a"}', '{"v":1,"pin":"$"}', '{"v":1,"pin":5}'])
    assert.deepEqual(C.pinTargets([bad(b)], creators), [], b);
});

test("only the sender's own newest edit counts", () => {
  const senders = { $m: "ana" };
  const edits = [
    { target: "$m", sender: "ana", body: "first", ts: 1, order: 0 },
    { target: "$m", sender: "jo", body: "hijack", ts: 5, order: 1 },
    { target: "$m", sender: "ana", body: "second", ts: 3, order: 2 },
    { target: "$gone", sender: "ana", body: "x", ts: 1, order: 3 },
  ];
  assert.deepEqual([...C.latestEdits(edits, (id) => senders[id] ?? null)], [["$m", "second"]]);
});

test("mentions follow the iPhone's word rules", () => {
  assert.deepEqual(C.mentionedHandles("hi @Ana_R and @jo, see https://x.com/@priya or mail me@site.com @ab"), ["ana_r"]);
  assert.deepEqual(C.mentionedHandles("@sam_patel: thanks @@mia"), ["sam_patel"]);
});

test("search needs every word", () => {
  const ms = [{ body: "Paper stock guide", time: 1 }, { body: "the paper samples", time: 2 }, { body: "Cover", time: 3 }];
  assert.deepEqual(C.searchMessages(ms, "paper").map((m) => m.time), [2, 1]);
  assert.deepEqual(C.searchMessages(ms, "paper stock").map((m) => m.time), [1]);
  assert.deepEqual(C.searchMessages(ms, "  "), []);
});
