// Group documents on the website, ported from the iPhone: GroupDocGrants and GroupDocRoomState
// (Sources/TotalityGroups/Model/GroupDocState.swift), GroupDocReplay (Sources/TotalityCore/Modules/GroupDocHosting.swift),
// SharedDocState (Sources/TotalityReader/Sharing/SharedDoc.swift) and, for reading, SharedListState
// (Sources/TotalityTasks/Model/SharedList.swift). Pure functions, tested in Node. The website only reads documents
// and asks for access here; changing who has access stays on the iPhone.
import { binding, OWNER, MANAGE, role as roleOf, type Doc, type Group, type History, type HistoryEvent, type Member, type PowerSettings, type Role } from "./rules";

export type Access = "noAccess" | "view" | "comment" | "edit";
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
    if (ev.type === "unreadable") { gap = true; unreadable = true; out.push(ev); continue; }
    const lv = levelOf(ev.sender);
    if (closed || lv === undefined || lv < 25) continue;
    if (ev.msgtype === GROUP_DOC_COMMENT) {
      const c = gap ? null : decodeComment(ev.body);
      if (c) { comments.push({ id: ev.id ?? "", target: c.target, author: ev.sender, time: ev.time ?? 0, text: c.text }); out.push(ev); }
      continue;
    }
    let env: { kind?: unknown; docID?: unknown; list?: { id?: unknown }; task?: { listID?: unknown } };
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
        gap = false; complete = true; out.push(ev); break;
      }
      case "blocks": case "title": case "task": case "removeTask":
      case "dbSchema": case "dbRow": case "dbRows": case "dbRemoveRow": case "dbView": case "dbRemoveView": {
        if (lv < 50 || gap || !docID) break;
        const p = typeof env.docID === "string" ? env.docID : typeof env.task?.listID === "string" ? (env.task.listID as string) : null;
        if (p && !sameID(p, docID)) break;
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

export interface Block { id: string; order: number; text: string; rev: number; deleted: boolean }
export interface ReaderDoc { docID: string | null; title: string; blocks: Block[]; complete: boolean; closed: boolean; unreadable: number }

const sharedRole = (level: number): "owner" | "editor" | "commenter" | "viewer" =>
  level >= 100 ? "owner" : level >= 50 ? "editor" : level >= 25 ? "commenter" : "viewer";

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/iu;
/** A post's blocks, or null when any doesn't decode (the iPhone then drops the whole post). Infinite orders are skipped. */
function blocksOf(raw: unknown): Block[] | null {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw)) return null;
  const out: Block[] = [];
  for (const b of raw) {
    if (!b || typeof b !== "object" || typeof b.id !== "string" || !UUID_RE.test(b.id) || typeof b.order !== "number" || typeof b.text !== "string" || !Number.isInteger(b.rev) || typeof b.deleted !== "boolean") return null;
    if (Number.isFinite(b.order)) out.push({ id: b.id.toUpperCase(), order: b.order, text: b.text, rev: b.rev, deleted: b.deleted });
  }
  return out;
}

/** Mirrors SharedDocState.build over a replay's posts. */
export function readerDoc(events: HistoryEvent[]): ReaderDoc {
  let roles: Record<string, number> = {};
  let docID: string | null = null, title = "", titleRev = 0, complete = false, closed = false, unreadable = 0;
  const blocks = new Map<string, Block>();
  const takeTitle = (t: unknown, rev: number, strict: boolean) => {
    if (typeof t !== "string") return;
    if (strict ? rev > titleRev : rev >= titleRev) { title = [...t].slice(0, 300).join(""); titleRev = rev; }
  };
  const take = (incoming: Block[], strict: boolean) => {
    for (const b of incoming) {
      const cur = blocks.get(b.id);
      if (cur) {
        const wins = strict ? b.rev > cur.rev : b.rev >= cur.rev;
        if (!wins || (cur.order === b.order && cur.text === b.text && cur.rev === b.rev && cur.deleted === b.deleted)) continue;
      }
      blocks.set(b.id, b);
    }
  };
  for (const ev of events) {
    if (ev.type === "roles") { roles = ev.levels; continue; }
    if (ev.type === "unreadable") { unreadable++; continue; }
    if (new TextEncoder().encode(ev.body).length > 60_000) continue;
    let p: { v?: unknown; kind?: unknown; docID?: unknown; title?: unknown; titleRev?: unknown; blocks?: unknown };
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
        docID = id; takeTitle(p.title, rev(p.titleRev, 0), true); take(incoming, true); complete = true; break;
      case "close": if (r === "owner") closed = true; break;
    }
  }
  const visible = [...blocks.values()].filter((b) => !b.deleted).sort((a, b) => a.order - b.order || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  return { docID, title, blocks: visible, complete, closed, unreadable };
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
  const tasks = new Map<string, ListTask & { removed: boolean }>();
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
    complete = true;
    return true;
  };
  for (const ev of events) {
    if (ev.type === "roles") { roles = ev.levels; continue; }
    if (ev.type === "unreadable") continue;
    let p: { v?: unknown; kind?: unknown; list?: unknown; task?: unknown; taskID?: unknown; assignment?: { username?: unknown }; snapshotTasks?: unknown };
    try { p = JSON.parse(ev.body); } catch { continue; }
    const level = at(roles, ev.sender);
    if (!p || typeof p.v !== "number" || level === undefined || closed) continue;
    const canEdit = level >= 50;
    switch (p.kind) {
      case "list": if (canEdit) takeList(listOf(p.list)); break;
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

// ---------- asking for access (Batch 14's posts, in the group room) ----------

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

// ---- databases (TotalityTasks' DatabaseState, read-only here) ----
export interface DbProperty { id: string; name: string; kind: string; options: string[] }
export interface DbRow { id: string; order: number; values: Record<string, string> }
export interface ReadDatabase { complete: boolean; title: string; properties: DbProperty[]; rows: DbRow[] }

const DB_KINDS = new Set(["text", "number", "select", "date", "person", "link", "checkbox"]);
const isID = (x: unknown): x is string => typeof x === "string" && /^[0-9A-Fa-f-]{36}$/.test(x);

function dbSchema(x: unknown): { title: string; properties: DbProperty[] } | null {
  const s = x as { title?: unknown; properties?: unknown } | null;
  if (!s || typeof s.title !== "string" || !s.title || s.title.length > 120 || !Array.isArray(s.properties) || s.properties.length > 40) return null;
  const properties: DbProperty[] = [];
  for (const p of s.properties as { id?: unknown; name?: unknown; kind?: unknown; options?: unknown }[]) {
    if (!p || !isID(p.id) || typeof p.name !== "string" || !p.name || p.name.length > 120 || typeof p.kind !== "string" || !DB_KINDS.has(p.kind)) return null;
    const options = Array.isArray(p.options) ? p.options.filter((o): o is string => typeof o === "string") : [];
    if (properties.some((q) => sameID(q.id, p.id as string))) return null;
    properties.push({ id: (p.id as string).toUpperCase(), name: p.name, kind: p.kind, options });
  }
  return { title: s.title, properties };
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
export function readDatabase(events: HistoryEvent[]): ReadDatabase {
  let docID: string | null = null, title = "", properties: DbProperty[] = [], complete = false;
  let rows = new Map<string, DbRow>();
  for (const ev of events) {
    if (ev.type !== "post") continue;
    let p: { v?: unknown; kind?: unknown; docID?: unknown; schema?: unknown; rows?: unknown; row?: unknown; rowID?: unknown; formID?: unknown };
    try { p = JSON.parse(ev.body); } catch { continue; }
    if (!p || p.v !== 1 || !isID(p.docID)) continue;
    if (docID && !sameID(p.docID, docID)) continue;
    switch (p.kind) {
      case "doc": case "snapshot": {
        const s = dbSchema(p.schema);
        if (!s) break;
        docID = p.docID; title = s.title; properties = s.properties; complete = true;
        if (p.kind === "snapshot") {
          if (!Array.isArray(p.rows) || p.rows.length > 2000) break;
          rows = new Map();
          for (const x of p.rows) { const r = dbRow(x); if (r) rows.set(r.id, r); }
        }
        break;
      }
      case "dbSchema": { const s = complete ? dbSchema(p.schema) : null; if (s) { title = s.title; properties = s.properties; } break; }
      case "dbRow": case "dbRows": {
        if (!complete) break;
        const list = p.kind === "dbRow" ? [p.row] : Array.isArray(p.rows) && p.rows.length <= 2000 ? p.rows : [];
        for (const x of list) {
          const r = dbRow(x);
          // A public-form import never overwrites a row that is already there, matching the app.
          if (r && p.kind === "dbRow" && typeof p.formID === "string" && rows.has(r.id)) continue;
          if (r && (rows.has(r.id) || rows.size < 2000)) rows.set(r.id, r);
        }
        break;
      }
      case "dbRemoveRow": if (isID(p.rowID)) rows.delete(p.rowID.toUpperCase()); break;
    }
  }
  return { complete, title, properties, rows: [...rows.values()] };
}

/** A locked link can show a request or its progress, but never appears in navigation. */
export function listedDoc(row: { status: "open" | "voided" | "noAccess" | "pending" }): boolean {
  return row.status === "open" || row.status === "voided";
}
