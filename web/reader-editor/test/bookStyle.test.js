import { test } from "node:test";
import assert from "node:assert/strict";
import { bookStyle } from "../src/bookStyle.js";

const dark = { colours: { bg: "#0e0e0f", text: "#f5f5f5" }, dark: true };

test("a book's words have a colour to go with the page behind them", () => {
  assert.match(bookStyle({ colours: { bg: "#ececed", text: "#111111" } }), /html \{[^}]*background: #ececed; color: #111111;/);
  assert.match(bookStyle(dark), /html \{[^}]*background: #0e0e0f; color: #f5f5f5;/);
});

test("in dark mode a book that asks for black text doesn't get it, and in light it keeps its colours", () => {
  assert.match(bookStyle(dark), /body \*[^{]*\{ color: #f5f5f5 !important;/);
  assert.doesNotMatch(bookStyle({ ...dark, dark: false }), /color: [^;]*!important/);
});

test("highlights take the colours the app sends", () => {
  const style = bookStyle({ colours: { "mark-yellow": "#ffee00", markText: "#000000" } });
  assert.match(style, /::highlight\(tl-mark-yellow\) \{ background-color: #ffee00; color: #000000; \}/);
  assert.doesNotMatch(style, /tl-mark-blue/);
});
