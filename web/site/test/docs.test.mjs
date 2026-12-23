import { test } from "node:test";
import assert from "node:assert/strict";
import { build } from "esbuild";

await build({ entryPoints: ["src/groups/docs.ts"], bundle: true, format: "esm", outfile: "dist-test/groups/docs.mjs", platform: "node", logLevel: "silent" });
const D = await import("../dist-test/groups/docs.mjs");

const ID = "6F9619FF-8B86-D011-B42D-00CF4FC964FF";
const B1 = "11111111-1111-1111-1111-111111111111", B2 = "22222222-2222-2222-2222-222222222222";
const post = (sender, obj, msgtype) => ({ type: "post", sender, body: JSON.stringify({ v: 1, ...obj }), ...(msgtype ? { msgtype } : {}) });
const pinned = (users) => ({
  usersDefault: 0, eventsDefault: 25, stateDefault: 75, invite: 75, kick: 75, ban: 75, redact: 75, users,
  events: Object.fromEntries(["m.room.join_rules", "m.room.history_visibility", "m.room.name", "m.room.topic", "m.room.encryption", "m.room.tombstone", "m.room.guest_access", "m.room.server_acl", "m.room.power_levels"].map((t) => [t, 100])),
});
const member = (username, role) => ({ username, role, invited: false });
const group = { room: "!g:usetotality.com", members: [member("ana", "owner"), member("jo", "admin"), member("mia", "member"), member("sam", "guest")], docDefault: "edit", maxHistoricalLevels: { ana: 100, jo: 75, mia: 50, sam: 10 } };
const doc = (restricted) => ({ room: "!d:usetotality.com", docKind: "reader", restricted, pool: false, order: 0, docID: ID });
const history = (events, members, settings, extra = {}) => ({
  events: [{ type: "roles", levels: { ana: 100 } }, ...events], members, encrypted: true, reachedStart: true,
  openingCreators: { ana: 100 }, powerSettings: settings, ...extra,
});
const binding = post("ana", { kind: "binding", room: "!g:usetotality.com", channelKind: "doc" });

test("a doc replays to its title and blocks; late, lower and foreign posts don't count", () => {
  const h = history([
    { type: "roles", levels: { ana: 100, mia: 50, sam: 0 } }, binding,
    post("ana", { kind: "doc", docID: ID, title: "Print guide", titleRev: 1, blocks: [{ id: B1, order: 1, text: "Use coated stock.", rev: 1, deleted: false }] }),
    post("mia", { kind: "blocks", docID: ID, blocks: [{ id: B2, order: 2, text: "Pickup at 10:30.", rev: 1, deleted: false }] }),
    post("sam", { kind: "blocks", docID: ID, blocks: [{ id: B1, order: 1, text: "hijack", rev: 9, deleted: false }] }),
    post("mia", { kind: "blocks", docID: "00000000-0000-0000-0000-000000000000", blocks: [{ id: B1, order: 1, text: "other doc", rev: 9, deleted: false }] }),
  ], [{ username: "ana", level: 100, invited: false }, { username: "mia", level: 50, invited: false }],
  [pinned({ ana: 100, mia: 50, sam: 0 })]);
  const state = D.docRoomState(h, group, doc(false), "ana");
  assert.equal(state.binding, "bound");
  assert.equal(state.replay.voided, false);
  const r = D.readerDoc(state.replay.events);
  assert.equal(r.title, "Print guide");
  assert.deepEqual(r.blocks.map((b) => b.text), ["Use coated stock.", "Pickup at 10:30."]);
});

test("unpinned settings or a guest holding access void the doc", () => {
  const members = [{ username: "ana", level: 100, invited: false }];
  const bad = pinned({ ana: 100 }); bad.events["m.room.join_rules"] = 50;
  assert.equal(D.docRoomState(history([binding], members, [bad]), group, doc(false), "ana").replay.voided, true);
  assert.equal(D.docRoomState(history([binding], members, [pinned({ ana: 100 })], { touchedPinnedState: true }), group, doc(false), "ana").replay.voided, true);
  const guest = [...members, { username: "sam", level: 25, invited: false }];
  assert.equal(D.docRoomState(history([binding], guest, [pinned({ ana: 100, sam: 25 })]), group, doc(false), "ana").replay.voided, true);
});

test("grants: latest from a manager counts; lowering an admin needs the owner", () => {
  const grants = (g) => post("jo", { kind: "docGrants", grants: g }, "app.totality.groups.doc");
  const h = history([{ type: "roles", levels: { ana: 100, jo: 75 } }, binding,
    grants({ roleGrants: { "50": "view" }, userGrants: { "@Sam": "comment" } }),
    grants({ roleGrants: { "75": "view" }, userGrants: {} })],
  [{ username: "ana", level: 100, invited: false }, { username: "jo", level: 75, invited: false }], [pinned({ ana: 100, jo: 75 })]);
  const s = D.docRoomState(h, group, doc(true), "ana");
  assert.deepEqual(s.grants, { roleGrants: { member: "view" }, userGrants: { sam: "comment" } });
  assert.equal(D.grantFor(s.grants, member("mia", "member")), "view");
  assert.equal(D.grantFor(s.grants, member("sam", "guest")), "comment");
  assert.equal(D.grantFor(s.grants, member("jo", "admin")), "edit");
  assert.equal(D.expectedLevel(s.grants, member("sam", "guest")), 25);
  assert.equal(D.decodeGrants('{"v":1,"kind":"docGrants","grants":{"roleGrants":{"50":"owner"}}}'), null);
});

test("a gap stops edits until a snapshot from a manager", () => {
  const h = history([
    { type: "roles", levels: { ana: 100, mia: 50 } }, binding,
    post("ana", { kind: "doc", docID: ID, title: "T", titleRev: 1, blocks: [{ id: B1, order: 1, text: "a", rev: 1, deleted: false }] }),
    { type: "unreadable", sender: "mia" },
    post("mia", { kind: "blocks", docID: ID, blocks: [{ id: B1, order: 1, text: "after gap", rev: 2, deleted: false }] }),
    post("ana", { kind: "snapshot", docID: ID, title: "T2", titleRev: 2, blocks: [{ id: B1, order: 1, text: "snap", rev: 3, deleted: false }] }),
  ], [{ username: "ana", level: 100, invited: false }, { username: "mia", level: 50, invited: false }], [pinned({ ana: 100, mia: 50 })]);
  const s = D.docRoomState(h, group, doc(false), "ana");
  assert.equal(s.replay.unreadable, true);
  const r = D.readerDoc(s.replay.events);
  assert.equal(r.title, "T2");
  assert.deepEqual(r.blocks.map((b) => b.text), ["snap"]);
});

test("a malformed block drops the whole post", () => {
  const r = D.readerDoc([{ type: "roles", levels: { ana: 100 } },
    post("ana", { kind: "doc", docID: ID, title: "T", blocks: [{ id: B1, order: 1, text: "ok", rev: 1, deleted: false }, { id: "nope", order: 2, text: "x", rev: 1, deleted: false }] })]);
  assert.equal(r.complete, false);
});

test("lists read their name and live tasks", () => {
  const L = "33333333-3333-3333-3333-333333333333", T1 = "44444444-4444-4444-4444-444444444444", T2 = "55555555-5555-5555-5555-555555555555";
  const r = D.readList([{ type: "roles", levels: { ana: 100, mia: 50, sam: 25 } },
    post("ana", { kind: "list", list: { id: L, name: "Pickup checklist", kind: "project", updatedAt: 1 } }),
    post("mia", { kind: "task", task: { id: T1, title: "Bring samples", updatedAt: 2 }, assignment: { username: "mia", at: 2 } }),
    post("mia", { kind: "task", task: { id: T1, title: "Bring samples", completedAt: 5, updatedAt: 5 } }),
    post("mia", { kind: "task", task: { id: T2, title: "Old", updatedAt: 3 } }),
    post("mia", { kind: "removeTask", taskID: T2 }),
    post("sam", { kind: "task", task: { id: "66666666-6666-6666-6666-666666666666", title: "Not allowed", updatedAt: 9 } })]);
  assert.equal(r.name, "Pickup checklist");
  assert.deepEqual(r.tasks.map((t) => [t.title, t.done, t.assignee]), [["Bring samples", true, "mia"]]);
});

test("own requests: pending until a manager answers that exact request", () => {
  const R = "!d:usetotality.com";
  const req = JSON.parse(D.requestBody(R, "6F9619FF-8B86-D011-B42D-00CF4FC964FF"));
  assert.deepEqual(Object.keys(req), ["id", "kind", "level", "room", "v"]);
  const h = { events: [{ type: "roles", levels: { ana: 100, jo: 75 } },
    { type: "post", sender: "mia", body: D.requestBody(R, "6F9619FF-8B86-D011-B42D-00CF4FC964FF") },
    { type: "post", sender: "mia", body: JSON.stringify({ v: 1, kind: "docAccessAnswer", id: "6F9619FF-8B86-D011-B42D-00CF4FC964FF", room: R, requester: "mia", approved: true }) }],
    members: [], encrypted: true, reachedStart: true, openingCreators: { ana: 100 } };
  const members = new Set(["mia"]);
  assert.deepEqual([...D.ownRequests(h, "mia", members).pending], [R]);
  h.events.push({ type: "post", sender: "ana", body: JSON.stringify({ v: 1, kind: "docAccessAnswer", id: "6F9619FF-8B86-D011-B42D-00CF4FC964FF", room: R, requester: "mia", approved: true }) });
  const after = D.ownRequests(h, "mia", members);
  assert.equal(after.pending.size, 0);
  assert.deepEqual([...after.approved], [R]);
});

test("a database replays its properties and rows; viewers and other databases don't change it", () => {
  const P1 = "AAAAAAAA-0000-0000-0000-000000000001", P2 = "AAAAAAAA-0000-0000-0000-000000000002";
  const R1 = "BBBBBBBB-0000-0000-0000-000000000001", R2 = "BBBBBBBB-0000-0000-0000-000000000002";
  const schema = { title: "Launch tracker", properties: [{ id: P1, name: "Title", kind: "text", options: [] }, { id: P2, name: "Done", kind: "checkbox", options: [] }], views: [] };
  const h = history([
    { type: "roles", levels: { ana: 100, mia: 50, sam: 0 } }, binding,
    post("ana", { kind: "doc", docID: ID, schema }),
    post("mia", { kind: "dbRow", docID: ID, row: { id: R1, order: 1, values: { [P1]: "Press kit", [P2]: "true" } } }),
    post("mia", { kind: "dbRow", docID: ID, row: { id: R2, order: 2, values: { [P1]: "Launch film" } } }),
    post("sam", { kind: "dbRow", docID: ID, row: { id: R1, order: 1, values: { [P1]: "hijack" } } }),
    post("mia", { kind: "dbRow", docID: "00000000-0000-0000-0000-000000000000", row: { id: R1, order: 1, values: { [P1]: "other" } } }),
    post("mia", { kind: "dbRemoveRow", docID: ID, rowID: R2 }),
    post("mia", { kind: "dbRow", docID: ID, row: { id: R2, order: 2, values: { "not-an-id": "x" } } }),
    post("mia", { kind: "dbSchema", docID: ID, schema: { ...schema, title: "Launch tracker v2" } }),
  ], [{ username: "ana", level: 100, invited: false }, { username: "mia", level: 50, invited: false }],
  [pinned({ ana: 100, mia: 50, sam: 0 })]);
  const state = D.docRoomState(h, group, { ...doc(false), docKind: "database" }, "ana");
  assert.equal(state.binding, "bound");
  const b = D.readDatabase(state.replay.events);
  assert.equal(b.complete, true);
  assert.equal(b.title, "Launch tracker v2");
  assert.deepEqual(b.properties.map((p) => p.name), ["Title", "Done"]);
  assert.deepEqual(b.rows.map((r) => r.values[P1]), ["Press kit"]);
  assert.equal(b.rows[0].values[P2], "true");
});

test("locked links and pending requests stay out of Docs navigation", () => {
  const rows = ["noAccess", "open", "pending", "voided"].map(status => ({ status }));
  assert.deepEqual(rows.filter(D.listedDoc), [rows[1], rows[3]]);
  assert.deepEqual([rows[0], rows[2]].filter(D.listedDoc), []);
});

test("restricted links send only a private view request to the current owner", async () => {
  const group = { room: "!crew:x", members: [{ username: "ana", role: "owner" }, { username: "mia", role: "member" }],
    docs: [{ room: "!doc:x", restricted: true }] };
  const sent = [];
  const messages = {
    startChat: async name => { assert.equal(name, "ana"); return "!dm:x"; },
    send: async (...args) => sent.push(args),
  };
  await D.sendAccessRequest(messages, group, "!doc:x", "mia", () => group);
  assert.equal(sent[0][0], "!dm:x");
  const prefix = "Access request\nTotality/1 !crew:x ";
  assert.ok(sent[0][1].startsWith(prefix));
  const body = JSON.parse(sent[0][1].slice(prefix.length));
  assert.deepEqual(body, JSON.parse(D.requestBody("!doc:x", body.id)));
  await assert.rejects(D.sendAccessRequest(messages, group, "!doc:x", "mia", () => null));
  assert.equal(sent.length, 1);
});

// The app's SharedDocTests has the same cases: both must give the same words.
test("two changes to one paragraph both stay", () => {
  for (const [base, mine, theirs, together] of [
    ["Bring the stove and two gas cans", "Bring the stove and two gas cans and matches", " for shade Bring the stove and two gas cans", " for shade Bring the stove and two gas cans and matches"],
    ["a b c", "a b c d", "a b c e", "a b c d e"],
    ["a b c", "a X c", "a b c d", "a X c d"],
    ["one", "one two", "ONE", "ONE two"],
    ["one", "uno", "ein", "ein"],
    ["a b c", "a c", "a b c d", "a c d"],
    ["", "mine", "theirs", "mine theirs"],
    ["café at ten", "café at nine", "the café at ten", "the café at nine"],
    ["red car", "blue car", "red", "blue"],
    ["red car", "red", "blue car", "blue"],
    ["a", "a b c", "a b", "a b c"],
    ["one two", "ONE two", "two", "ONE two"],
    ["a b c", "a b X c", "a c", "a X c"],
    ["a", "a \u00e9", "a e\u0301", "a \u00e9 e\u0301"],
    ["red blue", "red green blue", "red green black", "red green black"],
    ["red blue", "red green black", "red green blue", "red green black"],
    ["red blue", "red blue green", "red black green", "red black green"],
    ["red blue", "red light green blue", "red green black", "red light green black"],
    // Different words taken away by each: both are gone.
    ["a b c d", "a c d", "a b d", "a d"],
    ["a b c", "a c", "a b", "a "],
    ["a b c d", "a d", "a b d", "a d"],
    ["red blue", "red green blue", "red green", "red green"],
    ["red", "red green", "green", "green"],
    ["red blue", "red big green blue", "red green", "red big green"],
  ]) assert.equal(D.mergeWords(base, mine, theirs), together);
  const long = Array.from({ length: 1500 }, (_, i) => `w${i}`).join(" ");
  assert.equal(D.mergeWords(long, `First ${long}`, `${long} last`), `First ${long} last`);
  // Changed at both ends by one, and in the middle by the other.
  const w = long.split(" "), ends = ["First", ...w.slice(1, -1), "last"].join(" "), middle = long.replace(` ${w[700]} `, " middle "), both = ends.replace(` ${w[700]} `, " middle ");
  assert.equal(D.mergeWords(long, ends, middle), both);
  assert.equal(D.mergeWords(long, middle, ends), both);
  // One word over and over: nothing to split it at.
  const xs = (changes) => Array.from({ length: 501 }, (_, i) => changes[i] ?? "x").join(" ");
  assert.equal(D.mergeWords(xs({}), xs({ 0: "A", 500: "B" }), xs({ 250: "C" })), xs({ 0: "A", 250: "C", 500: "B" }));
  const DOC_ID = "11111111-1111-4111-8111-111111111111", id = "22222222-2222-4222-8222-222222222222";
  const post = (sender, kind, more) => ({ type: "post", sender, body: JSON.stringify({ v: 1, kind, docID: DOC_ID, ...more }) });
  const block = (text, rev, was) => ({ id, order: 1, text, rev, deleted: false, was });
  const r = D.readerDoc([{ type: "roles", levels: { ana: 100, ben: 50 } }, post("ana", "doc", { title: "T", titleRev: 1, blocks: [block("Bring rope", 1)] }),
    post("ana", "blocks", { blocks: [block("Bring rope and tape", 2, "Bring rope")] }), post("ben", "blocks", { blocks: [block("Please Bring rope", 2, "Bring rope")] })]);
  assert.deepEqual(r.blocks.map((b) => [b.text, "was" in b]), [["Please Bring rope and tape", false]]);
});
