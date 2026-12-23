import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const page = readFileSync("src/public-article.ts", "utf8");
const styles = readFileSync("src/styles.css", "utf8") + readFileSync("src/ui.css", "utf8");

test("the article page shows its cover, and says what's public about it", () => {
  assert.match(page, /articleCover\(handle, id\)/);
  assert.match(page, /Public article · not encrypted/);
  assert.match(page, /This article is unavailable\./);
  assert.match(page, /"Try again"/);
  // The cover is asked for by article, never by a file path from the database row.
  assert.match(readFileSync("src/net.ts", "utf8"), /\/social\/covers\/\$\{encodeURIComponent\(handle\)\}\/\$\{encodeURIComponent\(id\)\}/);
});

test("surfaces use the one soft shadow, never the old pair", () => {
  assert.doesNotMatch(styles, /-\dpx -\dpx \d+px var\(--shadow-light\)/);
  assert.doesNotMatch(styles, /inset 0|inset \d+px/);
  assert.match(styles, /box-shadow: var\(--lift\)/);
});
