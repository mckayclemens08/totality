import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { build } from "esbuild";

const { outputFiles } = await build({ entryPoints: ["src/public-article.ts"], bundle: true, write: false, format: "esm", platform: "browser",
  define: { __SUPABASE_URL__: '""', __SUPABASE_KEY__: '""', __BLOB_URL__: '""', __MAIL_URL__: '""' } });
const { byline } = await import("data:text/javascript;base64," + Buffer.from(outputFiles[0].contents).toString("base64"));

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

test("a group's article shows the group's name with the writer's username under it", () => {
  assert.deepEqual(byline({ author: "McKay Clemens", handle: "mckayclemens", group_name: "Trail Crew" }, "6 min read · Dec 24, 2026"),
    { group: "Trail Crew", initials: "TC", under: "by @mckayclemens · 6 min read · Dec 24, 2026" });
  // The username shows whatever the group calls itself.
  assert.equal(byline({ author: "Dana", handle: "dana", group_name: "@mckayclemens" }, "1 min read").under, "by @dana · 1 min read");
  assert.equal(byline({ author: null, handle: "dana", group_name: "Élan and friends" }, "x").initials, "ÉA");
});

test("a person's article reads as before, also from a server that knows nothing of groups", () => {
  assert.deepEqual(byline({ author: "Dana Whitfield", handle: "dana" }, "2 min read"), { line: "Dana Whitfield · 2 min read" });
  for (const none of [null, "", "  ", 7]) {
    assert.deepEqual(byline({ author: null, handle: "dana", group_name: none }, "2 min read"), { line: "dana · 2 min read" });
  }
});

test("the same website reads group pages and individual pages during the publishing rollout", async (t) => {
  const built = await build({ entryPoints: ["src/net.ts"], bundle: true, write: false, format: "esm", platform: "browser",
    define: { __SUPABASE_URL__: '""', __SUPABASE_KEY__: '""', __BLOB_URL__: '""', __MAIL_URL__: '""' } });
  const { publicPage } = await import("data:text/javascript;base64," + Buffer.from(built.outputFiles[0].contents).toString("base64"));
  const row = { title: "Packing", body: "Two ropes.", handle: "walker", published_at: "2026-12-31", updated_at: "2026-12-31" };
  let group_name = null;
  t.mock.method(globalThis, "fetch", async () => Response.json([{ ...row, group_name }]));
  assert.deepEqual(await publicPage("walker/packing"), { ...row, group_name: null });
  group_name = "Trail Crew";
  assert.deepEqual(await publicPage("crew/packing"), { ...row, group_name });
  group_name = 1;
  assert.equal(await publicPage("crew/packing"), undefined);
});
