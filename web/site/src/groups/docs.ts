// Group documents on the website, ported from the iPhone: GroupDocGrants and GroupDocRoomState
// (Sources/TotalityGroups/Model/GroupDocState.swift), GroupDocReplay (Sources/TotalityCore/Modules/GroupDocHosting.swift),
// SharedDocState (Sources/TotalityReader/Sharing/SharedDoc.swift) and, for reading, SharedListState
// (Sources/TotalityTasks/Model/SharedList.swift). Pure functions, tested in Node. The website only reads documents
// and asks for access here; changing who has access stays on the iPhone.
import { binding, ownerOf, OWNER, MANAGE, role as roleOf, type Doc, type Group, type History, type HistoryEvent, type Member, type PowerSettings, type Role } from "./rules";
import { privatePostBody } from "../messages/rules";

export type Access = "noAccess" | "view" | "comment" | "edit";
/** A database holds this many rows; one more would be dropped by every device that reads it. */
export const MAX_ROWS = 2000;
const ACCESS: Access[] = ["noAccess", "view", "comment", "edit"];
export const accessLevel = (a: Access): number | null => ({ noAccess: null, view: 0, comment: 25, edit: 50 })[a];
export const accessLabel = (a: Access): string => ({ edit: "Can edit", comment: "Can comment", view: "View only", noAccess: "No access" })[a];
/** What a power level in a doc room lets you do. */
export const accessFor = (level: number | null): Access => (level === null ? "noAccess" : level >= 50 ? "edit" : level >= 25 ? "comment" : "view");

export const GROUP_DOC_COMMENT = "app.totality.groups.doc.comment";
export const VOID_MESSAGE = "This doc's settings changed outside Totality";
const ROLE_LEVEL: Record<Role, number> = { guest: 10, member: 50, admin: 75, owner: 100 };

// ---------- grants ----------

export interface Grants { roleGrants: Partial<Record<Role, Access>>; userGrants: Record<string, Access> }

const lowerHandle = (h: string) => h.replace(/^@+/u, "").toLowerCase();
/** A number held under a key of its own (never an inherited one such as `constructor`). */
const at = (o: Record<string, number>, k: string): number | undefined => (Object.hasOwn(o, k) && typeof o[k] === "number" ? o[k] : undefined);

/** A `docGrants` post, or null. Role keys are the role's level as text; unknown keys are dropped. */
export function decodeGrants(body: string): Grants | null {
  if (new TextEncoder().encode(body).length > 32_768) return null;
  let raw: { v?: unknown; kind?: unknown; grants?: { roleGrants?: unknown; userGrants?: unknown } };
  try { raw = JSON.parse(body); } catch { return null; }
  if (!raw || raw.v !== 1 || raw.kind !== "docGrants" || !raw.grants || typeof raw.grants !== "object") return null;
  const roleGrants: Partial<Record<Role, Access>> = {};
  const userGrants: Record<string, Access> = {};
  const rg = raw.grants.roleGrants ?? {}, ug = raw.grants.userGrants ?? {};
  if (typeof rg !== "object" || rg === null || typeof ug !== "object" || ug === null) return null;
  for (const [k, v] of Object.entries(rg)) {
    if (!ACCESS.includes(v as Access)) return null;
    const r = (["guest", "member", "admin", "owner"] as Role[]).find((x) => String(ROLE_LEVEL[x]) === k);
    if (r) roleGrants[r] = v as Access;
  }
  for (const [k, v] of Object.entries(ug)) {
    if (!ACCESS.includes(v as Access)) return null;
    userGrants[lowerHandle(k)] = v as Access;
  }
  return { roleGrants, userGrants };
}

export function grantFor(g: Grants, m: Member): Access {
  if (m.role === "owner") return "edit";
  const key = m.username.toLowerCase();
  const explicit = Object.hasOwn(g.userGrants, key) ? g.userGrants[key] : undefined;
  if (explicit) return explicit;
  return g.roleGrants[m.role] ?? (m.role === "admin" ? "edit" : "noAccess");
}

export function expectedLevel(g: Grants, m: Member): number | null {
  if (m.role === "owner") return OWNER;
  const grant = grantFor(g, m);
  const level = accessLevel(grant);
  if (level === null) return null;
  if (m.role === "admin") return grant === "edit" ? MANAGE : level;
  return Math.min(level, 50);
}

// ---------- the replay ----------

export function isPinned(s: PowerSettings, owner: string | null): boolean {
  if (s.usersDefault !== 0 || s.eventsDefault !== 25 || s.stateDefault !== 75 || s.invite !== 75 || s.kick !== 75 || s.ban !== 75 || s.redact !== 75) return false;
  for (const t of ["m.room.join_rules", "m.room.history_visibility", "m.room.name", "m.room.topic", "m.room.encryption", "m.room.tombstone", "m.room.guest_access", "m.room.server_acl", "m.room.power_levels"])
    if (s.events[t] !== 100) return false;
  if (s.events["m.room.encrypted"] !== undefined && s.events["m.room.encrypted"] !== 25) return false;
  for (const [user, level] of Object.entries(s.users)) {
    if (owner && user.toLowerCase() === owner.toLowerCase()) { if (level < 100) return false; }
    else if (level > 75) return false;
  }
  return true;
}

export interface Comment { id: string; target: string | null; author: string; time: number; text: string }
export interface Replay {
  encrypted: boolean; voided: boolean; docID: string | null; complete: boolean; closed: boolean; unreadable: boolean;
  comments: Comment[];
  /** The posts that count, in order, with the levels they were sent at. */
  events: HistoryEvent[];
}

const voided = (docID: string | null): Replay => ({ encrypted: true, voided: true, docID, complete: false, closed: false, unreadable: false, comments: [], events: [] });

function decodeComment(body: string): { target: string | null; text: string } | null {
  if (new TextEncoder().encode(body).length > 32_768) return null;
  let p: { v?: unknown; kind?: unknown; targetID?: unknown; taskID?: unknown; text?: unknown };
  try { p = JSON.parse(body); } catch { return null; }
  if (!p || p.v !== 1 || p.kind !== "comment" || typeof p.text !== "string") return null;
  const text = p.text.trim();
  if (!text || [...text].length > 4000) return null;
  const t = typeof p.targetID === "string" ? p.targetID : typeof p.taskID === "string" ? p.taskID : null;
  return { target: t, text };
}

/** Puts a copy sent in several posts back together, so half of one is never taken for a whole. Mirrors CopyTracker. */
export function copyTracker() {
  const copies = new Map<string, { of: number; parts: Set<number>; clean: boolean }>();
  return {
    sawUnreadable() { for (const c of copies.values()) c.clean = false; },
    /** Whether a part belongs to its copy and hasn't come before. Ask before keeping what it holds. */
    accepts(part: unknown): boolean {
      const p = part as { id?: unknown; part?: unknown; of?: unknown } | null | undefined;
      if (!p || typeof p.id !== "string" || !Number.isInteger(p.part) || !Number.isInteger(p.of)) return false;
      const n = p.part as number, of = p.of as number, seen = copies.get(p.id.toUpperCase());
      return of >= 2 && of <= 1000 && n >= 1 && n <= of && (!seen || (seen.of === of && !seen.parts.has(n)));
    },
    take(part: unknown): "partial" | "whole" | "wholeWithGap" {
      if (part === undefined || part === null) return "whole";
      const p = part as { id?: unknown; part?: unknown; of?: unknown };
      if (typeof p.id !== "string" || !Number.isInteger(p.part) || !Number.isInteger(p.of)) return "partial";
      const n = p.part as number, of = p.of as number, id = p.id.toUpperCase();
      if (of < 2 || of > 1000 || n < 1 || n > of) return "partial";
      const seen = copies.get(id) ?? { of, parts: new Set<number>(), clean: true };
      if (seen.of !== of) return "partial"; // belongs to no copy
      seen.parts.add(n);
      if (seen.parts.size !== of) { copies.set(id, seen); return "partial"; }
      copies.delete(id);
      return seen.clean ? "whole" : "wholeWithGap";
    },
  };
}

const sameID = (a: string, b: string) => a.toLowerCase() === b.toLowerCase();

/** Mirrors GroupDocReplay.replay. */
export function replay(h: History, expectedDocID: string | null, owner: string | null,
  validateSettings: (s: PowerSettings[]) => boolean, validateRoles: (levels: Record<string, number>, current: boolean) => boolean): Replay {
  if (!h.encrypted) return { encrypted: false, voided: false, docID: expectedDocID, complete: false, closed: false, unreadable: false, comments: [], events: [] };
  if (h.touchedPinnedState || !validateSettings(h.powerSettings ?? [])) return voided(expectedDocID);
  for (const [index, ev] of h.events.entries()) {
    if (ev.type !== "roles") continue;
    const synthetic = index === 0 && (h.openingCreators !== undefined || !h.reachedStart);
    if (!synthetic && !validateRoles(ev.levels, false)) return voided(expectedDocID);
  }
  const current: Record<string, number> = {};
  for (const m of h.members) current[m.username] = Math.max(current[m.username] ?? -Infinity, m.level);
  if (h.members.length && !validateRoles(current, true)) return voided(expectedDocID);

  let levels: Record<string, number> = {};
  let gap = !h.reachedStart, unreadable = false, complete = false, closed = false;
  const copies = copyTracker();
  // Between the parts of a copy that closes a gap, others' changes count: the copy was made before them.
  let copying = false;
  const takeCopy = (part: unknown) => {
    const got = copies.take(part);
    if (got === "partial") { copying ||= gap; return; }
    if (got === "whole") gap = false;
    copying = false; complete = true;
  };
  let docID = expectedDocID;
  const comments: Comment[] = [];
  const out: HistoryEvent[] = [];
  const levelOf = (s: string): number | undefined => at(levels, s) ?? Object.entries(levels).find(([k]) => k.toLowerCase() === s.toLowerCase())?.[1];
  const elevated = (ev: HistoryEvent, sender: string, lv: number) => {
    if (lv >= 75 && lv < 100) { out.push({ type: "roles", levels: { ...levels, [sender]: 100 } }, ev, { type: "roles", levels }); }
    else out.push(ev);
  };
  for (const [index, ev] of h.events.entries()) {
    if (ev.type === "roles") {
      if (index === 0) levels = h.openingCreators ?? (!h.reachedStart ? Object.fromEntries(Object.entries(ev.levels).filter(([, v]) => v >= 100)) : ev.levels);
      else levels = ev.levels;
      out.push({ type: "roles", levels });
      continue;
    }
    if (ev.type === "unreadable") { gap = true; unreadable = true; copying = false; copies.sawUnreadable(); out.push(ev); continue; }
    const lv = levelOf(ev.sender);
    if (closed || lv === undefined || lv < 25) continue;
    if (ev.msgtype === GROUP_DOC_COMMENT) {
      const c = gap ? null : decodeComment(ev.body);
      if (c) { comments.push({ id: ev.id ?? "", target: c.target, author: ev.sender, time: ev.time ?? 0, text: c.text }); out.push(ev); }
      continue;
    }
    let env: { kind?: unknown; copy?: unknown; docID?: unknown; list?: { id?: unknown }; task?: { listID?: unknown } };
    try { env = JSON.parse(ev.body); } catch { continue; }
    if (!env || typeof env.kind !== "string") continue;
    const payload = typeof env.docID === "string" ? env.docID : typeof env.list?.id === "string" ? (env.list.id as string) : null;
    switch (env.kind) {
      case "binding": case "docGrants": break;
      case "doc": case "list":
        if (lv < 75 || gap || !payload) break;
        if (docID) { if (!sameID(payload, docID)) break; } else docID = payload;
        complete = true; elevated(ev, ev.sender, lv); break;
      case "close": case "closeList":
        if (lv < 75) break;
        if (docID && typeof env.docID === "string" && !sameID(env.docID, docID)) break;
        closed = true; elevated(ev, ev.sender, lv); break;
      case "snapshot": {
        if (lv < (gap ? 75 : 50) || !payload) break;
        if (docID) { if (!sameID(payload, docID)) break; } else if (lv >= 75) docID = payload; else break;
        takeCopy(env.copy); out.push(ev); break;
      }
      case "blocks": case "title": case "task": case "removeTask":
      case "dbResponse":
        // Anyone who can comment can answer a form; the database checks the form is open.
        if ((gap && !copying) || !docID || (typeof env.docID === "string" && !sameID(env.docID, docID))) break;
        out.push(ev); break;
      case "dbSchema": case "dbRow": case "dbRows": case "dbRemoveRow": case "dbView": case "dbRemoveView": case "dbForm": {
        const isCopy = env.copy !== undefined && env.copy !== null;
        if (lv < (isCopy && gap ? 75 : 50) || (gap && !copying && !isCopy) || !docID) break;
        const p = typeof env.docID === "string" ? env.docID : typeof env.task?.listID === "string" ? (env.task.listID as string) : null;
        if (p && !sameID(p, docID)) break;
        if (isCopy) takeCopy(env.copy);
        out.push(ev); break;
      }
      case "askForCopy": if (lv >= 50) out.push(ev); break;
      case "comment": {
        const c = gap ? null : decodeComment(ev.body);
        if (c) { comments.push({ id: ev.id ?? "", target: c.target, author: ev.sender, time: ev.time ?? 0, text: c.text }); out.push(ev); }
        break;
      }
    }
  }
  return { encrypted: true, voided: false, docID, complete, closed, unreadable, comments, events: out };
}

export interface DocRoomState { binding: "bound" | "notBound" | "unknown"; grants: Grants | null; replay: Replay }

/** Mirrors GroupDocRoomState.reading. */
export function docRoomState(h: History, group: Group, doc: Doc, owner: string | null): DocRoomState {
  const bound = binding(h, group.room, owner, "doc");
  const own = owner?.toLowerCase() ?? null;
  const members = new Map(group.members.map((m) => [m.username.toLowerCase(), m]));
  const opening = (levels: Record<string, number>) => h.openingCreators ?? (h.reachedStart ? levels : Object.fromEntries(Object.entries(levels).filter(([, v]) => v >= OWNER)));

  let grants: Grants | null = null;
  let levels: Record<string, number> = {};
  for (const [index, ev] of h.events.entries()) {
    if (ev.type === "roles") { levels = index === 0 ? opening(ev.levels) : ev.levels; continue; }
    if (ev.type === "unreadable") { grants = null; continue; }
    const lv = at(levels, ev.sender) ?? Object.entries(levels).find(([k]) => k.toLowerCase() === ev.sender.toLowerCase())?.[1] ?? 0;
    const post = lv >= MANAGE ? decodeGrants(ev.body) : null;
    if (!post) continue;
    const touchesAdmin = [...members.values()].some((m) => m.role === "admin" && (expectedLevel(post, m) ?? 0) < MANAGE);
    if (touchesAdmin && lv < OWNER) continue;
    grants = post;
  }

  const allowedHistorical = (ls: Record<string, number>) => {
    const maxHist = group.maxHistoricalLevels;
    for (const [user, level] of Object.entries(ls)) {
      const handle = user.toLowerCase();
      if (handle === own) continue;
      if (level > MANAGE) return false;
      if (Object.keys(maxHist).length) {
        const max = at(maxHist, handle);
        if (max === undefined) return false;
        if (level >= MANAGE && max < MANAGE) return false;
      }
    }
    return true;
  };
  const active = new Set(h.members.map((m) => m.username.toLowerCase()));
  const allowed = (handle: string, level: number) => {
    if (handle === own) return true;
    const m = members.get(handle);
    if (!m) return false;
    if (!doc.restricted) {
      if (m.role === "owner") return true;
      if (m.role === "admin") return level <= MANAGE;
      if (m.role === "member") { const cap = accessLevel((group.docDefault as Access) ?? "edit"); return cap !== null && level <= cap; }
      return false;
    }
    if (grants) { const cap = expectedLevel(grants, m); return cap !== null && level <= cap; }
    return m.role === "admin" && level <= MANAGE;
  };
  const allowedCurrent = (ls: Record<string, number>) => {
    for (const [user, level] of Object.entries(ls)) {
      const handle = user.toLowerCase();
      if (active.size && !active.has(handle)) continue;
      if (!allowed(handle, level)) return false;
    }
    for (const o of h.members) {
      const handle = o.username.toLowerCase();
      const explicit = Object.entries(ls).find(([k]) => k.toLowerCase() === handle)?.[1] ?? 0;
      if (!allowed(handle, Math.max(o.level, explicit))) return false;
    }
    return true;
  };
  const r = replay(h, doc.docID, owner,
    (list) => list.length > 0 && list.every((s, i) => isPinned(s, owner) && allowedHistorical(s.users) && (i < list.length - 1 || allowedCurrent(s.users))),
    (ls, current) => allowedHistorical(ls) && (!current || allowedCurrent(ls)));
  return { binding: bound, grants, replay: r };
}

// ---------- reading a doc ----------

export interface Block { id: string; order: number; text: string; rev: number; deleted: boolean; was?: string }
export interface ReaderDoc { docID: string | null; title: string; blocks: Block[]; complete: boolean; closed: boolean; unreadable: number; emptied: boolean }

/** What a file taken out of a folder's doc leaves in its place. Nothing brings the file back. */
const REMOVED_FILE = "totality-file-removed";

const sharedRole = (level: number): "owner" | "editor" | "commenter" | "viewer" =>
  level >= 100 ? "owner" : level >= 50 ? "editor" : level >= 25 ? "commenter" : "viewer";

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/iu;
/** A post's blocks, or null when any doesn't decode (the iPhone then drops the whole post). Infinite orders are skipped. */
function blocksOf(raw: unknown): Block[] | null {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw)) return null;
  const out: Block[] = [];
  for (const b of raw) {
    if (!b || typeof b !== "object" || typeof b.id !== "string" || !UUID_RE.test(b.id) || typeof b.order !== "number" || typeof b.text !== "string" || !Number.isInteger(b.rev) || typeof b.deleted !== "boolean" || (b.was !== undefined && b.was !== null && typeof b.was !== "string")) return null;
    if (Number.isFinite(b.order)) out.push({ id: b.id.toUpperCase(), order: b.order, text: b.text, rev: b.rev, deleted: b.deleted, ...(typeof b.was === "string" ? { was: b.was } : {}) });
  }
  return out;
}

/** One change: the words `from..<to` of the base became `words`. */
interface WordEdit { from: number; to: number; words: string[] }
const sameWords = (x: string[], y: string[]) => x.length === y.length && x.every((w, i) => w === y[i]);

type Pair = [number, number];

/** The longest run of words both stretches have, counted from the end. */
function longest(a: string[], startA: number, rows: number, b: string[], startB: number, columns: number, pairs: Pair[]) {
  const width = columns + 1, best = new Int32Array((rows + 1) * width);
  for (let i = rows - 1; i >= 0; i--)
    for (let j = columns - 1; j >= 0; j--)
      best[i * width + j] = a[startA + i] === b[startB + j] ? best[(i + 1) * width + j + 1]! + 1 : Math.max(best[(i + 1) * width + j]!, best[i * width + j + 1]!);
  let i = 0, j = 0;
  while (i < rows && j < columns) {
    if (a[startA + i] === b[startB + j]) pairs.push([startA + i++, startB + j++]);
    else if (best[(i + 1) * width + j]! >= best[i * width + j + 1]!) i++;
    else j++;
  }
}

/** The words found once on each side, as many as stand in the same order on both. */
function anchors(a: string[], a0: number, a1: number, b: string[], b0: number, b1: number): Pair[] {
  const once = (words: string[], from: number, to: number) => {
    const place = new Map<string, number>();
    for (let i = from; i < to; i++) place.set(words[i]!, place.has(words[i]!) ? -1 : i);
    return place;
  };
  const inA = once(a, a0, a1), inB = once(b, b0, b1), found: Pair[] = [];
  for (let i = a0; i < a1; i++) {
    const j = inB.get(a[i]!);
    if (inA.get(a[i]!) === i && j !== undefined && j >= 0) found.push([i, j]);
  }
  // The longest rising run of places: `ends[n]` is the pair a run of n + 1 ends with.
  const ends: number[] = [], before: number[] = [];
  for (let k = 0; k < found.length; k++) {
    let low = 0, high = ends.length;
    while (low < high) {
      const middle = (low + high) >> 1;
      if (found[ends[middle]!]![1] < found[k]![1]) low = middle + 1; else high = middle;
    }
    before[k] = low > 0 ? ends[low - 1]! : -1;
    ends[low] = k;
  }
  const out: Pair[] = [];
  for (let k = ends.length ? ends[ends.length - 1]! : -1; k >= 0; k = before[k]!) out.push(found[k]!);
  return out.reverse();
}

/** Adds the words two stretches share, in order. What they start and end with alike is set aside first, so a long
    paragraph costs no more than the part that changed. Too big to compare word by word, it's split at the words that
    appear once on each side. With none it's compared whole up to a larger limit. */
function matchWords(a: string[], a0: number, a1: number, b: string[], b0: number, b1: number, pairs: Pair[]) {
  let alike = 0;
  while (a0 < a1 && b0 < b1 && a[a0] === b[b0]) pairs.push([a0++, b0++]);
  while (a1 > a0 && b1 > b0 && a[a1 - 1] === b[b1 - 1]) { a1--; b1--; alike++; }
  const rows = a1 - a0, columns = b1 - b0;
  if (rows && columns) {
    if (rows * columns <= 1_000_000) longest(a, a0, rows, b, b0, columns, pairs);
    else {
      let i = a0, j = b0;
      const split = anchors(a, a0, a1, b, b0, b1);
      for (const [p, q] of split) { matchWords(a, i, p, b, j, q, pairs); pairs.push([p, q]); i = p + 1; j = q + 1; }
      if (split.length) matchWords(a, i, a1, b, j, b1, pairs);
      else if (rows * columns <= 9_000_000) longest(a, a0, rows, b, b0, columns, pairs);
    }
  }
  for (let k = 0; k < alike; k++) pairs.push([a1 + k, b1 + k]);
}

/** What turns `a` into `b`, in order: everything between the words they share. */
function wordEdits(a: string[], b: string[]): WordEdit[] {
  const pairs: Pair[] = [], out: WordEdit[] = [];
  matchWords(a, 0, a.length, b, 0, b.length, pairs);
  pairs.push([a.length, b.length]);
  let fromA = 0, fromB = 0;
  for (const [i, j] of pairs) {
    if (fromA < i || fromB < j) out.push({ from: fromA, to: i, words: b.slice(fromB, j) });
    fromA = i + 1; fromB = j + 1;
  }
  return out;
}

/** Two people's changes to one paragraph, put together word by word. Mirrors WordMerge step for step. */
export function mergeWords(base: string, mine: string, theirs: string): string {
  if (mine === base || mine === theirs) return theirs;
  if (theirs === base) return mine;
  const words = (s: string) => s.match(/[ \t\n]+|[^ \t\n]+/g) ?? [], space = (w: string) => /^[ \t\n]/.test(w);
  const b = words(base), m = wordEdits(b, words(mine)), t = wordEdits(b, words(theirs));
  const inserts = (e: WordEdit) => e.from === e.to;
  const meet = (x: WordEdit, y: WordEdit) => inserts(x) && inserts(y) ? x.from === y.from
    : inserts(x) ? y.from < x.from && x.from < y.to
    : inserts(y) ? x.from < y.from && y.from < x.to
    : Math.max(x.from, y.from) < Math.min(x.to, y.to);
  const contains = (all: string[], run: string[]) => {
    for (let k = 0; k + run.length <= all.length; k++) if (sameWords(all.slice(k, k + run.length), run)) return true;
    return false;
  };
  /** How many words `first` ends with that `second` starts with. */
  const overlap = (first: string[], second: string[]) => {
    let n = Math.min(first.length, second.length);
    while (n > 0 && !sameWords(first.slice(first.length - n), second.slice(0, n))) n--;
    return n;
  };
  const applied = (edits: WordEdit[], from: number, to: number) => {
    const out: string[] = [];
    let at = from;
    for (const e of edits) { out.push(...b.slice(at, e.from), ...e.words); at = e.to; }
    return [...out, ...b.slice(at, to)];
  };
  const onlyRemoves = (edits: WordEdit[]) => edits.every((e) => !e.words.length);
  const settle = (from: number, to: number, mineHere: WordEdit[], theirsHere: WordEdit[]): string[] => {
    const x = applied(mineHere, from, to), y = applied(theirsHere, from, to);
    if (sameWords(x, y)) return y;
    if (from === to) {
      // The same words added twice, as when a change arrives again, are added once.
      if (contains(x, y)) return x;
      if (contains(y, x)) return y;
      return x.length && y.length && !space(x[x.length - 1]!) && !space(y[0]!) ? [...x, " ", ...y] : [...x, ...y];
    }
    if (!onlyRemoves(theirsHere)) return y;
    // Nobody's new words go because someone else took the old ones away.
    if (!onlyRemoves(mineHere)) return x;
    // Both only took words away: whatever either of them took is gone.
    const gone = [...mineHere, ...theirsHere];
    return b.slice(from, to).filter((_, k) => !gone.some((e) => e.from <= from + k && from + k < e.to));
  };
  /** Words added in front of a change, without the ones that change ends up saying too. The space between them goes along. */
  const droppingEnd = (added: string[], next: string[]) => {
    const n = overlap(added, next);
    if (n) return added.slice(0, added.length - n);
    if (!added.length || !space(added[added.length - 1]!)) return added;
    const core = added.slice(0, -1), said = overlap(core, next);
    return said ? core.slice(0, core.length - said) : added;
  };
  /** The same for words added right after a change. */
  const droppingStart = (added: string[], previous: string[]) => {
    const n = overlap(previous, added);
    if (n) return added.slice(n);
    if (!added.length || !space(added[0]!)) return added;
    const core = added.slice(1), said = overlap(previous, core);
    return said ? core.slice(said) : added;
  };
  const out: string[] = [];
  // `tail` is the last change put in, so words added right after it aren't said twice.
  let tail: string[] = [], at = 0, i = 0, j = 0;
  while (i < m.length || j < t.length) {
    if (i < m.length && j < t.length && meet(m[i]!, t[j]!)) {
      const from = Math.min(m[i]!.from, t[j]!.from), firstMine = i, firstTheirs = j;
      let to = Math.max(m[i++]!.to, t[j++]!.to);
      for (;;) {
        if (i < m.length && m[i]!.from < to) to = Math.max(to, m[i++]!.to);
        else if (j < t.length && t[j]!.from < to) to = Math.max(to, t[j++]!.to);
        else break;
      }
      tail = settle(from, to, m.slice(firstMine, i), t.slice(firstTheirs, j));
      out.push(...b.slice(at, from), ...tail);
      at = to;
    } else {
      // Words added in front of a word go before what became of that word.
      const x = m[i], y = t[j];
      const mineFirst = !y || (x !== undefined && (x.from !== y.from ? x.from < y.from : inserts(x)));
      const e = mineFirst ? m[i++]! : t[j++]!;
      if (at < e.from) tail = [];
      let added = e.words;
      if (inserts(e)) {
        // The other person may have added these too, as part of rewriting the words beside them.
        const other = mineFirst ? t[j] : m[i], own = mineFirst ? m[i] : t[j];
        if (other && other.from === e.from && (!own || own.from >= other.to)) added = droppingEnd(added, other.words);
        added = droppingStart(added, tail);
      }
      out.push(...b.slice(at, e.from), ...added);
      tail = added;
      at = e.to;
    }
  }
  return [...out, ...b.slice(at)].join("");
}

/** Mirrors SharedDocState.build over a replay's posts. */
export function readerDoc(events: HistoryEvent[]): ReaderDoc {
  let roles: Record<string, number> = {};
  let docID: string | null = null, title = "", titleRev = 0, complete = false, closed = false, unreadable = 0;
  const blocks = new Map<string, Block>(), copies = copyTracker();
  const takeTitle = (t: unknown, rev: number, strict: boolean) => {
    if (typeof t !== "string") return;
    if (strict ? rev > titleRev : rev >= titleRev) { title = [...t].slice(0, 300).join(""); titleRev = rev; }
  };
  const take = (incoming: Block[], strict: boolean) => {
    for (const { was, ...sent } of incoming) {
      const cur = blocks.get(sent.id);
      if (cur?.deleted && cur.text === REMOVED_FILE) continue;
      // Written without seeing the latest words: both changes stay.
      const b = !strict && was !== undefined && !sent.deleted && cur && !cur.deleted && cur.text !== was
        ? { ...sent, text: mergeWords(was, cur.text, sent.text), rev: Math.max(sent.rev, cur.rev) } : sent;
      if (cur) {
        const wins = strict ? b.rev > cur.rev : b.rev >= cur.rev;
        if ((!wins && !(b.deleted && b.text === REMOVED_FILE)) || (cur.order === b.order && cur.text === b.text && cur.rev === b.rev && cur.deleted === b.deleted)) continue;
      }
      blocks.set(b.id, b);
    }
  };
  for (const ev of events) {
    if (ev.type === "roles") { roles = ev.levels; continue; }
    if (ev.type === "unreadable") { unreadable++; continue; }
    if (new TextEncoder().encode(ev.body).length > 60_000) continue;
    let p: { v?: unknown; kind?: unknown; copy?: unknown; docID?: unknown; title?: unknown; titleRev?: unknown; blocks?: unknown };
    try { p = JSON.parse(ev.body); } catch { continue; }
    if (!p || typeof p.v !== "number" || p.v < 1 || !["doc", "blocks", "title", "askForCopy", "snapshot", "close"].includes(p.kind as string)) continue;
    if ((p.docID !== undefined && (typeof p.docID !== "string" || !UUID_RE.test(p.docID))) || (p.title !== undefined && typeof p.title !== "string") || (p.titleRev !== undefined && !Number.isInteger(p.titleRev))) continue;
    const incoming = blocksOf(p.blocks);
    if (!incoming) continue;
    const level = at(roles, ev.sender);
    if (level === undefined || closed) continue;
    const r = sharedRole(level), canEdit = r === "owner" || r === "editor";
    const id = typeof p.docID === "string" ? p.docID.toUpperCase() : null;
    const matches = docID === null || id === null || id === docID;
    const rev = (x: unknown, d: number) => (Number.isInteger(x) ? (x as number) : d);
    switch (p.kind) {
      case "doc":
        if (r !== "owner" || docID !== null || !id) break;
        docID = id; takeTitle(p.title, rev(p.titleRev, 1), false); take(incoming, false); complete = true; break;
      case "blocks": if (canEdit && matches) take(incoming, false); break;
      case "title": if (canEdit && matches) takeTitle(p.title, rev(p.titleRev, 0), false); break;
      case "snapshot":
        if (!canEdit || !id || (docID !== null && docID !== id)) break;
        docID = id; takeTitle(p.title, rev(p.titleRev, 0), true); take(incoming, true); if (copies.take(p.copy) !== "partial") complete = true; break;
      case "close": if (r === "owner") closed = true; break;
    }
  }
  const visible = [...blocks.values()].filter((b) => !b.deleted).sort((a, b) => a.order - b.order || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  const emptied = !visible.length && [...blocks.values()].some((b) => b.deleted && b.text === REMOVED_FILE);
  return { docID, title, blocks: visible, complete, closed, unreadable, emptied };
}
export const docTitle = (d: { title: string }) => (d.title.trim() ? d.title : "Untitled");

export interface ListTask { id: string; title: string; done: boolean; assignee: string | null; updatedAt: number }
export interface ReadList { name: string; tasks: ListTask[]; complete: boolean; closed: boolean }

/**
 * A group list for reading. Mirrors SharedListState.build for who may change what. Each task shows its newest
 * copy by `updatedAt` (the iPhone merges field by field; on the website, which only reads, the newest copy stands in).
 */
export function readList(events: HistoryEvent[]): ReadList {
  let roles: Record<string, number> = {};
  let listID: string | null = null, name = "", listUpdated = -Infinity, kind = "project", complete = false, closed = false;
  const tasks = new Map<string, ListTask & { removed: boolean }>(), copies = copyTracker();
  const listOf = (l: unknown) => {
    const x = l as { id?: unknown; name?: unknown; kind?: unknown; updatedAt?: unknown } | null;
    return x && typeof x.id === "string" && typeof x.name === "string" && x.kind !== "smart" ? { id: x.id.toUpperCase(), name: x.name, kind: typeof x.kind === "string" ? x.kind : "project", updatedAt: typeof x.updatedAt === "number" ? x.updatedAt : 0 } : null;
  };
  const taskOf = (t: unknown, assignee: string | null) => {
    const x = t as { id?: unknown; title?: unknown; completedAt?: unknown; updatedAt?: unknown } | null;
    return x && typeof x.id === "string" && typeof x.title === "string"
      ? { id: x.id.toUpperCase(), title: x.title, done: x.completedAt !== undefined && x.completedAt !== null, assignee, updatedAt: typeof x.updatedAt === "number" ? x.updatedAt : 0, removed: false } : null;
  };
  const takeList = (l: ReturnType<typeof listOf>) => {
    if (!l) return false;
    if (listID) { if (l.id !== listID) return false; if (l.updatedAt > listUpdated) { name = l.name; kind = l.kind; listUpdated = l.updatedAt; } }
    else { listID = l.id; name = l.name; kind = l.kind; listUpdated = l.updatedAt; }
    return true;
  };
  for (const ev of events) {
    if (ev.type === "roles") { roles = ev.levels; continue; }
    if (ev.type === "unreadable") continue;
    let p: { v?: unknown; kind?: unknown; copy?: unknown; list?: unknown; task?: unknown; taskID?: unknown; assignment?: { username?: unknown }; snapshotTasks?: unknown };
    try { p = JSON.parse(ev.body); } catch { continue; }
    const level = at(roles, ev.sender);
    if (!p || typeof p.v !== "number" || level === undefined || closed) continue;
    const canEdit = level >= 50;
    switch (p.kind) {
      case "list": if (canEdit && takeList(listOf(p.list))) complete = true; break;
      case "task": {
        if (!canEdit || !listID) break;
        const prev = tasks.get(typeof (p.task as { id?: unknown })?.id === "string" ? ((p.task as { id: string }).id.toUpperCase()) : "");
        const a = typeof p.assignment?.username === "string" ? p.assignment.username : prev?.assignee ?? null;
        const t = taskOf(p.task, a);
        if (!t || prev?.removed) break;
        if (!prev || t.updatedAt >= prev.updatedAt) tasks.set(t.id, t); else if (a !== prev.assignee) tasks.set(t.id, { ...prev, assignee: a });
        break;
      }
      case "removeTask": {
        const id = typeof p.taskID === "string" ? p.taskID.toUpperCase() : "";
        const t = tasks.get(id);
        if (canEdit && t) t.removed = true;
        break;
      }
      case "snapshot": {
        if (!canEdit || !takeList(listOf(p.list))) break;
        for (const s of Array.isArray(p.snapshotTasks) ? p.snapshotTasks : []) {
          const item = s as { task?: unknown; assignee?: unknown; removed?: unknown };
          const t = taskOf(item?.task, typeof item?.assignee === "string" ? item.assignee : null);
          if (!t) continue;
          const prev = tasks.get(t.id);
          if (prev?.removed) continue;
          if (!prev || t.updatedAt >= prev.updatedAt) tasks.set(t.id, { ...t, removed: item.removed === true });
          else if (item.removed === true) prev.removed = true;
        }
        if (copies.take(p.copy) !== "partial") complete = true;
        break;
      }
      case "closeList": if (level >= 100) closed = true; break;
    }
  }
  const shown = name.trim() || (kind === "area" ? "New area" : "New project");
  return { name: shown, tasks: [...tasks.values()].filter((t) => !t.removed).map(({ removed: _r, ...t }) => t), complete, closed };
}

/** Your access to a doc from its room's levels: what the doc room says, never more. */
export function ownAccess(state: DocRoomState, level: number | null): Access {
  if (state.binding !== "bound" || state.replay.voided) return "noAccess";
  return accessFor(level);
}

export const roleLevel = (r: Role) => ROLE_LEVEL[r];
export const roleFromLevel = roleOf;

// ---------- private access requests and historical group-room posts ----------

export async function sendAccessRequest(
  messages: { startChat(owner: string): Promise<string>; send(room: string, body: string, reply: null): Promise<void> },
  group: Group, doc: string, me: string, current: () => Group | undefined | null,
): Promise<void> {
  const owner = ownerOf(group);
  const valid = (g: Group | undefined | null) => g && g.room === group.room && ownerOf(g) === owner
    && g.members.some(m => !m.invited && m.username === me)
    && g.docs.some(d => d.room === doc && d.restricted && !d.pool);
  if (!owner || owner === me || !valid(group)) throw new Error("Access unavailable");
  const chat = await messages.startChat(owner);
  if (!valid(current())) throw new Error("Access changed");
  await messages.send(chat, privatePostBody("Access request", group.room, requestBody(doc)), null);
}


/** A request for view access, as the iPhone writes it (keys sorted). */
export function requestBody(docRoom: string, id: string = crypto.randomUUID().toUpperCase()): string {
  return JSON.stringify({ id, kind: "docAccessRequest", level: "view", room: docRoom, v: 1 });
}

/** Your own open and approved requests, from the group room's last 500 events. Mirrors GroupDocAccessLedger. */
export function ownRequests(h: History, own: string, members: Set<string>): { pending: Set<string>; approved: Set<string> } {
  const first = Math.max(0, h.events.length - 500);
  let levels: Record<string, number> = {};
  const latest = new Map<string, { id: string; room: string; who: string }>();
  const answers = new Map<string, boolean>();
  h.events.forEach((ev, index) => {
    if (ev.type === "roles") {
      const opening = index === 0 ? (h.openingCreators ?? (h.reachedStart ? ev.levels : Object.fromEntries(Object.entries(ev.levels).filter(([, v]) => v >= OWNER)))) : ev.levels;
      levels = {};
      for (const [k, v] of Object.entries(opening)) levels[k.toLowerCase()] = Math.max(levels[k.toLowerCase()] ?? -Infinity, v);
      return;
    }
    if (ev.type !== "post" || index < first || new TextEncoder().encode(ev.body).length > 4096) return;
    let p: { v?: unknown; kind?: unknown; id?: unknown; room?: unknown; level?: unknown; requester?: unknown; approved?: unknown };
    try { p = JSON.parse(ev.body); } catch { return; }
    if (!p || p.v !== 1 || typeof p.id !== "string" || !UUID_RE.test(p.id) || typeof p.room !== "string" || !p.room.startsWith("!")) return;
    const who = ev.sender.toLowerCase(), id = p.id.toUpperCase();
    if (p.kind === "docAccessRequest") {
      if (p.level !== "view" || p.requester !== undefined || p.approved !== undefined || !members.has(who)) return;
      latest.set(`${who}\n${p.room}`, { id, room: p.room, who });
    } else if (p.kind === "docAccessAnswer") {
      if (typeof p.requester !== "string" || typeof p.approved !== "boolean" || (levels[who] ?? 0) < MANAGE) return;
      const req = latest.get(`${p.requester.toLowerCase()}\n${p.room}`);
      if (req && req.id === id) answers.set(id, p.approved);
    }
  });
  const pending = new Set<string>(), approved = new Set<string>();
  for (const r of latest.values()) {
    if (r.who !== own.toLowerCase()) continue;
    const a = answers.get(r.id);
    if (a === undefined) pending.add(r.room); else if (a) approved.add(r.room);
  }
  return { pending, approved };
}

// ---- databases (TotalityTasks' DatabaseState) ----
export interface DbProperty { id: string; name: string; kind: string; options: string[] }
export interface DbRow { id: string; order: number; values: Record<string, string> }
export interface DbFilter { property: string; op: string; value: string }
export interface DbView {
  id: string; name: string; layout: string; filters: DbFilter[]; matchAll: boolean; sort: { property: string; ascending: boolean } | null;
  groupBy: string | null; hideEmptyGroups: boolean; dateProperty: string | null; startProperty: string | null;
}
interface DbForm { id: string; fields: { property: string; required: boolean }[]; defaults: Record<string, string>; accepting: boolean }
export interface ReadDatabase { docID: string; complete: boolean; title: string; properties: DbProperty[]; rows: DbRow[]; views: DbView[] }

const DB_KINDS = new Set(["text", "number", "select", "date", "person", "link", "checkbox"]);
const isID = (x: unknown): x is string => typeof x === "string" && /^[0-9A-Fa-f-]{36}$/.test(x);
const idOrNull = (x: unknown): string | null => (isID(x) ? x.toUpperCase() : null);

function dbView(x: unknown): DbView | null {
  const v = x as Record<string, unknown> | null;
  if (!v || !isID(v.id) || typeof v.name !== "string" || !v.name || v.name.length > 120 || typeof v.layout !== "string") return null;
  const filters: DbFilter[] = [];
  for (const f of Array.isArray(v.filters) ? (v.filters as Record<string, unknown>[]) : []) {
    if (!f || !isID(f.property) || typeof f.op !== "string" || typeof f.value !== "string" || f.value.length > 2000) return null;
    filters.push({ property: f.property.toUpperCase(), op: f.op, value: f.value });
  }
  if (filters.length > 10) return null;
  const s = v.sort as { property?: unknown; ascending?: unknown } | null | undefined;
  return {
    id: v.id.toUpperCase(), name: v.name, layout: v.layout, filters, matchAll: v.matchAll !== false,
    sort: s && isID(s.property) ? { property: s.property.toUpperCase(), ascending: s.ascending !== false } : null,
    groupBy: idOrNull(v.groupBy), hideEmptyGroups: v.hideEmptyGroups === true, dateProperty: idOrNull(v.dateProperty), startProperty: idOrNull(v.startProperty),
  };
}

function dbForm(x: unknown): DbForm | null {
  const f = x as { id?: unknown; title?: unknown; fields?: unknown; defaults?: unknown; accepting?: unknown } | null;
  if (!f || !isID(f.id) || typeof f.title !== "string" || !f.title.trim() || f.title.length > 120 || typeof f.accepting !== "boolean" || !Array.isArray(f.fields) || !f.fields.length || f.fields.length > 40) return null;
  const fields: DbForm["fields"] = [];
  for (const x of f.fields as { property?: unknown; required?: unknown }[]) {
    if (!x || !isID(x.property) || fields.some((q) => sameID(q.property, x.property as string))) return null;
    fields.push({ property: x.property.toUpperCase(), required: x.required === true });
  }
  const defaults: Record<string, string> = Object.create(null);
  for (const [k, v] of Object.entries((f.defaults ?? {}) as Record<string, unknown>)) {
    if (!isID(k) || typeof v !== "string" || v.length > 2000 || fields.some((q) => sameID(q.property, k))) return null;
    defaults[k.toUpperCase()] = v;
  }
  return { id: f.id.toUpperCase(), fields, defaults, accepting: f.accepting };
}

/** The values one answer gives its row, or null when it doesn't fit the form. Mirrors DBForm.row. */
function formValues(form: DbForm, raw: unknown, properties: DbProperty[]): Record<string, string> | null {
  const given: Record<string, string> = Object.create(null), out: Record<string, string> = Object.create(null);
  for (const [k, v] of Object.entries((raw ?? {}) as Record<string, unknown>)) { if (!isID(k) || typeof v !== "string") return null; given[k.toUpperCase()] = v; }
  for (const f of form.fields) {
    const p = properties.find((q) => q.id === f.property);
    if (!p) continue;
    const v = (given[p.id] ?? "").trim();
    if (!v) { if (f.required) return null; continue; }
    const fits = v.length <= 2000 && (p.kind === "select" ? p.options.includes(v) : p.kind === "number" ? Number.isFinite(Number(v))
      : p.kind === "checkbox" ? v === "true" : p.kind === "date" ? /^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/.test(v) : true);
    if (!fits) return null;
    out[p.id] = v;
  }
  for (const [k, v] of Object.entries(form.defaults)) if (properties.some((p) => p.id === k)) out[k] = v;
  return out;
}

function dbSchema(x: unknown): { title: string; properties: DbProperty[]; views: DbView[] } | null {
  const s = x as { title?: unknown; properties?: unknown; views?: unknown } | null;
  if (!s || typeof s.title !== "string" || !s.title || s.title.length > 120 || !Array.isArray(s.properties) || s.properties.length > 40) return null;
  const properties: DbProperty[] = [];
  for (const p of s.properties as { id?: unknown; name?: unknown; kind?: unknown; options?: unknown }[]) {
    if (!p || !isID(p.id) || typeof p.name !== "string" || !p.name || p.name.length > 120 || typeof p.kind !== "string" || !DB_KINDS.has(p.kind)) return null;
    const options = Array.isArray(p.options) ? p.options.filter((o): o is string => typeof o === "string") : [];
    if (properties.some((q) => sameID(q.id, p.id as string))) return null;
    properties.push({ id: (p.id as string).toUpperCase(), name: p.name, kind: p.kind, options });
  }
  return { title: s.title, properties, views: (Array.isArray(s.views) ? s.views : []).slice(0, 30).map(dbView).filter((v): v is DbView => !!v) };
}

function dbRow(x: unknown): DbRow | null {
  const r = x as { id?: unknown; order?: unknown; values?: unknown } | null;
  if (!r || !isID(r.id) || typeof r.order !== "number" || !Number.isFinite(r.order) || !r.values || typeof r.values !== "object") return null;
  const values: Record<string, string> = Object.create(null);
  const entries = Object.entries(r.values as Record<string, unknown>);
  if (entries.length > 40) return null;
  for (const [k, v] of entries) {
    if (!isID(k) || typeof v !== "string" || v.length > 2000) return null;
    values[k.toUpperCase()] = v;
  }
  return { id: (r.id as string).toUpperCase(), order: r.order, values };
}

/** A database from events `replayDoc` already accepted: the latest of each row, in the order rows arrived. */
export function readDatabase(events: HistoryEvent[], reachedStart = true): ReadDatabase {
  type Post = { v?: unknown; copy?: unknown; copied?: unknown; editsOnly?: unknown; kind?: unknown; docID?: unknown; schema?: unknown; rows?: unknown; row?: unknown; rowID?: unknown; formID?: unknown; view?: unknown; viewID?: unknown; form?: unknown; forms?: unknown; values?: unknown };
  let docID: string | null = null, title = "", properties: DbProperty[] = [], views: DbView[] = [], forms: DbForm[] = [], complete = false;
  let rows = new Map<string, DbRow>();
  // A copy is for someone with a gap: for anyone who has read everything it holds nothing new, as in the app.
  let gap = !reachedStart;
  const copies = copyTracker();
  // Copies still arriving are put together to one side, each with what was posted since it was started, so
  // what's shown doesn't change until one is whole. Mirrors DatabaseState.build.
  const arriving = new Map<string, { first: Post; rows: unknown[]; since: Post[] }>();
  // A copy from before copies had IDs: the rows changed since it, which it doesn't cover. Null when none is open.
  let untracked = null as Set<string> | null;
  const copyID = (c: unknown) => { const id = (c as { id?: unknown } | null | undefined)?.id; return typeof id === "string" ? id.toUpperCase() : null; };
  const listOf = (p: Post): unknown[] => p.kind === "dbRow" ? [p.row] : Array.isArray(p.rows) && p.rows.length <= MAX_ROWS ? p.rows : [];
  const add = (r: DbRow | null) => { if (r && (rows.has(r.id) || rows.size < MAX_ROWS)) rows.set(r.id, r); };
  const start = (p: Post, list: unknown[]) => {
    const s = dbSchema(p.schema)!;
    docID = p.docID as string; title = s.title; properties = s.properties; views = s.views; complete = true;
    forms = (Array.isArray(p.forms) ? p.forms : []).slice(0, 10).map(dbForm).filter((f): f is DbForm => !!f);
    rows = new Map();
    for (const x of list) add(dbRow(x));
  };
  const apply = (p: Post) => {
    switch (p.kind) {
      case "doc": {
        const s = dbSchema(p.schema);
        if (s) { docID = p.docID as string; title = s.title; properties = s.properties; views = s.views; complete = true; }
        break;
      }
      case "dbSchema": { const s = complete ? dbSchema(p.schema) : null; if (s) { title = s.title; properties = s.properties; } break; }
      case "dbRow": case "dbRows":
        if (!complete) break;
        for (const x of listOf(p)) {
          const r = dbRow(x);
          // A public-form import never overwrites a row that is already there, matching the app.
          if (r && p.kind === "dbRow" && typeof p.formID === "string" && rows.has(r.id)) continue;
          if (r && p.editsOnly === true && !rows.has(r.id)) continue; // changed after someone deleted it
          add(r);
        }
        break;
      case "dbView": {
        const v = complete ? dbView(p.view) : null, at = v ? views.findIndex((x) => x.id === v.id) : -1;
        if (v && at >= 0) views[at] = v; else if (v && views.length < 30) views.push(v);
        break;
      }
      case "dbRemoveView": { const id = idOrNull(p.viewID); views = views.filter((v) => v.id !== id); break; }
      case "dbForm": {
        const f = complete ? dbForm(p.form) : null, at = f ? forms.findIndex((x) => x.id === f.id) : -1;
        if (f && at >= 0) forms[at] = f; else if (f && forms.length < 10) forms.push(f);
        break;
      }
      case "dbResponse": {
        // An answer only ever adds a row.
        const id = idOrNull(p.rowID), form = forms.find((f) => f.id === idOrNull(p.formID));
        if (!id || !form?.accepting || rows.has(id) || rows.size >= MAX_ROWS) break;
        const values = formValues(form, p.values, properties);
        if (values) rows.set(id, { id, order: Math.max(0, ...[...rows.values()].map((r) => r.order)) + 1, values });
        break;
      }
      case "dbRemoveRow": if (isID(p.rowID)) rows.delete(p.rowID.toUpperCase()); break;
    }
  };
  for (const ev of events) {
    if (ev.type === "unreadable") { gap = true; copies.sawUnreadable(); }
    if (ev.type !== "post") continue;
    let p: Post;
    try { p = JSON.parse(ev.body); } catch { continue; }
    if (!p || p.v !== 1 || !isID(p.docID)) continue;
    if (docID && !sameID(p.docID, docID)) continue;
    const id = copyID(p.copy);
    if (p.kind === "snapshot") {
      untracked = null;
      if (complete && !gap) continue;
      if (!dbSchema(p.schema) || !Array.isArray(p.rows) || p.rows.length > MAX_ROWS) continue;
      if (!id) { start(p, p.rows); untracked = new Set(); gap = false; continue; }
      if (!copies.accepts(p.copy)) continue;
      if (!arriving.has(id)) arriving.set(id, { first: p, rows: [...p.rows], since: [] });
    } else if (p.copied === true) {
      if (!id) {
        for (const x of listOf(p)) { const r = dbRow(x); if (r && untracked?.has(r.id) === false) add(r); }
        continue;
      }
      const copy = arriving.get(id);
      if (!copy || !copies.accepts(p.copy)) continue;
      copy.rows.push(...listOf(p));
    } else {
      for (const copy of arriving.values()) copy.since.push(p);
      if (untracked) for (const x of [{ id: p.rowID }, ...listOf(p)]) { const row = (x as { id?: unknown } | null)?.id; if (isID(row)) untracked.add(row.toUpperCase()); }
      apply(p);
      continue;
    }
    const got = copies.take(p.copy), copy = id ? arriving.get(id) : undefined;
    if (got === "partial" || !id || !copy) continue;
    arriving.delete(id);
    start(copy.first, copy.rows);
    copy.since.forEach(apply);
    // Any other started for the same gap has nothing to add.
    if (got === "whole") { gap = false; arriving.clear(); }
  }
  return { docID: docID ?? "", complete, title, properties, rows: [...rows.values()], views };
}

/** A locked link can show a request or its progress, but never appears in navigation. */
export function listedDoc(row: { status: "open" | "voided" | "noAccess" | "pending" }): boolean {
  return row.status === "open" || row.status === "voided";
}
