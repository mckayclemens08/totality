// Synced blocks in a group doc (databases mockup screens 17–19). A reference is a fenced block naming the
// source doc's room. It stays in the text, so saving keeps its block, but the page shows it as a card with
// the source's text, which Swift supplies and refreshes. The fence itself can't be edited, only removed
// whole; Swift changes it (unlink) through `replaceSynced`.
import { EditorState, StateEffect, StateField, RangeSetBuilder, Transaction } from "@codemirror/state";
import { Decoration, EditorView, WidgetType } from "@codemirror/view";

export const referencePattern = /^```totality-synced\n(![^\s`]{1,254})\n```$/;

export function reference(room) {
  return "```totality-synced\n" + room + "\n```";
}

const blank = (doc, number) => number < 1 || number > doc.lines || doc.line(number).text.trim() === "";

/// Each reference in the text: where it starts and ends, and its room. A reference is exactly three lines with
/// a blank line (or the doc's edge) on each side, the way saving splits blocks, so a card is always a block.
export function findReferences(doc) {
  const found = [];
  for (let number = 1; number + 2 <= doc.lines; number++) {
    const open = doc.line(number);
    if (open.text !== "```totality-synced") continue;
    const room = doc.line(number + 1);
    const close = doc.line(number + 2);
    if (close.text !== "```" || !/^![^\s`]{1,254}$/.test(room.text)) continue;
    if (!blank(doc, number - 1) || !blank(doc, number + 3)) continue;
    found.push({ from: open.from, to: close.to, room: room.text });
    number += 2;
  }
  return found;
}

/// The rooms referenced, in order, each once: what Swift fetches cards for.
export function referencedRooms(doc) {
  return [...new Set(findReferences(doc).map((ref) => ref.room))];
}

/// What Swift says about each source: { name, text, state: "ready" | "unavailable" | "deleted" | "loading" }.
export const setSyncedInfo = StateEffect.define();
const info = StateField.define({
  create: () => ({}),
  update(value, transaction) {
    for (const effect of transaction.effects) if (effect.is(setSyncedInfo)) value = effect.value || {};
    return value;
  },
});

let openSynced = (room, index) => {};
export function onSyncedTap(handler) {
  openSynced = handler;
}

class SyncedWidget extends WidgetType {
  constructor(room, index, details) {
    super();
    this.room = room;
    this.index = index;
    this.details = details || { state: "loading" };
  }
  eq(other) {
    return other.room === this.room && other.index === this.index && JSON.stringify(other.details) === JSON.stringify(this.details);
  }
  toDOM() {
    const card = document.createElement("div");
    card.className = "cm-tl-synced";
    card.setAttribute("role", "button");
    card.tabIndex = 0;
    const head = document.createElement("div");
    head.className = "cm-tl-synced-head";
    const state = this.details.state;
    head.textContent = state === "ready" ? `⟲ ${this.details.name || "Synced block"}`
      : state === "deleted" ? "⟲ Synced block deleted" : state === "unavailable" ? "⟲ Block unavailable" : "⟲ Synced block";
    card.append(head);
    if (state === "ready") {
      const body = document.createElement("div");
      body.className = "cm-tl-synced-body";
      body.textContent = this.details.text || "";
      card.append(body);
    }
    card.setAttribute("aria-label", head.textContent.replace("⟲ ", ""));
    const tap = (event) => {
      event.preventDefault();
      openSynced(this.room, this.index);
    };
    card.addEventListener("mousedown", (event) => event.preventDefault());
    card.addEventListener("click", tap);
    card.addEventListener("keydown", (event) => { if (event.key === "Enter" || event.key === " ") tap(event); });
    return card;
  }
  ignoreEvent() {
    return true;
  }
}

function build(state) {
  const builder = new RangeSetBuilder();
  const known = state.field(info);
  const seen = {};
  for (const ref of findReferences(state.doc)) {
    // Which copy of this block it is, so unlinking acts on the one tapped.
    const index = seen[ref.room] = (seen[ref.room] ?? -1) + 1;
    builder.add(ref.from, ref.to, Decoration.replace({ widget: new SyncedWidget(ref.room, index, known[ref.room]), block: true }));
  }
  return builder.finish();
}

const cards = StateField.define({
  create: build,
  update(value, transaction) {
    if (transaction.docChanged || transaction.effects.some((effect) => effect.is(setSyncedInfo))) return build(transaction.state);
    return value;
  },
  provide: (field) => [EditorView.decorations.from(field), EditorView.atomicRanges.of((view) => view.state.field(field))],
});

/// A change may remove a reference whole, but never edit inside one or break the blank lines that keep it a
/// block of its own. Typing or pasting at a card's edge goes into a new paragraph beside it. Swift's own
/// changes are marked and pass.
export const keepReferences = EditorState.transactionFilter.of((transaction) => {
  if (!transaction.docChanged || transaction.isUserEvent("synced")) return transaction;
  const refs = findReferences(transaction.startState.doc);
  if (!refs.length) return transaction;
  let inside = false;
  let removed = 0;
  const changes = [];
  transaction.changes.iterChanges((fromA, toA, fromB, toB, inserted) => {
    changes.push({ fromA, toA, text: inserted.toString() });
    for (const ref of refs) {
      if (fromA <= ref.from && toA >= ref.to) removed += 1;
      else if (fromA < ref.to && toA > ref.from) inside = true;
      else if (fromA === toA && fromA > ref.from && fromA < ref.to) inside = true;
    }
  });
  if (inside) return [];
  // Typing or pasting at a card's edge: put it in its own paragraph instead.
  if (changes.length === 1 && changes[0].fromA === changes[0].toA && changes[0].text) {
    const { fromA: at, text } = changes[0];
    const edge = refs.find((ref) => ref.from === at || ref.to === at);
    if (edge) {
      const after = at === edge.to;
      const glue = after ? (text.startsWith("\n\n") ? "" : text.startsWith("\n") ? "\n" : "\n\n")
        : (text.endsWith("\n\n") ? "" : text.endsWith("\n") ? "\n" : "\n\n");
      const insert = after ? glue + text : text + glue;
      const cursor = after ? at + insert.length : at + text.length;
      return { changes: { from: at, insert }, selection: { anchor: cursor },
               annotations: Transaction.userEvent.of(transaction.annotation(Transaction.userEvent) || "input"), scrollIntoView: true };
    }
  }
  // Nothing may turn a card back into plain text except removing it whole.
  if (findReferences(transaction.newDoc).length < refs.length - removed) return [];
  return transaction;
});

export const synced = [info, cards, keepReferences];

/// The text to insert a reference at `from`–`to`, as its own paragraph.
export function referenceInsert(doc, from, to, room) {
  const before = doc.sliceString(Math.max(0, from - 2), from);
  const after = doc.sliceString(to, Math.min(doc.length, to + 2));
  const prefix = !before || before.endsWith("\n\n") ? "" : before.endsWith("\n") ? "\n" : "\n\n";
  const suffix = after.startsWith("\n\n") ? "" : after.startsWith("\n") ? "\n" : "\n\n";
  return prefix + reference(room) + suffix;
}

/// Commands Swift runs. Each returns whether it did anything.
export function syncedTools(getView) {
  return {
    syncedInfo: (value) => {
      const view = getView();
      if (!view || !value || typeof value !== "object") return false;
      view.dispatch({ effects: setSyncedInfo.of(value) });
      return true;
    },
    /// The selected text and where it is, for making a block from it.
    selection: () => {
      const view = getView();
      if (!view) return null;
      let { from, to } = view.state.selection.main;
      // A page that can't be typed in may not have heard of the words chosen on it, so the page itself is asked.
      const chosen = view.state.readOnly && window.getSelection();
      if (chosen && !chosen.isCollapsed && chosen.rangeCount) {
        const range = chosen.getRangeAt(0);
        if (view.contentDOM.contains(range.startContainer) && view.contentDOM.contains(range.endContainer)) {
          from = view.posAtDOM(range.startContainer, range.startOffset);
          to = view.posAtDOM(range.endContainer, range.endOffset);
        }
      }
      if (from === to) return null;
      if (findReferences(view.state.doc).some((ref) => from < ref.to && to > ref.from)) return null;
      return { from, to, text: view.state.sliceDoc(from, to) };
    },
    /// Puts a reference in place of `from`–`to` (an empty range inserts at the cursor), if the text there
    /// is still `expected`.
    placeSynced: ({ room, from, to, expected } = {}) => {
      const view = getView();
      if (!view || typeof room !== "string" || !/^![^\s`]{1,254}$/.test(room)) return false;
      const doc = view.state.doc;
      const start = typeof from === "number" ? from : view.state.selection.main.head;
      const end = typeof to === "number" ? to : start;
      if (start < 0 || end > doc.length || start > end) return false;
      if (typeof expected === "string" && doc.sliceString(start, end) !== expected) return false;
      const insert = referenceInsert(doc, start, end, room);
      view.dispatch({ changes: { from: start, to: end, insert }, userEvent: "synced.place", scrollIntoView: true });
      return true;
    },
    /// Swaps one reference to `room`, the `index`th copy, for plain `text` (unlink), or removes it when `text`
    /// is empty.
    replaceSynced: ({ room, index, text } = {}) => {
      const view = getView();
      if (!view || typeof room !== "string" || typeof text !== "string") return false;
      const ref = findReferences(view.state.doc).filter((r) => r.room === room)[Number.isInteger(index) ? index : 0];
      if (!ref) return false;
      view.dispatch({ changes: { from: ref.from, to: ref.to, insert: text }, userEvent: "synced.unlink" });
      return true;
    },
  };
}
