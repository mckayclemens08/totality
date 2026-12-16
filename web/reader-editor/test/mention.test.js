import { test } from "node:test";
import assert from "node:assert/strict";
import { EditorState, EditorSelection } from "@codemirror/state";
import { markdown, markdownLanguage } from "@codemirror/lang-markdown";
import { Strikethrough, Subscript, Superscript, Table, TaskList } from "@lezer/markdown";
import { scholarlySyntax } from "../src/scholarly.js";
import { wikiSyntax } from "../src/wiki.js";

// The same parser as the page, so citations and wiki links are read as they are there.
const parser = () => markdown({ base: markdownLanguage, extensions: [Strikethrough, Subscript, Superscript, Table, TaskList, scholarlySyntax, wikiSyntax] });
import { mentionAt } from "../src/tools.js";

const at = (text) => mentionAt(EditorState.create({ doc: text, selection: EditorSelection.cursor(text.length), extensions: [parser()] }));

test("an @ after a space opens the picker with what follows", () => {
  assert.deepEqual(at("Ask @pri"), { query: "pri", from: 4, to: 8 });
  assert.deepEqual(at("@"), { query: "", from: 0, to: 1 });
});

test("quotes and braces start one too, as everywhere else", () => {
  assert.deepEqual(at("“@pri"), { query: "pri", from: 1, to: 5 });
  assert.deepEqual(at("{@pri"), { query: "pri", from: 1, to: 5 });
});

test("the @ of a mention already written doesn't reopen the picker", () => {
  const text = "See @[Plan](totality:item/reader/note/x)";
  const state = EditorState.create({ doc: text, selection: EditorSelection.cursor(5), extensions: [parser()] });
  assert.equal(mentionAt(state), null);
});

test("inside a link it doesn't", () => {
  const text = "[Ask @pri](https://example.com)";
  const state = EditorState.create({ doc: text, selection: EditorSelection.cursor(9), extensions: [parser()] });
  assert.equal(mentionAt(state), null);
});

test("a sentence-ending period after the cursor still lets it open", () => {
  const state = EditorState.create({ doc: "Ask @pri.", selection: EditorSelection.cursor(8), extensions: [parser()] });
  assert.deepEqual(mentionAt(state), { query: "pri", from: 4, to: 8 });
});

test("combining marks keep it open: decomposed accents and Hindi", () => {
  assert.deepEqual(at("Ask @Jose\u0301"), { query: "Jose\u0301", from: 4, to: 10 });
  assert.deepEqual(at("Ask @प्रिया"), { query: "प्रिया", from: 4, to: 11 });
});

test("a citation being typed doesn't open it", () => {
  assert.equal(at("As shown [@smi"), null);
  assert.equal(at("As shown [@smith; @do"), null);
});

test("a period just typed closes it, so a pick never swallows it", () => {
  assert.equal(at("Ask @pri."), null);
});

test("the cursor before the day of a date, or in front matter, doesn't open it", () => {
  const date = EditorState.create({ doc: "Due @dec 18", selection: EditorSelection.cursor(8), extensions: [parser()] });
  assert.equal(mentionAt(date), null);
  const front = EditorState.create({ doc: "---\nauthor: @pri\n---\nText", selection: EditorSelection.cursor(16), extensions: [parser()] });
  assert.equal(mentionAt(front), null);
  const crossRef = EditorState.create({ doc: "See @sec:method", selection: EditorSelection.cursor(8), extensions: [parser()] });
  assert.equal(mentionAt(crossRef), null);
});

test("the cursor inside a word doesn't open the picker", () => {
  const state = EditorState.create({ doc: "Ask @priya", selection: EditorSelection.cursor(8), extensions: [parser()] });
  assert.equal(mentionAt(state), null);
});

test("a date being typed keeps the picker open past one space", () => {
  assert.deepEqual(at("Due @dec 18"), { query: "dec 18", from: 4, to: 11 });
});

test("an email address, a finished word or code doesn't", () => {
  assert.equal(at("write to sam@example"), null);
  // After a space only digits may follow (a date); Swift decides whether the word is a month.
  assert.equal(at("Ask @priya and"), null);
  assert.equal(at("`@pri"), null);
});
