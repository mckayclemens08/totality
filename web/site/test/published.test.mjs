import { test } from "node:test";
import assert from "node:assert/strict";
import { build } from "esbuild";

await build({ entryPoints: ["src/published/logic.ts"], outfile: "dist-test/published/logic.mjs", format: "esm", bundle: true, platform: "neutral", logLevel: "silent" });
const P = await import("../dist-test/published/logic.mjs");

test("only well-formed page and form paths match", () => {
  assert.deepEqual(P.route("/p/Kiln-Club/field-notes"), { kind: "page", slug: "kiln-club/field-notes" });
  assert.deepEqual(P.route("/f/kiln-club/sign-up/"), { kind: "form", slug: "kiln-club/sign-up" });
  for (const bad of ["/p/kiln-club", "/p/a/b/c", "/p/a--b/c", "/x/a/b", "/p/a/b?x", "/p/../b"]) assert.equal(P.route(bad), undefined, bad);
});

test("questions from the server are checked before use", () => {
  const good = { id: "1", name: "Name", kind: "text", required: true, options: [] };
  assert.deepEqual(P.questions([good, { id: 2 }, null, { ...good, options: [1] }]), [good]);
  assert.deepEqual(P.questions("nope"), []);
});

test("answers are trimmed, empties dropped, and missing required ones named", () => {
  const qs = [
    { id: "a", name: "Name", kind: "text", required: true, options: [] },
    { id: "b", name: "Bringing a guest", kind: "checkbox", required: false, options: [] },
    { id: "c", name: "Notes", kind: "text", required: false, options: [] },
  ];
  assert.deepEqual(P.answers(qs, { a: "  Rosa ", b: true, c: "  " }), { answers: { a: "Rosa", b: "true" }, missing: [] });
  assert.deepEqual(P.answers(qs, { b: false }).missing, ["Name"]);
});

test("every server result has a message", () => {
  for (const r of ["sent", "closed", "busy", "invalid", "other"]) assert.ok(P.submitMessage(r).length > 5);
});

test("closed links use the same message before and after submission", () => {
  assert.equal(P.submitMessage("closed"), "This form is closed");
});
