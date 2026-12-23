import { test } from "node:test";
import assert from "node:assert/strict";
import { EditorState } from "@codemirror/state";
import { patch, keepingEnd } from "../src/theirs.js";

const apply = (before, after, cursor = 0) => {
  const state = EditorState.create({ doc: before, selection: { anchor: cursor } });
  const next = state.update({ changes: patch(before, after) }).state;
  return { text: next.doc.toString(), cursor: next.selection.main.head };
};

test("someone else's paragraph changes and the cursor stays where it was", () => {
  const before = "Bring the stove\n\nRope is in my car\n\nLeave at six";
  const after = "Bring the stove and matches\n\nRope is in my car\n\nLeave at seven sharp";
  const at = before.indexOf(" is in");
  const done = apply(before, after, at);
  assert.equal(done.text, after);
  assert.equal(done.cursor, after.indexOf(" is in"));
  assert.equal(patch(before, after).length, 2);
});

test("paragraphs added, taken out and moved all arrive", () => {
  const cases = [
    ["", "One"], ["One", ""], ["One", "One\n\nTwo"], ["One\n\nTwo\n\nThree", "Two"], ["A\n\nB\n\nC", "C\n\nA\n\nB"],
    ["A\n\nB", "Zero\n\nA\n\nB"], ["A\n\n\n\nB", "A\n\nB"], ["I like 🥾", "I like 🥐"], ["🥾", "🥾🥾"], ["Same", "Same"],
  ];
  for (const [before, after] of cases) assert.equal(apply(before, after).text, after, JSON.stringify([before, after]));
});

test("any two docs come out right", () => {
  let seed = 7;
  const random = (n) => (seed = (seed * 48271) % 2147483647) % n;
  const doc = () => Array.from({ length: random(12) }, () => ["stove", "rope", "", "tent 🏕️", "map"][random(5)]).join("\n");
  for (let i = 0; i < 500; i += 1) {
    const before = doc(), after = doc();
    assert.equal(apply(before, after).text, after, JSON.stringify([before, after]));
  }
});

test("a new line someone is about to write on is kept", () => {
  assert.equal(keepingEnd("One\n\n", "One and more"), "One and more\n\n");
  assert.equal(keepingEnd("One", "One\n\nTwo"), "One\n\nTwo");
});
