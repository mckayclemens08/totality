// Groups' rules on the website, ported from Sources/TotalityGroups/Model (GroupPost.swift, Group.swift).
// A group room's history is replayed in order: posts count only from someone at Admin (75) or above when they
// sent them, and removing a room is the owner's alone. Pure functions, so they're tested in Node.

export const GROUP_ROOM = { name: "Totality group", topic: "app.totality.groups.v1", msgtype: "app.totality.groups" };
export const GROUP_CHANNEL = { name: "Totality group channel", topic: "app.totality.groups.channel.v1", msgtype: "app.totality.groups.channel" };
export const GROUP_DOC = { name: "Totality group doc", topic: "app.totality.groups.doc.v1", msgtype: "app.totality.groups.doc" };

export const MANAGE = 75;
export const OWNER = 100;

export type ChannelKind = "text" | "forum" | "calendar" | "wiki" | "adminWiki" | "voice" | "doc";
const KINDS: ChannelKind[] = ["text", "forum", "calendar", "wiki", "adminWiki", "voice", "doc"];
export type Role = "guest" | "member" | "admin" | "owner";

export function role(level: number): Role | null {
  if (level >= 100) return "owner";
  if (level >= 75) return "admin";
  if (level >= 50) return "member";
  if (level >= 10) return "guest";
  return null;
}
export const roleName = (r: Role): string => ({ guest: "Guest", member: "Member", admin: "Admin", owner: "Owner" })[r];

export const isRoomId = (room: unknown): room is string =>
  typeof room === "string" && room.startsWith("!") && new TextEncoder().encode(room).length >= 2 && new TextEncoder().encode(room).length <= 255 && !/\s/u.test(room);

/** A group name trimmed, or null if empty, over 60 characters, or more than one line. */
export function groupName(typed: string): string | null {
  const name = typed.trim();
  if (!name || [...name].length > 60 || NEWLINE.test(name)) return null;
  return name;
}
const NEWLINE = new RegExp("[\\n\\r\\u2028\\u2029\\u0085\\u000b\\u000c]", "u");

/** A channel name as Totality writes it: lowercase letters, digits and dashes. */
export function channelName(typed: string): string | null {
  let name = typed.trim().toLowerCase();
  while (name.startsWith("#")) name = name.slice(1);
  name = name.replaceAll(" ", "-");
  if (!name || [...name].length > 30 || !/^[\p{L}\p{N}-]+$/u.test(name) || name.startsWith("-") || name.endsWith("-")) return null;
  return name;
}

export interface Post {
  kind: "group" | "channel" | "doc" | "channelRemoved" | "channelEmptied" | "binding" | "snapshot";
  name?: string; template?: string; showStatus?: boolean; room?: string; order?: number;
  entries?: { room: string; name: string; order: number; retired: boolean; channelKind: ChannelKind }[];
  channelKind: ChannelKind; adminTags?: boolean; docKind?: string; restricted?: boolean;
  docDefault?: string; pool?: boolean; docID?: string;
  docs?: { room: string; docKind?: string; restricted: boolean; pool: boolean; order: number; retired: boolean; docID?: string }[];
}

const order = (n: unknown): n is number => typeof n === "number" && Number.isInteger(n) && n >= 0 && n <= 10_000;
const kindOf = (k: unknown): ChannelKind | null => (k === undefined ? "text" : KINDS.includes(k as ChannelKind) ? (k as ChannelKind) : null);

/** A kind this version doesn't show, such as a newer app's, still counts as a doc: one of them in a group's
 * listing must not make the site drop the whole listing. */
const isDocKind = (k: unknown): k is string => typeof k === "string" && /^[A-Za-z0-9]{1,32}$/.test(k);
const docKindOf = (k: string | undefined): Doc["docKind"] =>
  k === undefined ? null : k === "reader" || k === "list" || k === "database" ? k : "other";

/** A post as read from a room, or null if it isn't one this version understands. Mirrors GroupPost.decode. */
export function decodePost(body: string): Post | null {
  if (new TextEncoder().encode(body).length > 65_536) return null;
  let raw: Record<string, unknown>;
  try { raw = JSON.parse(body); } catch { return null; }
  if (!raw || typeof raw !== "object" || raw.v !== 1) return null;
  const channelKind = kindOf(raw.channelKind);
  if (!channelKind) return null;
  const p = { ...raw, channelKind } as unknown as Post;
  switch (p.kind) {
    case "group":
      if (typeof p.name !== "string" || groupName(p.name) !== p.name || typeof p.template !== "string") return null;
      return p;
    case "channel":
      if (channelKind === "doc" || !isRoomId(p.room) || typeof p.name !== "string" || channelName(p.name) !== p.name || !order(p.order)) return null;
      return p;
    case "doc":
      if (p.name !== undefined || !isRoomId(p.room) || !order(p.order) || (p.docID !== undefined && typeof p.docID !== "string")) return null;
      if (p.pool === true) { if (p.docKind !== undefined || p.restricted === true) return null; }
      else if (!isDocKind(p.docKind) || typeof p.restricted !== "boolean") return null;
      return p;
    case "channelRemoved": case "channelEmptied": case "binding":
      return isRoomId(p.room) ? p : null;
    case "snapshot": {
      if (typeof p.name !== "string" || groupName(p.name) !== p.name || typeof p.template !== "string" || !Array.isArray(p.entries) || p.entries.length > 500) return null;
      for (const e of p.entries) {
        if (!e || typeof e !== "object") return null;
        const k = kindOf(e?.channelKind);
        if (!k || k === "doc" || !isRoomId(e.room) || typeof e.name !== "string" || channelName(e.name) !== e.name || !order(e.order) || typeof e.retired !== "boolean") return null;
        e.channelKind = k;
      }
      if (p.docs !== undefined) {
        if (!Array.isArray(p.docs) || p.docs.length > 500) return null;
        for (const d of p.docs) {
          if (!d || typeof d !== "object" || (d.docID !== undefined && typeof d.docID !== "string")) return null;
          if (!isRoomId(d.room) || !order(d.order) || typeof d.pool !== "boolean" || typeof d.restricted !== "boolean" || typeof d.retired !== "boolean") return null;
          if (d.pool ? (d.docKind !== undefined || d.restricted) : !isDocKind(d.docKind)) return null;
        }
      }
      return p;
    }
    default:
      return null;
  }
}

/** One step of a room's history, oldest first. */
export type HistoryEvent =
  | { type: "roles"; levels: Record<string, number> }
  | { type: "post"; sender: string; body: string; id?: string; time?: number; msgtype?: string }
  | { type: "unreadable"; sender: string };

/** A room's power-level settings at one point, as Matrix holds them, with users by handle. */
export interface PowerSettings {
  usersDefault: number; eventsDefault: number; stateDefault: number; invite: number; kick: number; ban: number; redact: number;
  users: Record<string, number>; events: Record<string, number>;
}

export interface History {
  events: HistoryEvent[];
  members: { username: string; level: number; invited: boolean }[];
  encrypted: boolean;
  reachedStart: boolean;
  /** The room's creators at their opening levels, when known (room v12). */
  openingCreators?: Record<string, number>;
  /** Doc rooms: every power-level setting seen, oldest first, ending with the current one. */
  powerSettings?: PowerSettings[];
  /** Doc rooms: a pinned setting (join rule, name, topic, encryption…) was changed or is missing. */
  touchedPinnedState?: boolean;
}

export interface Channel { room: string; name: string; order: number; kind: ChannelKind }
export interface Doc { room: string; docKind: "reader" | "list" | "database" | "other" | null; restricted: boolean; pool: boolean; order: number; docID: string | null }
export interface Member { username: string; role: Role; invited: boolean }
export interface Group {
  room: string; name: string; template: string; showStatus: boolean; channels: Channel[]; members: Member[];
  docs: Doc[]; retired: Channel[]; removed: Set<string>; hasUnreadable: boolean; listingIncomplete: boolean; docDefault: string;
  /** Everyone's highest level at any point in the group room, by lowercased handle. */
  maxHistoricalLevels: Record<string, number>;
}

function opening(h: History, levels: Record<string, number>): Record<string, number> {
  if (h.openingCreators) return h.openingCreators;
  return h.reachedStart ? levels : Object.fromEntries(Object.entries(levels).filter(([, v]) => v >= OWNER));
}

/** Replays a group room's history. Mirrors Group.reading. Null until a group post has come from an admin. */
export function readGroup(h: History, room: string): Group | null {
  if (!h.encrypted) return null;
  let levels: Record<string, number> = {};
  let header: Post | null = null;
  const channels = new Map<string, Channel>(), retired = new Map<string, Channel>();
  const docs = new Map<string, Doc>(), retiredDocs = new Map<string, Doc>();
  const removed = new Set<string>();
  let unreadable = false, sawGap = false;
  const lv = (s: string) => levels[s] ?? 0;
  const maxHistorical: Record<string, number> = {};
  h.events.forEach((ev, index) => {
    if (ev.type === "roles") {
      levels = index === 0 ? opening(h, ev.levels) : ev.levels;
      for (const [u, l] of Object.entries(levels)) maxHistorical[u.toLowerCase()] = Math.max(maxHistorical[u.toLowerCase()] ?? 0, l);
      return;
    }
    if (ev.type === "unreadable") {
      if (levels[ev.sender] === undefined || lv(ev.sender) >= MANAGE) { unreadable = true; sawGap = true; channels.clear(); docs.clear(); }
      return;
    }
    if (lv(ev.sender) < MANAGE) return;
    const post = decodePost(ev.body);
    if (!post) return;
    switch (post.kind) {
      case "group": header = post; break;
      case "channel": {
        const id = post.room!;
        if (removed.has(id)) break;
        if ([...channels.values()].some((c) => c.room !== id && c.kind === post.channelKind && c.name === post.name)) break;
        channels.set(id, { room: id, name: post.name!, order: post.order!, kind: post.channelKind });
        break;
      }
      case "doc": {
        const id = post.room!;
        if (removed.has(id)) break;
        if (post.pool === true) {
          if (lv(ev.sender) < OWNER || docs.has(id)) break;
          docs.set(id, { room: id, docKind: null, restricted: false, pool: true, order: post.order!, docID: null });
        } else {
          const existing = docs.get(id);
          const docID = post.docID ?? null;
          const docKind = docKindOf(post.docKind);
          if (existing && !existing.pool) {
            if (existing.docKind !== docKind || !((existing.docID === null && docID === null) || existing.docID === docID)) break;
            docs.set(id, { room: id, docKind, restricted: post.restricted!, pool: false, order: post.order!, docID: existing.docID ?? docID });
          } else {
            docs.set(id, { room: id, docKind, restricted: post.restricted!, pool: false, order: post.order!, docID });
          }
        }
        break;
      }
      case "channelRemoved": {
        if (lv(ev.sender) < OWNER) break;
        const id = post.room!;
        removed.add(id);
        const gone = channels.get(id); if (gone) { channels.delete(id); retired.set(id, gone); }
        const goneDoc = docs.get(id); if (goneDoc) { docs.delete(id); retiredDocs.set(id, goneDoc); }
        break;
      }
      case "channelEmptied": case "binding": break;
      case "snapshot": {
        if (!header) header = post;
        const fromOwner = lv(ev.sender) >= OWNER;
        if (unreadable) { channels.clear(); docs.clear(); unreadable = false; }
        for (const e of post.entries ?? []) {
          const c: Channel = { room: e.room, name: e.name, order: e.order, kind: e.channelKind };
          if (removed.has(e.room) || (e.retired && fromOwner)) {
            removed.add(e.room);
            if (!retired.has(e.room)) retired.set(e.room, channels.get(e.room) ?? c);
            channels.delete(e.room);
          } else if (e.retired) continue;
          else if (!channels.has(e.room)) channels.set(e.room, c);
        }
        for (const d of post.docs ?? []) {
          const doc: Doc = { room: d.room, docKind: docKindOf(d.docKind), restricted: d.restricted, pool: d.pool, order: d.order, docID: d.docID ?? null };
          if (removed.has(d.room) || (d.retired && fromOwner)) {
            removed.add(d.room);
            if (!retiredDocs.has(d.room)) retiredDocs.set(d.room, docs.get(d.room) ?? doc);
            docs.delete(d.room);
          } else if (d.retired) continue;
          else if (!docs.has(d.room)) docs.set(d.room, doc);
        }
        break;
      }
    }
  });
  const head = header as Post | null;
  if (!head || typeof head.name !== "string" || typeof head.template !== "string") return null;
  const rank: Record<Role, number> = { guest: 0, member: 1, admin: 2, owner: 3 };
  const members = h.members
    .map((m) => {
      const level = levels[m.username] ?? m.level;
      maxHistorical[m.username.toLowerCase()] = Math.max(maxHistorical[m.username.toLowerCase()] ?? 0, level);
      return { username: m.username, role: role(level) ?? "guest", invited: m.invited } as Member;
    })
    .sort((a, b) => rank[b.role] - rank[a.role] || a.username.localeCompare(b.username));
  return {
    room, name: head.name, template: head.template, showStatus: head.showStatus ?? false,
    channels: [...channels.values()].sort((a, b) => a.order - b.order || (a.name < b.name ? -1 : a.name > b.name ? 1 : 0)),
    members,
    docs: [...docs.values()].filter((d) => !d.pool).sort((a, b) => a.order - b.order || (a.room < b.room ? -1 : 1)),
    retired: [...retired.values()].sort((a, b) => (a.name < b.name ? -1 : 1)),
    removed, hasUnreadable: sawGap, listingIncomplete: unreadable, docDefault: head.docDefault ?? "edit",
    maxHistoricalLevels: maxHistorical,
  };
}

/** The group's owner: the one joined member at the creator's level. */
export const ownerOf = (g: Group): string | null => g.members.find((m) => m.role === "owner" && !m.invited)?.username ?? null;

/**
 * Whether a channel (or doc) room belongs to `group`. Mirrors Group.binding: the room must have been made by the
 * group's owner alone, and its first binding post from an admin or the owner must name this group with a matching
 * kind. Unknown when something before it couldn't be read, or the history didn't reach the start.
 */
export function binding(h: History, group: string, owner: string | null, target: "channel" | "adminChannel" | "doc"): "bound" | "notBound" | "unknown" {
  if (!h.encrypted || !owner) return "notBound";
  const first = h.events[0];
  if (first?.type !== "roles") return "notBound";
  const creators = Object.entries(opening(h, first.levels)).filter(([, v]) => v >= OWNER).map(([k]) => k.toLowerCase());
  if (creators.length !== 1 || creators[0] !== owner.toLowerCase()) return "notBound";
  let levels: Record<string, number> = {};
  let unreadable = false;
  for (const [index, ev] of h.events.entries()) {
    if (ev.type === "roles") { levels = index === 0 ? opening(h, ev.levels) : ev.levels; continue; }
    if (ev.type === "unreadable") { unreadable = true; continue; }
    if ((levels[ev.sender] ?? 0) < MANAGE) continue;
    const post = decodePost(ev.body);
    if (post?.kind !== "binding") continue;
    const kindMatches = target === "doc" ? post.channelKind === "doc"
      : post.channelKind !== "doc" && (post.channelKind === "adminWiki") === (target === "adminChannel");
    if (post.room === group && kindMatches) return "bound";
    return unreadable ? "unknown" : "notBound";
  }
  return unreadable || !h.reachedStart ? "unknown" : "notBound";
}

/**
 * Builds a history the way SharedRoomHistory.reading does on the iPhone. Room version 12 creators hold the
 * owner's level but are never listed in the power levels, so every roles step gets them added. When the oldest
 * part didn't load, or no power levels came at all, the history opens with everyone's levels as they are now.
 */
export function buildHistory(
  timeline: HistoryEvent[], creators: string[], members: History["members"], reachedStart: boolean, encrypted = true,
): History {
  const creatorLevels: Record<string, number> = Object.fromEntries(creators.map((c) => [c, OWNER]));
  const withCreators = (levels: Record<string, number>) => ({ ...creatorLevels, ...levels });
  const sawRoles = timeline.some((e) => e.type === "roles");
  let first = { ...creatorLevels };
  if (!reachedStart || !sawRoles) {
    const now: Record<string, number> = {};
    for (const m of members) now[m.username] = Math.max(now[m.username] ?? -Infinity, m.level);
    first = withCreators(now);
  }
  const events: HistoryEvent[] = [{ type: "roles", levels: first }, ...timeline.map((e) => (e.type === "roles" ? { type: "roles" as const, levels: withCreators(e.levels) } : e))];
  return { events, members, encrypted, reachedStart, openingCreators: creatorLevels };
}

/** A Totality handle from a Matrix ID on Totality's server; null for anyone else. */
export function handle(userId: string): string | null {
  const m = /^@([a-z0-9._=\-/]+):usetotality\.com$/.exec(userId);
  return m?.[1] ?? null;
}
