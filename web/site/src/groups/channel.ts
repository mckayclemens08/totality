// Channel conversation rules on the website, ported from the iPhone: pins (Sources/TotalityMessages/ChannelPins.swift),
// edits, threads and @mentions (Sources/TotalityCore/Modules/Mentions.swift). Pure functions, tested in Node.

export const PIN_TYPE = "app.totality.pin.v1";
/** Pin changes are sent as replacements of this made-up event, so other apps hide them. */
export const PIN_ANCHOR = "$app.totality.pin.v1";
export const MANAGE = 75;

export const pinBody = (target: string, pinned: boolean): string =>
  JSON.stringify(pinned ? { v: 1, pin: target } : { v: 1, unpin: target });

export type PinEvent = { type: "levels"; levels: Record<string, number> } | { type: "change"; sender: string; body: string };

/** The pinned event IDs and who pinned them, newest pin first. Oldest-first events; never projects today's roles onto older events. */
export function pinTargets(events: PinEvent[], creators: Set<string>, manage = MANAGE): { id: string; by: string }[] {
  let levels: Record<string, number> = {};
  const positions = new Map<string, { at: number; by: string }>();
  events.forEach((ev, index) => {
    if (ev.type === "levels") { levels = ev.levels; return; }
    if (!creators.has(ev.sender) && (levels[ev.sender] ?? 0) < manage) return;
    let c: { v?: unknown; pin?: unknown; unpin?: unknown };
    try { c = JSON.parse(ev.body); } catch { return; }
    if (!c || typeof c !== "object" || c.v !== 1) return;
    const pin = typeof c.pin === "string" ? c.pin : null, unpin = typeof c.unpin === "string" ? c.unpin : null;
    if ((c.pin !== undefined && pin === null) || (c.unpin !== undefined && unpin === null)) return;
    if ((pin === null) === (unpin === null)) return;
    const target = (pin ?? unpin)!;
    if (!target.startsWith("$") || target.length < 2) return;
    if (pin) positions.set(target, { at: index, by: ev.sender }); else positions.delete(target);
  });
  return [...positions.entries()].sort((a, b) => b[1].at - a[1].at).map(([id, p]) => ({ id, by: p.by }));
}

export interface Edit { target: string; sender: string; body: string; ts: number; order: number }
/** The newest edit of each message that its own sender made. Others' edits are ignored. */
export function latestEdits(edits: Edit[], senderOf: (id: string) => string | null): Map<string, string> {
  const best = new Map<string, Edit>();
  for (const e of edits) {
    if (senderOf(e.target) !== e.sender) continue;
    const prev = best.get(e.target);
    if (!prev || e.ts > prev.ts || (e.ts === prev.ts && e.order > prev.order)) best.set(e.target, e);
  }
  return new Map([...best].map(([k, v]) => [k, v.body]));
}

/** A handle as Totality claims them: 3 to 24 of a–z, 0–9 and _. */
export function mentionHandle(typed: string): string | null {
  const name = typed.replace(/^@+/u, "").toLowerCase();
  return /^[a-z0-9_]{3,24}$/u.test(name) ? name : null;
}

const WEB_LINK = /\b(?:https?:\/\/|www\.)[^\s<>"]+/giu;
const wordChar = (c: string | undefined) => !!c && /[\p{L}\p{N}_]/u.test(c);

/** The people an `@handle` names in text, as the iPhone reads them (not inside web addresses). */
export function mentionedHandles(text: string): string[] {
  const skip: [number, number][] = [];
  for (const m of text.matchAll(WEB_LINK)) skip.push([m.index!, m.index! + m[0].length]);
  const out = new Set<string>();
  const re = /@([A-Za-z0-9_]{3,24})/gu;
  for (const m of text.matchAll(re)) {
    const at = m.index!;
    if (skip.some(([a, b]) => at >= a && at < b)) continue;
    const before = at > 0 ? text[at - 1] : undefined;
    if (wordChar(before) || before === "@" || before === ".") continue;
    const after = text[at + m[0].length];
    if (wordChar(after) || after === "@") continue;
    const h = mentionHandle(m[1]!);
    if (h) out.add(h);
  }
  return [...out].sort();
}

/** Messages whose words include every typed word, newest first. */
export function searchMessages<T extends { body: string; time: number }>(messages: T[], query: string): T[] {
  const words = query.toLowerCase().split(/\s+/u).filter(Boolean);
  if (!words.length) return [];
  return messages.filter((m) => { const b = m.body.toLowerCase(); return words.every((w) => b.includes(w)); }).sort((a, b) => b.time - a.time);
}
