// The website's database views keep the iPhone's rules (approved mockup X35).
import { test } from "node:test";
import assert from "node:assert/strict";
import { build } from "esbuild";

await build({ entryPoints: ["src/groups/database.ts"], bundle: true, format: "esm", outfile: "dist-test/groups/database.mjs", platform: "node", logLevel: "silent" });
await build({ entryPoints: ["src/groups/docs.ts"], bundle: true, format: "esm", outfile: "dist-test/groups/docs-db.mjs", platform: "node", logLevel: "silent" });
const B = await import("../dist-test/groups/database.mjs");
const D = await import("../dist-test/groups/docs-db.mjs");

const id = (n) => `AAAAAAAA-0000-0000-0000-${String(n).padStart(12, "0")}`;
const DOC = id(900);
const [T, S, N, FROM, TO, WHO] = [1, 2, 3, 4, 5, 6].map(id);
const properties = [
  { id: T, name: "Title", kind: "text", options: [] }, { id: S, name: "Status", kind: "select", options: ["To do", "Doing", "Ready"] },
  { id: N, name: "Units", kind: "number", options: [] }, { id: FROM, name: "Start", kind: "date", options: [] },
  { id: TO, name: "Due", kind: "date", options: [] }, { id: WHO, name: "Owner", kind: "person", options: [] },
];
const row = (n, values) => ({ id: id(100 + n), order: n, values });
const rows = [
  row(1, { [T]: "Beacons", [S]: "Ready", [N]: "6", [TO]: "2026-12-22" }), row(2, { [T]: "Maps", [S]: "Doing", [N]: "10", [FROM]: "2026-12-24", [TO]: "2026-12-20" }),
  row(3, { [T]: "Permits", [N]: "2" }),
];
const db = { docID: DOC, complete: true, title: "Gear", properties, rows, views: [] };
const names = (list) => list.map((r) => r.values[T]);
const view = (change) => ({ ...B.blankView(), ...change });

test("sorting follows a choice's own order and numbers, with empty values last both ways", () => {
  assert.deepEqual(names(B.shownRows(db, view({ sort: { property: S, ascending: true } }))), ["Maps", "Beacons", "Permits"]);
  assert.deepEqual(names(B.shownRows(db, view({ sort: { property: S, ascending: false } }))), ["Beacons", "Maps", "Permits"]);
  assert.deepEqual(names(B.shownRows(db, view({ sort: { property: N, ascending: true } }))), ["Permits", "Beacons", "Maps"]);
});

test("filters match all or any, and one with nothing typed hides nothing", () => {
  const filters = [{ property: S, op: "is", value: "ready" }, { property: N, op: "lessThan", value: "5" }];
  assert.deepEqual(names(B.shownRows(db, view({ filters }))), []);
  assert.deepEqual(names(B.shownRows(db, view({ filters, matchAll: false }))), ["Beacons", "Permits"]);
  assert.equal(B.shownRows(db, view({ filters: [{ property: S, op: "is", value: "" }] })).length, 3);
  assert.deepEqual(names(B.shownRows(db, view({ filters: [{ property: S, op: "isEmpty", value: "" }] }))), ["Permits"]);
});

test("a board has a column for every choice, then rows without one", () => {
  assert.deepEqual(B.groupRows(rows, properties[1], false).map((g) => [g.key, g.rows.length]), [["To do", 0], ["Doing", 1], ["Ready", 1], [null, 1]]);
  assert.deepEqual(B.groupRows(rows, properties[1], true).map((g) => g.key), ["Doing", "Ready", null]);
});

test("a timeline draws a one-day bar for one date and turns a backwards one round", () => {
  assert.deepEqual(B.spans(rows, properties[3], properties[4]).map((s) => [s.start, s.end]), [["2026-12-22", "2026-12-22"], ["2026-12-20", "2026-12-24"]]);
  assert.equal(B.dayNumber("2027-01-01") - B.dayNumber("2026-12-31"), 1);
});

test("a row's post is the iPhone's, and a value that doesn't fit is refused", () => {
  const made = B.rowPost(db, { id: id(200), order: 4, values: { [T]: " Rope ", [WHO]: "@ana", [S]: "" } });
  assert.deepEqual(JSON.parse(made.body), { docID: DOC, kind: "dbRow", row: { id: id(200), order: 4, values: { [T]: "Rope", [WHO]: "ana" } }, v: 1 });
  assert.match(B.rowPost(db, { id: id(200), order: 4, values: { [T]: "x", [N]: "six" } }).problem, /number/);
  assert.match(B.rowPost(db, { id: id(200), order: 4, values: { [T]: "x", [S]: "Lost" } }).problem, /Status/);
  assert.match(B.rowPost(db, { id: id(200), order: 4, values: {} }).problem, /at least one/);
  assert.equal(B.nextOrder(db), 4);
});

test("a copy for someone else changes nothing for a reader with everything", () => {
  const post = (kind, more) => ({ type: "post", sender: "ana", body: JSON.stringify({ v: 1, kind, docID: DOC, ...more }) });
  const schema = { title: "Gear", properties, views: [] }, row = (n) => ({ id: id(n), order: n, values: { [T]: "Row " + n } });
  const all = [post("doc", { schema }), post("dbRow", { row: row(600) }), post("dbRow", { row: row(601) })];
  const copy = [post("snapshot", { schema, rows: [row(600)] }), post("dbRows", { rows: [row(601)], copied: true })];
  assert.equal(D.readDatabase([...all, copy[0]]).rows.length, 2);
  assert.equal(D.readDatabase([{ type: "unreadable" }, ...copy]).rows.length, 2);
  assert.equal(D.readDatabase(copy).rows.length, 2);
  const gone = post("dbRemoveRow", { rowID: id(601) });
  assert.equal(D.readDatabase([...all, gone, ...copy]).rows.length, 1);
  assert.equal(D.readDatabase([...all, gone, post("dbRows", { rows: [row(601)], editsOnly: true })]).rows.length, 1);
});

test("a copy in parts counts once it's whole, and never takes back what changed since", () => {
  const post = (kind, more) => ({ type: "post", sender: "ana", body: JSON.stringify({ v: 1, kind, docID: DOC, ...more }) });
  const schema = { title: "Gear", properties, views: [] }, row = (n, text = "Row " + n) => ({ id: id(n), order: n, values: { [T]: text } });
  const part = (n, of = 2, c = id(900)) => ({ copy: { id: c, part: n, of } });
  const names = (events) => D.readDatabase(events).rows.map((r) => r.values[T]);
  const start = [post("doc", { schema }), post("dbRow", { row: row(600) }), post("dbRow", { row: row(699, "Old") }), { type: "unreadable" }];
  const one = post("snapshot", { schema, rows: [row(600)], ...part(1) }), two = post("dbRows", { rows: [row(601)], copied: true, ...part(2) });
  assert.deepEqual(names([...start, one]), ["Row 600", "Old"], "half a copy removes nothing");
  assert.deepEqual(names([...start, one, two]), ["Row 600", "Row 601"]);
  assert.deepEqual(names([...start, one, post("dbRow", { row: row(601, "Newer") }), two]), ["Row 600", "Newer"]);
  const other = post("snapshot", { schema, rows: [row(600)], ...part(1, 2, id(901)) }), gap = { type: "unreadable" };
  assert.equal(D.readDatabase([gap, one]).complete, false, "half a copy is no database");
  assert.deepEqual(names([gap, one, other, two]), ["Row 600", "Row 601"], "two people answered at once");
  assert.deepEqual(names([gap, one, post("dbRows", { rows: [row(601, "Button")], editsOnly: true }), two]), ["Row 600", "Button"]);
  assert.deepEqual(names([gap, post("snapshot", { schema, rows: [], ...part(3, 3) }), post("dbRows", { rows: [row(601)], copied: true, ...part(1, 2) })]), [], "totals must agree");
  // Once caught up, a stale copy meant for someone else is left alone.
  const stale = post("snapshot", { schema, rows: [row(600)] });
  assert.deepEqual(names([...start, one, two, post("dbRow", { row: row(602) }), stale]), ["Row 600", "Row 601", "Row 602"]);
});

test("answers to an open form become rows, and shared views are read", () => {
  const post = (kind, more, v = 1) => ({ type: "post", sender: "ana", body: JSON.stringify({ v, kind, docID: DOC, ...more }) });
  const form = { id: id(300), title: "Requests", fields: [{ property: T, required: true }], defaults: { [S]: "To do" }, accepting: true };
  const saved = { id: id(400), name: "Packing", layout: "board", filters: [], matchAll: true, sort: { property: TO, ascending: true }, hideEmptyGroups: false, groupBy: S };
  const read = D.readDatabase([
    post("doc", { schema: { title: "Gear", properties, views: [] } }), post("dbView", { view: saved }), post("dbForm", { form }),
    post("dbResponse", { formID: form.id, rowID: id(500), values: { [T]: "Stove" } }),
    post("dbResponse", { formID: form.id, rowID: id(500), values: { [T]: "Overwrite" } }),
    post("dbResponse", { formID: form.id, rowID: id(501), values: {} }),
    post("dbForm", { form: { ...form, accepting: false } }), post("dbResponse", { formID: form.id, rowID: id(502), values: { [T]: "Late" } }),
  ]);
  assert.deepEqual(read.rows.map((r) => ({ ...r.values })), [{ [T]: "Stove", [S]: "To do" }]);
  assert.deepEqual(read.views.map((v) => [v.name, v.layout, v.groupBy]), [["Packing", "board", S]]);
});
