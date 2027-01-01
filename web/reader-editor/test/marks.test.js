import assert from "node:assert/strict";
import test from "node:test";
import { EditorState } from "@codemirror/state";
import { markRanges, marksField, setMarks } from "../src/marks.js";

const mark = (from, to, extra) => ({ from, to, id: "a", color: "#ffee00", ...extra });
const painted = (state) => {
  const found = [];
  state.field(marksField).between(0, state.doc.length, (from, to) => { found.push([from, to]); });
  return found;
};

test("only sensible ranges are painted, in order", () => {
  const list = [mark(6, 9), mark(0, 4), mark(4, 4), mark(2, 99), mark(0, 2, { color: "red;x:y" }), null];
  assert.deepEqual(markRanges(list, 10).map((one) => [one.from, one.to]), [[0, 4], [6, 9]]);
  assert.deepEqual(markRanges("no", 10), []);
});

test("a mark stays on its words while others type around them, and leaves with them", () => {
  let state = EditorState.create({ doc: "Bring the rope today.", extensions: [marksField] });
  state = state.update({ effects: setMarks.of([mark(10, 14)]) }).state;
  state = state.update({ changes: { from: 0, insert: "Please. " } }).state;
  assert.deepEqual(painted(state), [[18, 22]]);
  assert.equal(state.sliceDoc(18, 22), "rope");
  state = state.update({ changes: { from: 18, to: 22 } }).state;
  assert.deepEqual(painted(state), []);
});
