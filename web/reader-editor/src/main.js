// The Reader's writing page. Swift owns everything outside the text: it loads a doc in with `load`,
// and runs commands with `command`. This page tells Swift what happened through its one message
// handler: that it's ready, that the text changed (with the text), the counts and outline, and that a
// link or another doc was asked for. It never fetches, stores, or opens anything itself.
import { Annotation, EditorState, Compartment, Transaction } from "@codemirror/state";
import { EditorView, keymap, drawSelection, placeholder } from "@codemirror/view";
import { defaultKeymap, history, historyKeymap, indentWithTab, isolateHistory, undo, redo } from "@codemirror/commands";
import { markdown, markdownLanguage, markdownKeymap } from "@codemirror/lang-markdown";
import { syntaxHighlighting, HighlightStyle } from "@codemirror/language";
import { tags } from "@lezer/highlight";
import { Strikethrough, Subscript, Superscript, Table, TaskList } from "@lezer/markdown";
import { livePreview, setCitationText, refreshCitations, setWikiDocs, setNotePhotos, setTagFollow } from "./livePreview.js";
import { wikiSyntax, wikiInsert, docSet, titleKey } from "./wiki.js";
import { marksField, marksTap, setMarks } from "./marks.js";
import { synced, syncedTools, onSyncedTap, referencedRooms } from "./synced.js";
import { exportModel } from "./exportModel.js";
import { patch, keepingEnd } from "./theirs.js";
import { scholarlySyntax, scholarlyIndex, bibliography, setBibliography, footnotes, labels } from "./scholarly.js";
import { styles, styleOf, styleChange, citedKeys, cleanItems } from "./cite.js";
import { citeprocEngine } from "./citeproc.js";
import apaStyle from "../csl/apa.csl";
import mlaStyle from "../csl/modern-language-association.csl";
import chicagoStyle from "../csl/chicago-author-date.csl";
import locale from "../csl/locales-en-US.xml";

const cslSources = { styles: { apa: apaStyle, mla: mlaStyle, chicago: chicagoStyle }, locale };
import { toggleWrap, setHeading, toggleList, toggleQuote, setLink, formatState, tapped } from "./commands.js";
import {
  outline, countWords, sectionAt, inCode, mentionAt, folding, toggleSection, revealing, focusMode, typewriter, smartPunctuation,
  findSupport, setFind, matches, find,
} from "./tools.js";

/// How long typing has to pause before the text goes to Swift. Swift saves shortly after that.
const SEND_PAUSE = 250;
/// Counts and the outline are worked out over the whole doc, so they wait for a slightly longer pause.
const COUNT_PAUSE = 400;

function post(message) {
  const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.editor;
  if (handler) handler.postMessage(message);
}

// Only the words are coloured differently, and only by weight and the one accent.
const highlight = HighlightStyle.define([
  { tag: tags.monospace, class: "cm-tl-mono" },
  { tag: tags.processingInstruction, class: "cm-tl-symbol" },
  { tag: tags.meta, class: "cm-tl-symbol" },
  { tag: tags.url, class: "cm-tl-symbol" },
  { tag: tags.quote, class: "cm-tl-quote-text" },
]);

// CodeMirror's own theme sets a monospace font. Its selectors outrank a stylesheet's, so this goes
// through its theme instead.
const pageTheme = EditorView.theme({
  "&": { backgroundColor: "transparent" },
  ".cm-scroller": { fontFamily: "inherit", lineHeight: "var(--tl-line)", overflow: "visible" },
  ".cm-content": { fontFamily: "inherit" },
});

const editable = new Compartment();

/// A doc this person can only read: nothing they touch changes it, a link opens on a tap, and words can
/// still be chosen.
const reading = (post) => [
  EditorState.readOnly.of(true),
  EditorState.transactionFilter.of((tr) => (tr.docChanged && !tr.annotation(fromSwift) ? [] : tr)),
  EditorView.contentAttributes.of({ tabindex: "0", "aria-readonly": "true" }),
  EditorView.domEventHandlers({
    click(event, view) {
      const pos = view.posAtCoords({ x: event.clientX, y: event.clientY });
      const url = pos == null ? "" : formatState(view.state.update({ selection: { anchor: pos } }).state).link;
      if (url) post({ type: "open", url });
      return false;
    },
  }),
];
const focusing = new Compartment();
const centring = new Compartment();
const punctuation = new Compartment();
const preview = new Compartment();
let settings = { focus: false, typewriter: false, smartPunctuation: true, serif: false, source: false };
let countTimer = null;
let lastOutline = "";
let library = new Map();
let engine = citeprocEngine(library, cslSources);
let lastBibliography = "";
let view;
let revision = 0;
let sendTimer = null;
/// Marks a change that came from Swift, which already has the text.
const fromSwift = Annotation.define();
let lastState = "";
/// The whole-doc counts and outline only change with the text, so they're worked out once per revision.
let countedRevision = -1;
let docCounts = { headings: [], words: 0, characters: 0 };
let lastStats = "";
/// The revision last handed to Swift, so a pause after `text()` doesn't send the same text again.
let sentRevision = null;
/// The last slash-menu message, so Swift only hears when it changes.
let lastSlash = "";
let lastMention = "";
let photoRange = null;

function sendText() {
  clearTimeout(sendTimer);
  sendTimer = null;
  if (!view || sentRevision === revision) return;
  sentRevision = revision;
  post({ type: "text", revision, text: view.state.doc.toString() });
}

function sendCounts() {
  clearTimeout(countTimer);
  countTimer = null;
  if (!view) return;
  const state = view.state;
  if (countedRevision !== revision) {
    const text = state.doc.toString();
    const headings = outline(state.doc);
    docCounts = { headings, words: countWords(text), characters: text.length };
    countedRevision = revision;
    const targets = [...labels(text).values()].map(({ id, kind, number, caption }) => ({ id, kind, number, caption }));
    const style = styleOf(text);
    const shape = JSON.stringify([headings.map((h) => [h.level, h.text, h.from]), targets, style]);
    if (shape !== lastOutline) {
      lastOutline = shape;
      post({ type: "outline", headings: headings.map(({ level, text, from }) => ({ level, text, from })), labels: targets, style });
    }
    updateBibliography(text);
  }
  // Selection and section counts follow the cursor; the whole-doc counts come from the cache.
  const selected = state.selection.ranges.map((range) => state.sliceDoc(range.from, range.to)).join(" ");
  const section = sectionAt(state, state.selection.main.head, docCounts.headings);
  const counts = {
    words: docCounts.words,
    selection: countWords(selected),
    section: countWords(state.sliceDoc(section.from, section.to)),
    characters: docCounts.characters,
  };
  const shape = JSON.stringify(counts);
  if (shape !== lastStats) {
    lastStats = shape;
    post({ type: "stats", stats: counts });
  }
}

/// Redraws the bibliography under the doc when what's cited, the library or the style changes.
function updateBibliography(text) {
  const style = styleOf(text);
  const entries = engine.bibliography(citedKeys(text), style);
  const shape = JSON.stringify([style, entries]);
  if (shape === lastBibliography) return;
  lastBibliography = shape;
  view.dispatch({ effects: setBibliography.of({ heading: styles[style].heading, entries }) });
}

function useLibrary(items) {
  library = cleanItems(items);
  engine = citeprocEngine(library, cslSources);
  setCitationText((keys, locatorText, narrative) => engine.citation(keys, locatorText, narrative, styleOf(view.state.doc.toString())));
  lastBibliography = "";
  if (view) {
    view.dispatch({ effects: refreshCitations.of(null) });
    updateBibliography(view.state.doc.toString());
  }
  return library.size;
}

/// The next footnote label: one more than the highest number used.
function nextNote(state) {
  const { order, defined } = footnotes(state.doc.toString());
  let highest = 0;
  for (const label of [...order.keys(), ...defined.keys()]) {
    if (/^\d+$/.test(label)) highest = Math.max(highest, Number(label));
  }
  return String(highest + 1);
}

function slug(text) {
  return text.toLowerCase().normalize("NFKD").replace(/[\u0300-\u036f]/g, "").replace(/[^\p{L}\p{N}]+/gu, "-").replace(/^-|-$/g, "").slice(0, 40) || "item";
}

/// Follows a wiki link. A heading in this doc is a jump. Another doc is Swift's to find and open.
function followWiki(target, heading) {
  if (!target) {
    jumpToHeading(heading);
    return;
  }
  post({ type: "wiki", target, heading: heading || "" });
}

/// Moves to the first heading whose words match. False if there's none.
function jumpToHeading(text) {
  if (!view || typeof text !== "string" || !text.trim()) return false;
  const wanted = titleKey(text);
  const heading = outline(view.state.doc).find((h) => titleKey(h.text) === wanted);
  if (!heading) return false;
  return tools.jump(heading.from);
}

function useDocs(titles) {
  setWikiDocs(docSet(titles), followWiki);
  if (view) view.dispatch({ effects: refreshCitations.of(null) });
}

function scheduleCounts() {
  clearTimeout(countTimer);
  countTimer = setTimeout(sendCounts, COUNT_PAUSE);
}

function applySettings() {
  document.documentElement.classList.toggle("tl-serif", Boolean(settings.serif));
  document.documentElement.classList.toggle("tl-typewriter", Boolean(settings.typewriter));
  document.documentElement.classList.toggle("tl-source", Boolean(settings.source));
  if (!view) return;
  view.dispatch({
    effects: [
      focusing.reconfigure(settings.focus ? focusMode : []),
      centring.reconfigure(settings.typewriter ? typewriter : []),
      punctuation.reconfigure(settings.smartPunctuation ? smartPunctuation : []),
      preview.reconfigure(settings.source ? [] : livePreview),
    ],
  });
}

/// Tells Swift when a "/" at the cursor opens, narrows or closes the slash menu.
function sendSlash(info) {
  const message = info
    ? { type: "slash", active: true, query: info.query, from: info.from, to: info.to }
    : { type: "slash", active: false, query: "", from: 0, to: 0 };
  const key = JSON.stringify(message);
  if (key === lastSlash) return;
  lastSlash = key;
  post(message);
}

/// A "/" at the start of a line or after a space, outside code, followed by up to 24 letters.
function slashAt(state) {
  const selection = state.selection.main;
  if (!selection.empty || inCode(state, selection.head)) return null;
  const line = state.doc.lineAt(selection.head);
  const before = state.sliceDoc(line.from, selection.head);
  const match = /(?:^|\s)(\/([A-Za-z0-9_-]{0,24}))$/.exec(before);
  return match ? { query: match[2], from: selection.head - match[1].length, to: selection.head } : null;
}

function checkSlash(state) {
  sendSlash(slashAt(state));
  // Only while the page has the cursor: a note reopening with its saved place doesn't open the picker.
  sendMention(view && view.hasFocus ? mentionAt(state) : null);
}

/// Tells Swift when an "@" at the cursor opens, narrows or closes the mention picker.
function sendMention(info) {
  const message = info
    ? { type: "mention", active: true, query: info.query, from: info.from, to: info.to }
    : { type: "mention", active: false, query: "", from: 0, to: 0 };
  const key = JSON.stringify(message);
  if (key === lastMention) return;
  lastMention = key;
  post(message);
}

function slashOpen() {
  return Boolean(lastSlash) && JSON.parse(lastSlash).active;
}

function sendFormat() {
  const state = JSON.stringify(formatState(view.state));
  if (state === lastState) return;
  lastState = state;
  post({ type: "format", state: JSON.parse(state) });
}

/// Mac shortcuts. On iPhone the same commands come from the bar above the keyboard.
function run(transaction) {
  if (transaction) view.dispatch(transaction);
  return true;
}

const shortcuts = [
  { key: "Escape", run: () => (slashOpen() ? (sendSlash(null), true) : false) },
  { key: "Mod-b", run: (v) => run(v.state.update(toggleWrap(v.state, "**"), { userEvent: "input.format" })) },
  { key: "Mod-i", run: (v) => run(v.state.update(toggleWrap(v.state, "*"), { userEvent: "input.format" })) },
  { key: "Mod-Shift-x", run: (v) => run(v.state.update(toggleWrap(v.state, "~~"), { userEvent: "input.format" })) },
  { key: "Mod-k", run: () => (post({ type: "link", url: formatState(view.state).link }), true) },
  { key: "Mod-Alt-0", run: (v) => run(setHeading(v.state, 0)) },
  { key: "Mod-Alt-1", run: (v) => run(setHeading(v.state, 1)) },
  { key: "Mod-Alt-2", run: (v) => run(setHeading(v.state, 2)) },
  { key: "Mod-Alt-3", run: (v) => run(setHeading(v.state, 3)) },
  { key: "Mod-Shift-8", run: (v) => run(toggleList(v.state, "bullet")) },
  { key: "Mod-Shift-7", run: (v) => run(toggleList(v.state, "numbered")) },
  // Find belongs to Swift's bar, which also takes Command-G for the next match.
  { key: "Mod-f", run: () => (post({ type: "find" }), true) },
  { key: "Mod-g", run: (v) => (find.findNext(v), sendMatches(), true) },
  { key: "Mod-Shift-g", run: (v) => (find.findPrevious(v), sendMatches(), true) },
];

function sendMatches() {
  post({ type: "matches", ...matches(view.state) });
}

/// When the page last got the keyboard.
let focusedAt = 0;

function create(text, options) {
  const state = EditorState.create({
    doc: text,
    extensions: [
      history(),
      drawSelection(),
      EditorView.lineWrapping,
      EditorState.allowMultipleSelections.of(true),
      editable.of(EditorView.editable.of(!options.readOnly)),
      options.readOnly ? reading(post) : [],
      markdown({ base: markdownLanguage, extensions: [Strikethrough, Subscript, Superscript, Table, TaskList, scholarlySyntax, wikiSyntax] }),
      scholarlyIndex,
      bibliography,
      syntaxHighlighting(highlight),
      pageTheme,
      preview.of(settings.source ? [] : livePreview),
      synced,
      marksField,
      marksTap(post),
      folding,
      findSupport,
      focusing.of(settings.focus ? focusMode : []),
      centring.of(settings.typewriter ? typewriter : []),
      punctuation.of(settings.smartPunctuation ? smartPunctuation : []),
      placeholder(options.placeholder || ""),
      keymap.of([...shortcuts, ...markdownKeymap, ...historyKeymap, ...defaultKeymap, indentWithTab]),
      EditorView.contentAttributes.of({ "aria-label": "Doc", autocapitalize: "sentences", spellcheck: "true", autocorrect: "on" }),
      EditorView.updateListener.of((update) => {
        if (update.docChanged) {
          sendRooms(update.state);
          revision += 1;
          if (!update.transactions.some((one) => one.annotation(fromSwift))) {
            post({ type: "changed", revision });
            clearTimeout(sendTimer);
            sendTimer = setTimeout(sendText, SEND_PAUSE);
          }
        }
        if (update.docChanged || update.selectionSet) {
          sendFormat();
          scheduleCounts();
          checkSlash(update.state);
        }
        if (update.selectionSet) schedulePlace();
      }),
      EditorView.domEventHandlers({
        // A link opens with Command on the Mac. A plain click edits it, as in any editor.
        click(event, v) {
          // A tap under the last line writes after it. iOS leaves the cursor at the top there.
          const end = v.coordsAtPos(v.state.doc.length);
          if (end && event.clientY > end.bottom && v.state.selection.main.empty) {
            v.dispatch({ selection: { anchor: v.state.doc.length } });
            v.focus();
            return true;
          }
          // The tap that brings the keyboard up lands at the top of the doc on iOS, wherever it was. The
          // cursor goes where the finger was, at the nearer edge of the word, as every later tap does.
          if (Date.now() - focusedAt < 1000 && v.state.selection.main.empty && !event.metaKey && !event.ctrlKey) {
            const at = tapped(v.state, v.posAtCoords({ x: event.clientX, y: event.clientY }));
            focusedAt = 0;
            if (at !== null && at !== v.state.selection.main.head) v.dispatch({ selection: { anchor: at } });
          }
          if (!(event.metaKey || event.ctrlKey)) return false;
          const pos = v.posAtCoords({ x: event.clientX, y: event.clientY });
          if (pos == null) return false;
          const url = formatState(v.state.update({ selection: { anchor: pos } }).state).link;
          if (!url) return false;
          post({ type: "open", url });
          event.preventDefault();
          return true;
        },
        // Leaving the page is the last chance to send what was typed.
        focus(event, v) {
          focusedAt = Date.now();
          sendMention(mentionAt(v.state));
          return false;
        },
        blur() {
          // The picker belongs to the page while it's being typed in; it comes back with the cursor.
          sendMention(null);
          if (sendTimer) sendText();
          return false;
        },
        // Files dropped on the page would otherwise be read by the browser.
        drop(event) {
          if (event.dataTransfer && event.dataTransfer.files && event.dataTransfer.files.length) {
            event.preventDefault();
            return true;
          }
          return false;
        },
      }),
    ],
  });
  if (view) view.destroy();
  view = new EditorView({ state, parent: document.getElementById("editor") });
  lastRooms = null;
  sendRooms(state);
}

const formatting = {
  bold: (s) => s.update(toggleWrap(s, "**"), { userEvent: "input.format" }),
  italic: (s) => s.update(toggleWrap(s, "*"), { userEvent: "input.format" }),
  strike: (s) => s.update(toggleWrap(s, "~~"), { userEvent: "input.format" }),
  code: (s) => s.update(toggleWrap(s, "`"), { userEvent: "input.format" }),
  heading: (s, level) => setHeading(s, Math.max(0, Math.min(6, Number(level) || 0))),
  bullet: (s) => toggleList(s, "bullet"),
  numbered: (s) => toggleList(s, "numbered"),
  task: (s) => toggleList(s, "task"),
  quote: (s) => toggleQuote(s),
  link: (s, url) => setLink(s, typeof url === "string" ? url : ""),
};

/// Commands that act on the view and answer Swift with a result.
onSyncedTap((room, index) => post({ type: "synced", room, index }));
setTagFollow((tag) => post({ type: "tag", tag }));

/// The rooms the doc refers to, sent when they change, so Swift fetches only those cards.
let lastRooms = null;
function sendRooms(state) {
  const rooms = referencedRooms(state.doc);
  const key = rooms.join("\n");
  if (key === lastRooms) return;
  lastRooms = key;
  post({ type: "syncedRooms", rooms });
}

const tools = {
  ...syncedTools(() => view),
  undo: () => undo(view),
  redo: () => redo(view),
  find: (options) => {
    setFind(view, options && typeof options === "object" ? options : {});
    return matches(view.state);
  },
  findNext: () => (find.findNext(view), matches(view.state)),
  findPrevious: () => (find.findPrevious(view), matches(view.state)),
  replace: () => (find.replaceNext(view), matches(view.state)),
  replaceAll: () => (find.replaceAll(view), matches(view.state)),
  closeFind: () => find.closeSearchPanel(view),
  preparePhotos: (fromSlash) => {
    const range = fromSlash ? slashAt(view.state) : view.state.selection.main;
    photoRange = range ? { from: range.from, to: range.to, revision } : null;
    return photoRange !== null;
  },
  insertPhotos: ({ markdown, photos }) => {
    const range = photoRange;
    photoRange = null;
    if (!range || range.revision !== revision || !markdown) return false;
    const { from, to } = range;
    const before = view.state.sliceDoc(Math.max(0, from - 2), from);
    const after = view.state.sliceDoc(to, Math.min(view.state.doc.length, to + 2));
    const prefix = !before || before.endsWith("\n\n") ? "" : before.endsWith("\n") ? "\n" : "\n\n";
    const suffix = after.startsWith("\n\n") ? "" : after.startsWith("\n") ? "\n" : "\n\n";
    const insert = prefix + markdown + suffix;
    setNotePhotos(photos, true);
    view.dispatch({
      changes: { from, to, insert },
      selection: { anchor: from + prefix.length + markdown.length + 2 },
      annotations: isolateHistory.of("full"),
      effects: refreshCitations.of(null),
      scrollIntoView: true,
      userEvent: "input.photo",
    });
    return { revision, text: view.state.doc.toString() };
  },
  photos: (photos) => {
    setNotePhotos(photos);
    view.dispatch({ effects: refreshCitations.of(null) });
  },
  // Puts the keyboard away on iPhone.
  blur: () => view.contentDOM.blur(),
  /// Puts the cursor and the scroll back where the person left them, without bringing up the keyboard.
  restore: (place) => {
    if (!place || typeof place !== "object") return false;
    const at = Math.max(0, Math.min(Number(place.cursor) || 0, view.state.doc.length));
    view.dispatch({ selection: { anchor: at } });
    const share = Math.max(0, Math.min(1, Number(place.scroll) || 0));
    requestAnimationFrame(() => {
      const page = pageScroller();
      page.scrollTop = share * Math.max(0, page.scrollHeight - (window.innerHeight || 0));
    });
    return true;
  },
  jump: (pos) => {
    const at = Math.max(0, Math.min(Number(pos) || 0, view.state.doc.length));
    view.dispatch({
      effects: [...revealing(view.state, at), EditorView.scrollIntoView(at, { y: "start", yMargin: 24 })],
      selection: { anchor: at },
    });
    return true;
  },
  fold: (pos) => toggleSection(view, Number(pos) || 0),
  /// Turns the cursor's line into a note callout.
  callout: () => {
    const state = view.state;
    const line = state.doc.lineAt(state.selection.main.head);
    const insert = line.text.trim() ? "> [!NOTE]\n> " + line.text : "> [!NOTE]\n> ";
    view.dispatch({ changes: { from: line.from, to: line.to, insert }, selection: { anchor: line.from + insert.length }, scrollIntoView: true, userEvent: "input.format" });
    view.focus();
    return true;
  },
  /// Fences the selection, or opens an empty code block on its own line.
  codeBlock: () => {
    const state = view.state;
    const range = state.selection.main;
    const selected = state.sliceDoc(range.from, range.to);
    if (selected) {
      const insert = "```\n" + selected + "\n```";
      view.dispatch({ changes: { from: range.from, to: range.to, insert }, selection: { anchor: range.from + 4, head: range.from + 4 + selected.length }, scrollIntoView: true, userEvent: "input.format" });
      view.focus();
      return true;
    }
    const line = state.doc.lineAt(range.head);
    const prefix = line.text.trim().length ? "\n" : "";
    const insert = prefix + "```\n\n```";
    const at = prefix ? line.to : line.from;
    view.dispatch({ changes: { from: at, to: line.to, insert }, selection: { anchor: at + prefix.length + 4 }, scrollIntoView: true, userEvent: "input.format" });
    view.focus();
    return true;
  },
  /// A horizontal rule: on an empty line, or after the cursor's line.
  /// An empty table of two columns, on lines of its own, with the cursor in the first cell.
  table: () => {
    const state = view.state;
    const line = state.doc.lineAt(state.selection.main.head);
    const before = line.text.trim() ? "\n\n" : "";
    const from = line.text.trim() ? line.to : line.from;
    const head = "| Column 1 | Column 2 |\n| --- | --- |\n| ";
    view.dispatch({
      changes: { from, to: line.to, insert: before + head + " |  |\n" },
      selection: { anchor: from + before.length + head.length },
      scrollIntoView: true,
      userEvent: "input.format",
    });
    view.focus();
    return true;
  },
  divider: () => {
    const state = view.state;
    const line = state.doc.lineAt(state.selection.main.head);
    if (!line.text.trim()) {
      const insert = "---\n";
      view.dispatch({ changes: { from: line.from, to: line.to, insert }, selection: { anchor: line.from + insert.length }, scrollIntoView: true, userEvent: "input.format" });
      view.focus();
      return true;
    }
    const insert = "\n\n---\n";
    view.dispatch({ changes: { from: line.to, to: line.to, insert }, selection: { anchor: line.to + insert.length }, scrollIntoView: true, userEvent: "input.format" });
    view.focus();
    return true;
  },
  /// Puts a picked mention in place of the typed "@query": `@name`, or `@[Title](totality:…)`, then a space.
  mention: (choice) => {
    if (!choice || typeof choice !== "object") return false;
    const from = Number(choice.from);
    const to = Number(choice.to);
    const text = String(choice.text || "");
    if (!Number.isInteger(from) || !Number.isInteger(to) || from < 0 || to <= from || to > view.state.doc.length) return false;
    // Swift has checked the title's length in characters; this only keeps the shape.
    if (!/^@\[[^\[\]\n]{1,2000}\]\(totality:(?:item|date|person)\/[A-Za-z0-9._\/-]{1,80}\)$/u.test(text)) return false;
    // Only where the "@" is still being typed: if the text moved meanwhile, nothing is replaced.
    const now = mentionAt(view.state);
    if (!now || now.from !== from || now.to !== to || now.query !== String(choice.query ?? now.query)) return false;
    // A space after it, unless punctuation or a space already follows.
    const after = view.state.sliceDoc(to, to + 1);
    const insert = /[\s.,;:!?)\]}"'”’]/u.test(after) ? text : text + " ";
    // Past a space that was already there, so the next word doesn't join the mention.
    const anchor = from + insert.length + (after === " " ? 1 : 0);
    view.dispatch({ changes: { from, to, insert }, selection: { anchor }, userEvent: "input.mention" });
    sendMention(null);
    view.focus();
    return true;
  },
  /// Runs a slash-menu choice: removes the typed "/query", then applies the block it names.
  slashCommand: (choice) => {
    if (!choice || typeof choice !== "object") return false;
    const from = Number(choice.from);
    const to = Number(choice.to);
    const id = String(choice.id || "");
    if (Number.isFinite(from) && Number.isFinite(to) && from >= 0 && to > from && to <= view.state.doc.length) {
      view.dispatch({ changes: { from, to, insert: "" }, selection: { anchor: from }, userEvent: "input.slash" });
    }
    sendSlash(null);
    if (id === "h1" || id === "h2" || id === "h3") {
      const transaction = formatting.heading(view.state, Number(id[1]));
      if (transaction) view.dispatch(transaction);
      view.focus();
      return true;
    }
    if (id === "bullet" || id === "numbered" || id === "task" || id === "quote") {
      const transaction = formatting[id](view.state);
      if (transaction) view.dispatch(transaction);
      view.focus();
      return true;
    }
    if (["callout", "codeBlock", "divider", "table", "footnote"].includes(id)) return tools[id]();
    view.focus();
    return true;
  },
  /// A numbered note: the marker where the cursor is, and its text at the end of the doc.
  footnote: () => {
    const state = view.state;
    const label = nextNote(state);
    const at = state.selection.main.head;
    const text = state.doc.toString();
    const lastLine = state.doc.line(state.doc.lines).text;
    const gap = text.length === 0 ? "" : /^\[\^[^\]]+\]:/.test(lastLine) ? "\n" : text.endsWith("\n") ? "\n" : "\n\n";
    const note = `${gap}[^${label}]: `;
    const marker = `[^${label}]`;
    view.dispatch({
      changes: [{ from: at, insert: marker }, { from: state.doc.length, insert: note }],
      selection: { anchor: state.doc.length + marker.length + note.length },
      scrollIntoView: true,
      userEvent: "input.footnote",
    });
    view.focus();
    return label;
  },
  /// Adds a key to the citation the cursor is in, or starts a new one.
  cite: (key) => {
    if (typeof key !== "string" || !/^[\p{L}\p{N}_][\p{L}\p{N}_:.#$%&\-+?<>~/]*$/u.test(key)) return false;
    const state = view.state;
    const at = state.selection.main.head;
    const line = state.doc.lineAt(at);
    const before = state.sliceDoc(line.from, at);
    const open = before.lastIndexOf("[");
    const close = state.sliceDoc(at, line.to).indexOf("]");
    const inside = open >= 0 && close >= 0 && /@/.test(state.sliceDoc(line.from + open, at + close)) && !before.slice(open).includes("]");
    const change = inside ? { from: at + close, insert: `; @${key}` } : { from: at, to: state.selection.main.to, insert: `[@${key}]` };
    view.dispatch({ changes: change, selection: { anchor: change.from + change.insert.length + (inside ? 1 : 0) }, userEvent: "input.cite" });
    view.focus();
    return true;
  },
  /// A cross-reference to a labelled section, figure or table.
  crossref: (id) => {
    if (typeof id !== "string" || !/^(?:sec|fig|tbl):[\p{L}\p{N}_:.\-]+$/u.test(id)) return false;
    const range = view.state.selection.main;
    const insert = `@${id}`;
    view.dispatch({ changes: { from: range.from, to: range.to, insert }, selection: { anchor: range.from + insert.length }, userEvent: "input.cite" });
    view.focus();
    return true;
  },
  /// Gives the heading or figure at a position a label, unless it has one. Returns the label.
  label: (pos) => {
    const state = view.state;
    const line = state.doc.lineAt(Math.max(0, Math.min(Number(pos) || 0, state.doc.length)));
    const existing = /\{#((?:sec|fig|tbl):[^\s}]+)/u.exec(line.text);
    if (existing) return existing[1];
    const heading = /^#{1,6}\s+(.*)$/.exec(line.text);
    const figure = /!\[([^\]]*)\]\([^)]*\)/.exec(line.text);
    if (!heading && !figure) return "";
    const kind = heading ? "sec" : "fig";
    const taken = labels(state.doc.toString());
    const base = `${kind}:${slug(heading ? heading[1] : figure[1])}`;
    let id = base;
    for (let n = 2; taken.has(id); n++) id = `${base}-${n}`;
    const at = heading ? line.to : line.from + figure.index + figure[0].length;
    view.dispatch({ changes: { from: at, insert: heading ? ` {#${id}}` : `{#${id}}` }, userEvent: "input.label" });
    return id;
  },
  library: (items) => useLibrary(items),
  /// The titles of every doc, so a link to one that doesn't exist yet reads differently.
  docs: (titles) => (useDocs(titles), true),
  marks: (list) => (view.dispatch({ effects: setMarks.of(list) }), true),
  /// A link to another doc where the cursor is. A selection becomes what the link reads as.
  wikilink: (title) => {
    const range = view.state.selection.main;
    const insert = wikiInsert(title, view.state.sliceDoc(range.from, range.to));
    if (!insert) return false;
    view.dispatch({ changes: { from: range.from, to: range.to, insert }, selection: { anchor: range.from + insert.length }, userEvent: "input.link" });
    view.focus();
    return true;
  },
  /// The doc, or the text given (several chapters joined), read for export as plain data.
  exportDoc: (given) => {
    const text = typeof given === "string" ? given : view.state.doc.toString();
    const style = styleOf(text);
    return exportModel(text, {
      citation: (keys, locatorText, narrative) => engine.citation(keys, locatorText, narrative, style),
      bibliography: () => ({ heading: styles[style].heading, entries: engine.bibliography(citedKeys(text), style) }),
    });
  },
  /// Jumps to a heading by its words, for a link that named one.
  goToHeading: (text) => jumpToHeading(text),
  style: (name) => {
    if (!Object.prototype.hasOwnProperty.call(styles, name)) return false;
    view.dispatch({ changes: styleChange(view.state.doc.toString(), name), userEvent: "input.style" });
    return true;
  },
  settings: (next) => {
    if (next && typeof next === "object") {
      for (const key of Object.keys(settings)) {
        if (key in next) settings[key] = Boolean(next[key]);
      }
    }
    applySettings();
    return settings;
  },
};

function pageScroller() {
  return document.scrollingElement || document.documentElement;
}

/// Where the person is, sent a moment after they stop moving, so it isn't sent on every keystroke.
let placeTimer = null;
const PLACE_PAUSE = 1500;
function schedulePlace() {
  clearTimeout(placeTimer);
  placeTimer = setTimeout(sendPlace, PLACE_PAUSE);
}
function sendPlace() {
  placeTimer = null;
  if (!view) return;
  const page = pageScroller();
  const room = Math.max(1, page.scrollHeight - (window.innerHeight || 0));
  post({ type: "place", cursor: view.state.selection.main.head, scroll: Math.max(0, Math.min(1, page.scrollTop / room)) });
}
window.addEventListener("scroll", schedulePlace, { passive: true });

window.totality = Object.freeze({
  /// Replaces the page's doc. `revision` restarts, because Swift only compares within one load.
  load(text, options) {
    revision = 0;
    lastState = "";
    lastOutline = "";
    countedRevision = -1;
    lastStats = "";
    sentRevision = null;
    lastSlash = "";
    lastMention = "";
    photoRange = null;
    setNotePhotos(options && options.photos);
    // CodeMirror can reuse the first widgets, including their original click handler.
    setWikiDocs(docSet(options && options.docs), followWiki);
    create(typeof text === "string" ? text : "", options || {});
    tools.settings(options && options.settings);
    useLibrary(options && options.library);
    sendFormat();
    sendCounts();
  },
  /// Puts in what someone else changed, keeping the cursor and undo. Null when something was typed that Swift
  /// hasn't seen: `expected` is the last revision it has.
  takeTheirs(text, expected) {
    if (!view || revision !== expected || typeof text !== "string") return null;
    const before = view.state.doc.toString();
    const changes = patch(before, keepingEnd(before, text));
    if (changes.length) {
      view.dispatch({ changes, annotations: [fromSwift.of(true), Transaction.addToHistory.of(false)] });
    }
    sentRevision = revision;
    return { revision, text: view.state.doc.toString() };
  },
  /// The current text, for a save that can't wait for the next pause.
  text() {
    if (sendTimer) clearTimeout(sendTimer);
    sendTimer = null;
    sentRevision = revision;
    return { revision, text: view ? view.state.doc.toString() : "" };
  },
  command(name, argument) {
    if (!view) return false;
    if (Object.prototype.hasOwnProperty.call(tools, name)) {
      const result = tools[name](argument);
      if (name === "undo" || name === "redo") view.focus();
      return result === undefined ? true : result;
    }
    if (!Object.prototype.hasOwnProperty.call(formatting, name)) return false;
    const transaction = formatting[name](view.state, argument);
    if (transaction) view.dispatch(transaction);
    view.focus();
    return true;
  },
  setEditable(isEditable) {
    if (view) view.dispatch({ effects: editable.reconfigure(EditorView.editable.of(Boolean(isEditable))) });
  },
  focus() {
    if (view) view.focus();
  },
});

post({ type: "ready" });
