import { test } from "node:test";
import assert from "node:assert/strict";
import { EditorState, EditorSelection } from "@codemirror/state";
import { findReferences, keepReferences, reference, syncedTools, setSyncedInfo, synced } from "../src/synced.js";

const doc = `Kiln schedule\n\n${reference("!src:usetotality.com")}\n\nBring your own glaze.`;
const make = (text = doc, selection) => EditorState.create({ doc: text, selection, extensions: [keepReferences] });
function fakeView(state) {
  return { get state() { return state; }, dispatch(spec) { state = state.update(spec).state; } };
}

test("references are found exactly and nothing else is", () => {
  const refs = findReferences(make().doc);
  assert.equal(refs.length, 1);
  assert.equal(refs[0].room, "!src:usetotality.com");
  assert.equal(make().doc.sliceString(refs[0].from, refs[0].to), reference("!src:usetotality.com"));
  for (const bad of ["```totality-synced\nnot-a-room\n```", "```totality-synced\n!a b\n```", "```js\n!x:y\n```", "```totality-synced\n!x:y"]) {
    assert.equal(findReferences(make(bad).doc).length, 0, bad);
  }
});

test("typing inside a reference is refused; removing it whole or editing around it is not", () => {
  const state = make();
  const ref = findReferences(state.doc)[0];
  assert.equal(state.update({ changes: { from: ref.from + 5, insert: "x" } }).state.doc.toString(), doc);
  assert.equal(state.update({ changes: { from: ref.from + 3, to: ref.to } }).state.doc.toString(), doc);
  assert.equal(state.update({ changes: { from: ref.from, to: ref.to } }).state.doc.toString(), doc.slice(0, ref.from) + doc.slice(ref.to));
  assert.equal(state.update({ changes: { from: 0, insert: "New " } }).state.doc.toString(), "New " + doc);
  // Typing at a card's edge goes into its own paragraph, never onto the fence.
  const after = state.update({ changes: { from: ref.to, insert: "!" } }).state;
  assert.equal(findReferences(after.doc).length, 1);
  assert.equal(after.doc.toString(), doc.slice(0, ref.to) + "\n\n!" + doc.slice(ref.to));
  const before = state.update({ changes: { from: ref.from, insert: "Hi" } }).state;
  assert.equal(findReferences(before.doc).length, 1);
  // Removing the blank line that keeps it a block is refused.
  assert.equal(state.update({ changes: { from: ref.to, to: ref.to + 1 } }).state.doc.toString(), doc);
  assert.equal(state.update({ changes: { from: ref.from - 1, to: ref.from } }).state.doc.toString(), doc);
});

test("a fence glued to text isn't a card, as saving wouldn't make it a block", () => {
  assert.equal(findReferences(make(`Text\n${reference("!a:b")}`).doc).length, 0);
  assert.equal(findReferences(make(`${reference("!a:b")}\nText`).doc).length, 0);
  assert.equal(findReferences(make(reference("!a:b")).doc).length, 1);
});

test("placing a reference over a selection keeps it its own paragraph, only if the text is unchanged", () => {
  const text = "Before. Keep this part. After.";
  const view = fakeView(make(text));
  const tools = syncedTools(() => view);
  assert.equal(tools.placeSynced({ room: "!n:x", from: 8, to: 23, expected: "nope" }), false);
  assert.equal(tools.placeSynced({ room: "!n:x", from: 8, to: 23, expected: "Keep this part." }), true);
  assert.equal(view.state.doc.toString(), `Before. \n\n${reference("!n:x")}\n\n After.`);
  assert.equal(tools.placeSynced({ room: "bad room", from: 0, to: 0 }), false);
});

test("selection refuses ranges that touch a reference", () => {
  const state = make();
  const ref = findReferences(state.doc)[0];
  assert.equal(syncedTools(() => fakeView(state.update({ selection: EditorSelection.range(0, ref.from + 2) }).state)).selection(), null);
  assert.deepEqual(syncedTools(() => fakeView(state.update({ selection: EditorSelection.range(0, 4) }).state)).selection(), { from: 0, to: 4, text: "Kiln" });
});

test("unlink swaps only the tapped copy for its text", () => {
  const view = fakeView(make(`${doc}\n\n${reference("!src:usetotality.com")}`));
  assert.equal(syncedTools(() => view).replaceSynced({ room: "!src:usetotality.com", index: 1, text: "Fire at nine." }), true);
  assert.equal(view.state.doc.toString(), `${doc}\n\nFire at nine.`);
  assert.equal(syncedTools(() => view).replaceSynced({ room: "!src:usetotality.com", index: 3, text: "x" }), false);
  assert.equal(syncedTools(() => view).replaceSynced({ room: "!other:x", text: "x" }), false);
});

test("source info is held in state for the cards", () => {
  const state = EditorState.create({ doc, extensions: [synced] });
  const next = state.update({ effects: setSyncedInfo.of({ "!src:usetotality.com": { state: "ready", name: "Hours", text: "9–5" } }) }).state;
  assert.equal(next.doc.toString(), doc);
});
