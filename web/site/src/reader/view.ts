import { h } from "../dom";
import * as net from "../net";
import * as vault from "../keystore";
import { fromByteaLiteral, openBlob, OpenFailure } from "../sealed";
import { uuidBytes } from "../pairing/protocol";
import { blobIdFromKey, displayTitle, inLibrary, parseItem, typeName, type ReaderItem } from "./item";
import { isMarkdown, parse, plain, type Block, type Run } from "./markdown";
import { register, registerAction, registerSearch } from "../registry";
import { create as createNote } from "./save";
import { editNote, newDoc } from "./editor";
import { editable, openNoteBody } from "./edit";

export interface Ctx { token: () => Promise<string>; userId: string }
interface Entry { item: ReaderItem; row: net.ObjectRow; raw: Record<string, unknown> }

const dec = new TextDecoder();
const when = (ms: number) => new Date(ms).toLocaleDateString(undefined, { year: "numeric", month: "short", day: "numeric" });
let run = 0;
/** A doc just made with New doc opens straight in the editor. */
let editNext: string | null = null;
export const stopReader = (): void => { run++; };

async function open(purpose: "metadata" | "content", sealed: Uint8Array, id: string): Promise<Uint8Array> {
  return openBlob(sealed, await vault.objectKeyBytes(purpose, uuidBytes(id)), id);
}

async function loadLibrary(ctx: Ctx): Promise<{ entries: Entry[]; unreadable: number }> {
  const rows = await net.listObjects(await ctx.token());
  const entries: Entry[] = [];
  let unreadable = 0;
  for (const row of rows) {
    try {
      if (!row.meta_cipher) throw new OpenFailure("meta");
      const json = dec.decode(await open("metadata", fromByteaLiteral(row.meta_cipher), row.id));
      const item = parseItem(json);
      if (!item || item.id !== row.id) throw new OpenFailure("meta");
      if (inLibrary(item)) entries.push({ item, row, raw: JSON.parse(json) as Record<string, unknown> });
    } catch { unreadable++; }
  }
  entries.sort((a, b) => b.item.updatedAt - a.item.updatedAt);
  return { entries, unreadable };
}

// The Reader lends its notes and files to the Calendar's "Attach from Reader", as ReaderModule.attachable does.
// The journal is private, so it is never offered.
register({ module: "reader", for: ["calendar"], attachable: async (ctx) => (await loadLibrary(ctx)).entries.map(({ item }) => ({
  module: "reader", kind: item.kind === "note" ? "note" : "file", id: item.id.toUpperCase(), keyRef: `crk:${item.id}`, preview: { title: displayTitle(item) },
})) });

// The command bar searches the library's titles here, in this browser, and can start a note with a title.
// The journal is left out, as everywhere outside the Reader.
registerSearch({ module: "reader", list: async (ctx) => (await loadLibrary(ctx)).entries.map(({ item }) => ({
  title: displayTitle(item), detail: `Reader · ${typeName(item)}`, href: `#/reader/${item.id.toLowerCase()}`,
})) });
registerAction({
  label: (q) => `Create note “${q}”`,
  run: async (ctx, q) => `#/reader/${String((await createNote(ctx, q)).raw.id).toLowerCase()}`,
});

// ---- drawing a note: elements built from the tree with textContent only ----

function runNode(doc: Document, r: Run): Node {
  let node: Node = doc.createTextNode(r.text);
  const wrap = (tag: string, to?: (e: HTMLElement) => void) => { const e = doc.createElement(tag); to?.(e); e.append(node); node = e; };
  if (r.code) wrap("code");
  if (r.bold) wrap("strong");
  if (r.italic) wrap("em");
  if (r.href) wrap("a", (a) => { a.setAttribute("href", r.href!); a.setAttribute("rel", "noopener noreferrer nofollow"); a.setAttribute("target", "_blank"); });
  return node;
}
const runs = (doc: Document, parent: Element, rs: Run[]) => { for (const r of rs) parent.append(runNode(doc, r)); };

export function drawBlocks(doc: Document, into: Element, blocks: Block[]): void {
  for (const b of blocks) {
    if (b.t === "h") { const e = doc.createElement(`h${b.level}`); runs(doc, e, b.runs); into.append(e); }
    else if (b.t === "p") { const e = doc.createElement("p"); runs(doc, e, b.runs); into.append(e); }
    else if (b.t === "code") { const pre = doc.createElement("pre"); const c = doc.createElement("code"); c.textContent = b.text; pre.append(c); into.append(pre); }
    else { const list = doc.createElement(b.t); for (const it of b.items) { const li = doc.createElement("li"); runs(doc, li, it); list.append(li); } into.append(list); }
  }
}

/** A frame that can run no script and sends no request of its own. The page fills it in; nothing in the
 *  note is ever parsed as HTML, and the frame has no way to reach the page's key or session. */
export function noteFrame(blocks: Block[]): HTMLIFrameElement {
  const frame = h("iframe", { class: "note-frame", sandbox: "allow-same-origin", title: "Note", referrerpolicy: "no-referrer" });
  frame.addEventListener("load", () => {
    const doc = frame.contentDocument;
    if (!doc) return;
    const sheet = document.querySelector('link[rel="stylesheet"]');
    if (sheet) doc.head.append(sheet.cloneNode(true));
    doc.body.className = "doc";
    drawBlocks(doc, doc.body, blocks);
  });
  return frame;
}

function message(text: string): HTMLElement { return h("p", { class: "status" }, text); }

async function showItem(ctx: Ctx, entry: Entry, pane: HTMLElement, mine: number): Promise<void> {
  const { item, row } = entry;
  const head = h("div", {}, h("div", { class: "sub" }, `${typeName(item)} · ${when(item.updatedAt)}`), h("h2", { class: "doc-title" }, displayTitle(item)));
  pane.replaceChildren(head, message("Opening…"));
  if (item.kind !== "note") { pane.replaceChildren(head, message("Files open on your iPhone for now. PDFs and books come to the website next.")); return; }
  const blob = blobIdFromKey(row.storage_key, ctx.userId);
  if (!blob) { pane.replaceChildren(head, message("This one hasn't finished moving to your sealed storage. Open it once on your iPhone.")); return; }
  try {
    const sealed = await net.getBlob(await ctx.token(), blob);
    if (mine !== run) return;
    if (!sealed) { pane.replaceChildren(head, message("This note's text isn't on the server yet. Let your iPhone finish syncing.")); return; }
    const { text, photos } = openNoteBody(dec.decode(await open("content", sealed, row.id)));
    if (mine !== run) return;
    const frame = noteFrame(isMarkdown(item.mime) ? parse(text) : plain(text));
    const hash = entry.row.content_hash?.startsWith("\\x") ? entry.row.content_hash.slice(2) : null;
    const edit = editable(entry.raw)
      ? h("button", { type: "button", class: "small-btn", onclick: () => editNote(ctx, pane, { raw: entry.raw, hash, storageKey: row.storage_key, photos }, text) }, "Edit")
      : h("p", { class: "sub" }, "To edit this doc here, open it once in the iPhone's editor. That turns it into the editor's format and keeps the original.");
    pane.replaceChildren(head, h("div", { class: "editor-foot" }, edit), frame);
    if (editNext === row.id) { editNext = null; (edit as HTMLElement).click(); }
  } catch (e) {
    if (mine !== run) return;
    pane.replaceChildren(head, message(e instanceof OpenFailure ? "This note didn't open with your key, so it was left alone." : "Couldn't load this note. Check your connection."));
  }
}

export async function showReader(into: HTMLElement, ctx: Ctx, selected: string | null): Promise<void> {
  const mine = ++run;
  const list = h("section", { class: "panel library" }, h("div", { class: "panel-title" }, "Library"), message("Opening your library…"));
  const pane = h("section", { class: "panel reading" }, message("Pick something from your library."));
  const status = h("span", { class: "save-status", role: "status", "aria-live": "polite" });
  const add = h("button", { type: "button", class: "small-btn", onclick: async () => {
    add.disabled = true;
    const id = await newDoc(ctx, status);
    add.disabled = false;
    if (id) { editNext = id; location.hash = `#/reader/${id}`; if (selected === id) void showReader(into, ctx, id); }
  } }, "+ New doc");
  into.replaceChildren(h("div", { class: "page-head tasks-head" }, h("h1", {}, "Reader"), status, h("span", { class: "grow" }), add), h("div", { class: "reader" }, list, pane));
  let lib: Awaited<ReturnType<typeof loadLibrary>>;
  try { lib = await loadLibrary(ctx); } catch (e) {
    if (mine !== run) return;
    list.replaceChildren(h("div", { class: "panel-title" }, "Library"), message(e instanceof vault.LockedError || (e instanceof Error && e.message === "locked") ? "Locked." : "Couldn't load your library. Check your connection."));
    return;
  }
  if (mine !== run) return;
  const pick = (id: string) => { location.hash = `#/reader/${id}`; };
  const rows = lib.entries.map((e) => {
    const b = h("button", { type: "button", class: "item" + (e.item.id === selected ? " on" : ""), onclick: () => pick(e.item.id) },
      h("div", { class: "item-title" }, displayTitle(e.item)), h("div", { class: "sub" }, `${typeName(e.item)} · ${when(e.item.updatedAt)}`));
    return b;
  });
  list.replaceChildren(h("div", { class: "panel-title" }, "Library"),
    ...(rows.length ? rows : [message("Nothing here yet. Start a doc with New doc, or add files on your iPhone.")]),
    ...(lib.unreadable ? [h("p", { class: "sub" }, `${lib.unreadable} item${lib.unreadable === 1 ? "" : "s"} didn't open with your key and ${lib.unreadable === 1 ? "is" : "are"} hidden.`)] : []));
  const entry = lib.entries.find((e) => e.item.id === selected);
  if (entry) await showItem(ctx, entry, pane, mine);
}
