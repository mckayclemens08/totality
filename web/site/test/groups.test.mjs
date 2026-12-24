import { test } from "node:test";
import assert from "node:assert/strict";
import { build } from "esbuild";

await build({ entryPoints: ["src/groups/rules.ts"], bundle: true, format: "esm", outfile: "dist-test/groups/rules.mjs", platform: "node", logLevel: "silent" });
const G = await import("../dist-test/groups/rules.mjs");

const post = (sender, obj) => ({ type: "post", sender, body: JSON.stringify({ v: 1, ...obj }) });
const header = { kind: "group", name: "Studio North", template: "workplace", showStatus: false };
const members = [{ username: "mckay", level: 100, invited: false }, { username: "ana", level: 75, invited: false }, { username: "priya", level: 50, invited: false }];

test("names follow the iPhone's rules", () => {
  assert.equal(G.channelName("  #Print Room "), "print-room");
  assert.equal(G.channelName("-bad"), null);
  assert.equal(G.groupName(" Studio North "), "Studio North");
  assert.equal(G.groupName("two\nlines"), null);
  assert.equal(G.isRoomId("!abc:usetotality.com"), true);
  assert.equal(G.isRoomId("abc"), false);
  assert.equal(G.handle("@ana:usetotality.com"), "ana");
  assert.equal(G.handle("@ana:elsewhere.org"), null);
});

test("doc listings never carry names, and bad posts are dropped", () => {
  assert.equal(G.decodePost(JSON.stringify({ v: 1, kind: "doc", room: "!d:x", order: 1, docKind: "reader", restricted: false, name: "Budget" })), null);
  assert.ok(G.decodePost(JSON.stringify({ v: 1, kind: "doc", room: "!d:x", order: 1, docKind: "reader", restricted: true })));
  assert.equal(G.decodePost(JSON.stringify({ v: 2, kind: "group", name: "X", template: "empty" })), null);
  assert.equal(G.decodePost(JSON.stringify({ v: 1, kind: "channel", room: "!c:x", name: "Bad Name", order: 0 })), null);
});

test("only admins' posts count, and only the owner removes", () => {
  const h = G.buildHistory([
    { type: "roles", levels: { ana: 75, priya: 50 } },
    post("mckay", header),
    post("mckay", { kind: "channel", room: "!general:x", name: "general", order: 0 }),
    post("ana", { kind: "channel", room: "!print:x", name: "print", order: 1 }),
    post("priya", { kind: "channel", room: "!sneaky:x", name: "sneaky", order: 2 }),
    post("ana", { kind: "channelRemoved", room: "!general:x" }),
    post("mckay", { kind: "channelRemoved", room: "!print:x" }),
  ], ["mckay"], members, true);
  const g = G.readGroup(h, "!g:x");
  assert.equal(g.name, "Studio North");
  assert.deepEqual(g.channels.map((c) => c.name), ["general"]);
  assert.deepEqual(g.retired.map((c) => c.name), ["print"]);
  assert.equal(G.ownerOf(g), "mckay");
  assert.deepEqual(g.members.map((m) => m.role), ["owner", "admin", "member"]);
});

test("a gap from an admin clears the listing until a snapshot", () => {
  const h = G.buildHistory([
    { type: "roles", levels: { ana: 75 } },
    post("mckay", header),
    post("mckay", { kind: "channel", room: "!general:x", name: "general", order: 0 }),
    { type: "unreadable", sender: "ana" },
  ], ["mckay"], members, true);
  const g = G.readGroup(h, "!g:x");
  assert.equal(g.channels.length, 0);
  assert.equal(g.listingIncomplete, true);
  const healed = G.readGroup({ ...h, events: [...h.events, post("ana", { ...header, kind: "snapshot", entries: [{ room: "!general:x", name: "general", order: 0, retired: false, channelKind: "text" }] })] }, "!g:x");
  assert.deepEqual(healed.channels.map((c) => c.name), ["general"]);
  assert.equal(healed.hasUnreadable, true);
});

test("an unencrypted room is never a group", () => {
  const h = G.buildHistory([post("mckay", header)], ["mckay"], members, true, false);
  assert.equal(G.readGroup(h, "!g:x"), null);
});

test("a channel belongs to the group its owner-made room first names", () => {
  const bound = G.buildHistory([post("mckay", { kind: "binding", room: "!g:x", channelKind: "text" })], ["mckay"], members, true);
  assert.equal(G.binding(bound, "!g:x", "mckay", "channel"), "bound");
  assert.equal(G.binding(bound, "!other:x", "mckay", "channel"), "notBound");
  // Someone else made the room: never bound, whatever it says.
  assert.equal(G.binding(G.buildHistory(bound.events.slice(1), ["eve"], members, true), "!g:x", "mckay", "channel"), "notBound");
  // A doc binding doesn't bind a channel.
  const doc = G.buildHistory([post("mckay", { kind: "binding", room: "!g:x", channelKind: "doc" })], ["mckay"], members, true);
  assert.equal(G.binding(doc, "!g:x", "mckay", "channel"), "notBound");
  // An unreadable post before the first binding leaves it unknown.
  const gap = G.buildHistory([{ type: "unreadable", sender: "mckay" }, post("mckay", { kind: "binding", room: "!other:x" })], ["mckay"], members, true);
  assert.equal(G.binding(gap, "!g:x", "mckay", "channel"), "unknown");
  // Not loaded back to the start: unknown.
  assert.equal(G.binding(G.buildHistory([], ["mckay"], members, false), "!g:x", "mckay", "channel"), "unknown");
});

test("malformed snapshot entries and non-string doc IDs are dropped, not thrown", () => {
  const snap = (extra) => JSON.stringify({ v: 1, kind: "snapshot", name: "Studio North", template: "t", entries: [], ...extra });
  assert.equal(G.decodePost(snap({ entries: [null] })), null);
  assert.equal(G.decodePost(snap({ docs: [null] })), null);
  assert.equal(G.decodePost(JSON.stringify({ v: 1, kind: "doc", room: "!a:usetotality.com", order: 0, docKind: "reader", restricted: false, docID: 5 })), null);
  assert.ok(G.decodePost(JSON.stringify({ v: 1, kind: "doc", room: "!a:usetotality.com", order: 0, docKind: "reader", restricted: false, docID: "x" })));
});

test("a doc kind this version doesn't show never hides the rest of the group", () => {
  const views = { room: "!v:usetotality.com", docKind: "databaseviews", restricted: true, pool: false, order: 1, docID: "x" };
  const garden = { room: "!d:usetotality.com", docKind: "database", restricted: false, pool: false, order: 0, docID: "y" };
  const snapshot = { kind: "snapshot", name: "Studio North", template: "workplace", entries: [], docs: [{ ...garden, retired: false }, { ...views, retired: false }] };
  const listed = G.readGroup(G.buildHistory([{ type: "roles", levels: { ana: 75 } }, post("mckay", snapshot)], ["mckay"], members, true), "!g:usetotality.com");
  assert.deepEqual(listed.docs.map((d) => d.docKind), ["database", "other"]);
  const { room, ...rest } = views;
  assert.ok(G.decodePost(JSON.stringify({ v: 1, kind: "doc", room, ...rest })));
  assert.equal(G.decodePost(JSON.stringify({ v: 1, kind: "doc", room, ...rest, docKind: "two words" })), null);
  assert.equal(G.decodePost(JSON.stringify({ v: 1, kind: "doc", room, ...rest, docKind: undefined })), null);
});
