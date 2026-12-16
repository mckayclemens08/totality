import { test } from "node:test";
import assert from "node:assert/strict";
import { EditorState, EditorSelection } from "@codemirror/state";
import { markdown } from "@codemirror/lang-markdown";
import { mentionAt } from "../src/tools.js";

const at = (text) => mentionAt(EditorState.create({ doc: text, selection: EditorSelection.cursor(text.length), extensions: [markdown()] }));

test("an @ after a space opens the picker with what follows", () => {
  assert.deepEqual(at("Ask @pri"), { query: "pri", from: 4, to: 8 });
  assert.deepEqual(at("@"), { query: "", from: 0, to: 1 });
});

test("an email address, a finished word or code doesn't", () => {
  assert.equal(at("write to sam@example"), null);
  assert.equal(at("Ask @priya "), null);
  assert.equal(at("`@pri"), null);
});
