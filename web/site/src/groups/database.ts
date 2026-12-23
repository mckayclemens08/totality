// A group database's views on the website (approved mockup X35): Table, Board, Gallery and Timeline, with
// Filter, Sort, Group and Add row. The rules mirror TotalityTasks' DatabaseQuery, so the same view shows the
// same rows in the same order here and on the iPhone.
import type { DbFilter, DbProperty, DbRow, DbView, ReadDatabase } from "./docs";

export type WebLayout = "table" | "board" | "gallery" | "timeline";
export const LAYOUTS: [WebLayout, string][] = [["table", "Table"], ["board", "Board"], ["gallery", "Gallery"], ["timeline", "Timeline"]];
/** Calendar is a phone layout; here its rows are placed by the same dates on a timeline. */
export const layoutOf = (l: string): WebLayout => (l === "calendar" ? "timeline" : LAYOUTS.some(([k]) => k === l) ? (l as WebLayout) : "gallery");

export const OPS: Record<string, string> = {
  is: "Is", isNot: "Is not", contains: "Contains", isEmpty: "Is empty", isNotEmpty: "Is not empty", onOrBefore: "On or before",
  onOrAfter: "On or after", greaterThan: "More than", lessThan: "Less than", isChecked: "Is checked", isNotChecked: "Is not checked",
};
export const opsFor = (kind: string): string[] =>
  kind === "text" || kind === "link" ? ["is", "isNot", "contains", "isEmpty", "isNotEmpty"]
    : kind === "select" || kind === "person" ? ["is", "isNot", "isEmpty", "isNotEmpty"]
      : kind === "number" ? ["is", "greaterThan", "lessThan", "isEmpty", "isNotEmpty"]
        : kind === "date" ? ["is", "onOrBefore", "onOrAfter", "isEmpty", "isNotEmpty"] : ["isChecked", "isNotChecked"];
export const needsValue = (op: string): boolean => !["isEmpty", "isNotEmpty", "isChecked", "isNotChecked"].includes(op);

export const blankView = (): DbView => ({ id: "", name: "All rows", layout: "table", filters: [], matchAll: true, sort: null, groupBy: null, hideEmptyGroups: false, dateProperty: null, startProperty: null });

const collator = new Intl.Collator(undefined, { numeric: true, sensitivity: "variant" });
export const valueOf = (r: DbRow, p: DbProperty): string | null => { const v = r.values[p.id]; return v ? v : null; };
const num = (s: string | null): number | null => { const t = s?.trim(); if (!t) return null; const n = Number(t); return Number.isFinite(n) ? n : null; };
/** "yyyy-MM-dd", with a real month and day. */
export const isDay = (s: string | null): s is string => {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s ?? "");
  return !!m && +m[2]! >= 1 && +m[2]! <= 12 && +m[3]! >= 1 && +m[3]! <= 31;
};

export function matches(row: DbRow, f: DbFilter, properties: DbProperty[]): boolean {
  const p = properties.find((x) => x.id === f.property);
  if (!p) return true;
  const v = valueOf(row, p), want = f.value.trim();
  switch (f.op) {
    case "isEmpty": return v === null;
    case "isNotEmpty": return v !== null;
    case "isChecked": return v === "true";
    case "isNotChecked": return v !== "true";
  }
  // A filter with nothing typed yet hides nothing.
  if (!want) return true;
  const same = v !== null && v.toLowerCase() === want.toLowerCase();
  switch (f.op) {
    case "is": return p.kind === "number" ? num(v) === num(want) : same;
    case "isNot": return !same;
    case "contains": return v !== null && v.toLowerCase().includes(want.toLowerCase());
    case "onOrBefore": return isDay(v) && isDay(want) && v <= want;
    case "onOrAfter": return isDay(v) && isDay(want) && v >= want;
    case "greaterThan": { const a = num(v), b = num(want); return a !== null && b !== null && a > b; }
    case "lessThan": { const a = num(v), b = num(want); return a !== null && b !== null && a < b; }
    default: return true;
  }
}

function compare(a: string, b: string, p: DbProperty): number {
  if (p.kind === "number") { const x = num(a) ?? Infinity, y = num(b) ?? Infinity; return x === y ? 0 : x < y ? -1 : 1; }
  if (p.kind === "select") {
    const at = (s: string) => { const i = p.options.indexOf(s); return i < 0 ? Infinity : i; };
    const x = at(a), y = at(b);
    if (x !== y) return x < y ? -1 : 1;
  }
  if (p.kind === "checkbox") return a === b ? 0 : a === "true" ? -1 : 1;
  return collator.compare(a, b);
}

export function shownRows(b: ReadDatabase, view: DbView): DbRow[] {
  const kept = b.rows.filter((r) => {
    if (!view.filters.length) return true;
    const all = view.filters.map((f) => matches(r, f, b.properties));
    return view.matchAll ? all.every(Boolean) : all.some(Boolean);
  }).sort((x, y) => x.order - y.order || (x.id < y.id ? -1 : x.id > y.id ? 1 : 0));
  const p = view.sort ? b.properties.find((x) => x.id === view.sort!.property) : undefined;
  if (!p) return kept;
  const up = view.sort!.ascending ? 1 : -1;
  // Array.sort is stable, and rows without a value go last whichever way it runs.
  return kept.sort((x, y) => {
    const a = valueOf(x, p), c = valueOf(y, p);
    return a === null ? (c === null ? 0 : 1) : c === null ? -1 : up * compare(a, c, p);
  });
}

export interface Group { key: string | null; rows: DbRow[] }
export function groupRows(rows: DbRow[], p: DbProperty | undefined, hideEmpty: boolean): Group[] {
  if (!p) return [{ key: null, rows }];
  const options = p.kind === "select" ? p.options : [];
  const byKey = new Map<string, DbRow[]>(options.map((o) => [o, []]));
  const none: DbRow[] = [];
  for (const r of rows) {
    const v = valueOf(r, p);
    if (v === null) none.push(r); else if (byKey.has(v)) byKey.get(v)!.push(r); else byKey.set(v, [r]);
  }
  const extra = [...byKey.keys()].filter((k) => !options.includes(k)).sort((a, c) => compare(a, c, p));
  const out: Group[] = [...options, ...extra].map((key) => ({ key, rows: byKey.get(key)! }));
  return [...out, { key: null, rows: none }].filter((g) => g.rows.length || (!hideEmpty && g.key !== null));
}

export interface Span { row: DbRow; start: string; end: string }
/** A bar per row from its start to its end; one date is a day long, and neither isn't shown. */
export function spans(rows: DbRow[], start: DbProperty | undefined, end: DbProperty | undefined): Span[] {
  return rows.flatMap((row) => {
    const s = start ? valueOf(row, start) : null, e = end ? valueOf(row, end) : null;
    const a = isDay(s) ? s : isDay(e) ? e : null, b = isDay(e) ? e : a;
    return a && b ? [{ row, start: a < b ? a : b, end: a < b ? b : a }] : [];
  });
}

export const dayNumber = (d: string): number => Math.round(Date.UTC(+d.slice(0, 4), +d.slice(5, 7) - 1, +d.slice(8, 10)) / 86_400_000);
export function shortDay(d: string, now = new Date()): string {
  if (!isDay(d)) return d;
  const year = +d.slice(0, 4) === now.getFullYear() ? {} : { year: "numeric" as const };
  return new Intl.DateTimeFormat(undefined, { month: "short", day: "numeric", timeZone: "UTC", ...year }).format(new Date(dayNumber(d) * 86_400_000));
}
/** What a value looks like: people with an @, dates in words. */
export const words = (v: string, p: DbProperty): string => (p.kind === "person" ? `@${v}` : p.kind === "date" ? shortDay(v) : p.kind === "checkbox" ? (v === "true" ? "Yes" : "No") : v);
export const groupName = (key: string | null, p: DbProperty): string =>
  key === null ? `No ${p.name.toLowerCase()}` : p.kind === "checkbox" ? (key === "true" ? p.name : `Not ${p.name.toLowerCase()}`) : words(key, p);

export const titleOf = (r: DbRow, b: ReadDatabase): string => { const p = b.properties.find((x) => x.kind === "text"); return (p && valueOf(r, p)) || "Untitled"; };

/** A row's post, as the iPhone writes it, or what's wrong with it. */
export function rowPost(b: ReadDatabase, row: DbRow): { body: string } | { problem: string } {
  const values: Record<string, string> = {};
  let total = 0;
  for (const p of b.properties) {
    const v = (row.values[p.id] ?? "").trim();
    if (!v) continue;
    if (v.length > 2000) return { problem: `${p.name} is too long.` };
    if (p.kind === "number" && num(v) === null) return { problem: `${p.name} needs a number.` };
    if (p.kind === "date" && !isDay(v)) return { problem: `${p.name} needs a date.` };
    if (p.kind === "select" && !p.options.includes(v)) return { problem: `Choose a value for ${p.name}.` };
    values[p.id] = p.kind === "person" ? v.replace(/^@/, "") : v;
    total += v.length;
  }
  if (!Object.keys(values).length) return { problem: "Fill in at least one field." };
  if (total > 12_000) return { problem: "That’s too long to save. Shorten it and try again." };
  const body = JSON.stringify({ docID: b.docID, kind: "dbRow", row: { id: row.id, order: row.order, values }, v: 1 });
  return new TextEncoder().encode(body).length > 56_000 ? { problem: "That’s too long to save. Shorten it and try again." } : { body };
}
export const nextOrder = (b: ReadDatabase): number => b.rows.reduce((m, r) => Math.max(m, r.order), 0) + 1;
