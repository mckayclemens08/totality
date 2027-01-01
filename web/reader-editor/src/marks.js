// A person's highlights and comments on the words of a doc. They're kept by the app beside the doc, never in
// its text: Swift finds where each one's words are now and says so, and this only paints them. Between two
// such answers they move with the words as anyone types.
import { StateEffect, StateField } from "@codemirror/state";
import { Decoration, EditorView } from "@codemirror/view";

export const maxMarks = 2000;
const colour = /^(#[0-9a-fA-F]{3,8}|rgba?\([0-9., %]+\))$/;

/// The ranges to paint, in order. Anything that isn't a sensible range in a doc `length` long is left out.
export function markRanges(list, length) {
  if (!Array.isArray(list)) return [];
  return list.slice(0, maxMarks).filter((mark) => mark && Number.isInteger(mark.from) && Number.isInteger(mark.to)
    && mark.from >= 0 && mark.to > mark.from && mark.to <= length
    && typeof mark.id === "string" && typeof mark.color === "string" && colour.test(mark.color))
    .sort((a, b) => a.from - b.from || a.to - b.to);
}

export const setMarks = StateEffect.define();

const paint = (mark) => Decoration.mark({
  class: mark.comment ? "cm-tl-mark cm-tl-mark-comment" : "cm-tl-mark",
  attributes: { style: `--tl-mark:${mark.color}`, "data-mark": mark.id },
}).range(mark.from, mark.to);

export const marksField = StateField.define({
  create: () => Decoration.none,
  update(painted, transaction) {
    let next = painted.map(transaction.changes);
    for (const effect of transaction.effects) {
      if (effect.is(setMarks)) next = Decoration.set(markRanges(effect.value, transaction.state.doc.length).map(paint), true);
    }
    return next;
  },
  provide: (field) => EditorView.decorations.from(field),
});

/// A tap on a comment's words opens it. The cursor still goes where the tap was.
export const marksTap = (post) => EditorView.domEventHandlers({
  click(event) {
    const hit = event.target instanceof Element && event.target.closest(".cm-tl-mark-comment");
    if (hit) post({ type: "mark", id: hit.getAttribute("data-mark") });
    return false;
  },
});
