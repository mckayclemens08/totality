// How a group database looks on the website (approved mockup X35). What's chosen here stays in this tab;
// views saved for everyone are made on the iPhone and only editors see them (decision A16).
import { h, svg } from "../dom";
import { field, input, plural, seg, select, sheet } from "../ui";
import {
  blankView, dayNumber, groupName, groupRows, LAYOUTS, layoutOf, needsValue, nextOrder, OPS, opsFor, rowPost, shortDay, shownRows,
  spans, titleOf, valueOf, words, type Group,
} from "./database";
import { MAX_ROWS, type DbFilter, type DbProperty, type DbRow, type DbView, type ReadDatabase } from "./docs";

const PLUS = ["M12 5v14M5 12h14"], LOCK = ["M5 11h14v10H5z", "M8 11V7a4 4 0 0 1 8 0v4"];
const icon = (paths: string[], size: number) =>
  svg("svg", { viewBox: "0 0 24 24", width: String(size), height: String(size), fill: "none", stroke: "currentColor", "stroke-width": "2", "stroke-linecap": "round", "stroke-linejoin": "round", "aria-hidden": "true" },
    ...paths.map((d) => svg("path", { d })));
/** The view on screen for each database, kept while the tab is open. */
const open = new Map<string, DbView>();
const editing = new Set<string>();
export const forgetDatabaseViews = (): void => { open.clear(); editing.clear(); };

const FULL = `This database is full. It holds ${MAX_ROWS.toLocaleString("en-US")} rows.`;

export interface DatabaseHost { room: string; canEdit: boolean; post(body: string): Promise<void>; changed(): void }

export function databasePanel(b: ReadDatabase, host: DatabaseHost): HTMLElement {
  const root = h("section", { class: "db", "aria-label": b.title });
  const shared = host.canEdit ? b.views : [];
  // Saved views belong to editors, so one that was open goes when edit access does.
  if (host.canEdit) editing.add(host.room);
  else if (editing.delete(host.room)) open.delete(host.room);
  const first = (): DbView => (shared[0] ? { ...shared[0] } : { ...blankView(), dateProperty: b.properties.find((p) => p.kind === "date")?.id ?? null });
  const view = (): DbView => open.get(host.room) ?? first();
  const set = (change: Partial<DbView>): void => { open.set(host.room, { ...view(), ...change }); draw(); };
  const prop = (id: string | null) => b.properties.find((p) => p.id === id);
  const status = b.properties.find((p) => p.kind === "select"), person = b.properties.find((p) => p.kind === "person");
  const date = (v: DbView) => prop(v.dateProperty) ?? b.properties.find((p) => p.kind === "date");

  const editRow = (row: DbRow, isNew: boolean): void => {
    const controls = b.properties.map((p) => {
      const v = row.values[p.id] ?? "";
      const c: HTMLInputElement | HTMLSelectElement | HTMLTextAreaElement = p.kind === "text" ? h("textarea", { rows: "2", maxlength: "2000" }) : p.kind === "select"
        ? select([["", "None"], ...p.options.map((o): [string, string] => [o, o]), ...(v && !p.options.includes(v) ? [[v, v] as [string, string]] : [])], v)
        : input({ type: p.kind === "date" ? "date" : p.kind === "checkbox" ? "checkbox" : p.kind === "link" ? "url" : "text", ...(p.kind === "number" ? { inputmode: "decimal" } : {}), maxlength: "2000" });
      if (c instanceof HTMLTextAreaElement) c.value = v;
      if (c instanceof HTMLInputElement) { if (p.kind === "checkbox") c.checked = v === "true"; else c.value = p.kind === "person" && v ? `@${v}` : v; }
      if (!host.canEdit) c.disabled = true;
      return { p, c };
    });
    const say = h("p", { class: "status small", role: "status" });
    const save = async (): Promise<boolean> => {
      if (isNew && full()) { say.textContent = FULL; return false; }
      const values = Object.fromEntries(controls.map(({ p, c }) => [p.id, c instanceof HTMLInputElement && p.kind === "checkbox" ? (c.checked ? "true" : "") : c.value]));
      const made = rowPost(b, { ...row, values });
      if ("problem" in made) { say.textContent = made.problem; return false; }
      say.textContent = "Saving…";
      try { await host.post(made.body); } catch { say.textContent = "Couldn’t save. Your change is still here; try again."; return false; }
      host.changed();
      return true;
    };
    sheet(isNew ? "New row" : titleOf(row, b), [...controls.map(({ p, c }) => p.kind === "checkbox" ? h("label", { class: "db-check" }, c, h("span", {}, p.name)) : field(p.name, c)), say],
      host.canEdit ? [{ label: isNew ? "Add row" : "Save", primary: true, run: save }] : []);
  };
  const add = (values: Record<string, string> = {}) => editRow({ id: crypto.randomUUID().toUpperCase(), order: nextOrder(b), values }, true);
  const full = () => b.rows.length >= MAX_ROWS;
  const addButton = (values: Record<string, string> = {}, quiet = false) =>
    h("button", { type: "button", class: quiet ? "quiet small-btn" : "small-btn", ...(full() ? { disabled: "", title: FULL } : {}), onclick: () => add(values) }, icon(PLUS, 14), "Add row");

  const filterSheet = (): void => {
    let list: DbFilter[] = view().filters.map((f) => ({ ...f })), all = view().matchAll;
    const box = h("div", { class: "db-filters" });
    const paint = () => box.replaceChildren(...list.map((f, i) => {
      const p = prop(f.property) ?? b.properties[0]!;
      const ops = opsFor(p.kind);
      const value = p.kind === "select" ? select([["", "Choose"], ...p.options.map((o): [string, string] => [o, o])], f.value, { "aria-label": "Value" })
        : input({ type: p.kind === "date" ? "date" : "text", "aria-label": "Value" });
      value.value = f.value;
      value.addEventListener("input", () => { f.value = value.value; });
      return h("div", { class: "db-filter" },
        select(b.properties.map((x): [string, string] => [x.id, x.name]), p.id, { "aria-label": "Property", onchange: (e) => { f.property = (e.target as HTMLSelectElement).value; f.op = opsFor(prop(f.property)!.kind)[0]!; f.value = ""; paint(); } }),
        select(ops.map((o): [string, string] => [o, OPS[o]!]), f.op, { "aria-label": "Condition", onchange: (e) => { f.op = (e.target as HTMLSelectElement).value; paint(); } }),
        needsValue(f.op) ? value : null,
        h("button", { type: "button", class: "quiet small-btn", onclick: () => { list.splice(i, 1); paint(); } }, "Remove"));
    }), list.length > 1 ? field("Show rows that match", select([["all", "All filters"], ["any", "Any filter"]], all ? "all" : "any", { onchange: (e) => { all = (e.target as HTMLSelectElement).value === "all"; } })) : "",
    list.length < 10 && b.properties.length ? h("button", { type: "button", class: "quiet small-btn", onclick: () => { const p = status ?? b.properties[0]!; list.push({ property: p.id, op: opsFor(p.kind)[0]!, value: "" }); paint(); } }, "Add filter") : "");
    if (!list.length && b.properties.length) { const p = status ?? b.properties[0]!; list = [{ property: p.id, op: opsFor(p.kind)[0]!, value: "" }]; }
    paint();
    // A filter with nothing chosen yet would do nothing, so it isn't kept.
    sheet("Filter", [box], [{ label: "Show rows", primary: true, run: () => set({ filters: list.filter((f) => !needsValue(f.op) || f.value.trim()), matchAll: all }) }]);
  };
  const names: [string, string][] = [["", "None"], ...b.properties.map((p): [string, string] => [p.id, p.name])];
  const sortSheet = (): void => {
    const by = select(names, view().sort?.property ?? ""), way = select([["up", "First to last"], ["down", "Last to first"]], view().sort?.ascending === false ? "down" : "up");
    sheet("Sort", [field("Sort by", by), field("Order", way)], [{ label: "Sort", primary: true, run: () => set({ sort: by.value ? { property: by.value, ascending: way.value === "up" } : null }) }]);
  };
  const groupSheet = (): void => {
    const by = select(names, view().groupBy ?? ""), hide = input({ type: "checkbox" });
    hide.checked = view().hideEmptyGroups;
    sheet("Group", [field("Group by", by), h("label", { class: "db-check" }, hide, h("span", {}, "Hide empty groups"))],
      [{ label: "Group", primary: true, run: () => set({ groupBy: by.value || null, hideEmptyGroups: hide.checked }) }]);
  };

  const cell = (r: DbRow, p: DbProperty): Node | string => {
    const v = valueOf(r, p);
    if (p.kind === "checkbox") return v === "true" ? "Yes" : "";
    return v === null ? "" : p.kind === "select" ? h("span", { class: "chip" }, v) : words(v, p);
  };
  const rowButton = (r: DbRow, cls: string, ...kids: (Node | string | null)[]) => h("button", { type: "button", class: cls, onclick: () => editRow(r, false) }, ...kids);
  const detail = (r: DbRow, v: DbView, skip: DbProperty | undefined): string => {
    const who = person && person !== skip ? valueOf(r, person) : null, d = date(v), when = d ? valueOf(r, d) : null;
    return [who ? `@${who}` : null, when ? shortDay(when) : null].filter(Boolean).join(" · ");
  };
  const heading = (g: Group, p: DbProperty | undefined) => (p ? h("h3", { class: "db-group" }, groupName(g.key, p), h("span", { class: "chip" }, String(g.rows.length))) : null);
  const grouped = (rows: DbRow[], v: DbView, one: (g: Group) => Node): Node => {
    const p = prop(v.groupBy);
    return h("div", { class: "db-groups" }, ...groupRows(rows, p, v.hideEmptyGroups).map((g) => h("div", {}, heading(g, p), g.rows.length ? one(g) : null)));
  };

  const table = (rows: DbRow[], v: DbView): Node => {
    const title = b.properties.find((p) => p.kind === "text"), columns = [...(title ? [title] : []), ...b.properties.filter((p) => p !== title)];
    const sortBy = (p: DbProperty) => set({ sort: v.sort?.property !== p.id ? { property: p.id, ascending: true } : v.sort.ascending ? { property: p.id, ascending: false } : null });
    return grouped(rows, v, (g) => h("div", { class: "db-wrap" }, h("table", { class: "db-table" },
      h("thead", {}, h("tr", {}, ...columns.map((p) => {
        const on = v.sort?.property === p.id ? (v.sort.ascending ? "ascending" : "descending") : "none";
        return h("th", { scope: "col", "aria-sort": on }, h("button", { type: "button", onclick: () => sortBy(p) }, p.name, on === "none" ? "" : on === "ascending" ? " ↑" : " ↓"));
      }))),
      h("tbody", {}, ...g.rows.map((r) => h("tr", {}, ...columns.map((p, i) => (i === 0
        ? h("th", { scope: "row" }, rowButton(r, "db-link", p === title ? titleOf(r, b) : valueOf(r, p) ? words(valueOf(r, p)!, p) : "Untitled")) : h("td", {}, cell(r, p))))))))));
  };
  const board = (rows: DbRow[], v: DbView): Node => {
    const p = prop(v.groupBy) ?? status;
    if (!p) return h("div", { class: "card empty" }, h("h2", {}, "No Select property"));
    return h("div", { class: "db-board" }, ...groupRows(rows, p, v.hideEmptyGroups).map((g) => {
      const column = h("section", { class: "db-column", "aria-label": `${groupName(g.key, p)}, ${plural(g.rows.length, "row")}` }, heading(g, p), ...g.rows.map((r) => {
        const card = rowButton(r, "db-card", h("b", {}, titleOf(r, b)), detail(r, v, p) ? h("span", { class: "chat-sub" }, detail(r, v, p)) : null);
        if (host.canEdit) { card.draggable = true; card.addEventListener("dragstart", (e) => e.dataTransfer?.setData("text/plain", r.id)); }
        return card;
      }), host.canEdit ? addButton(g.key === null ? {} : { [p.id]: g.key }, true) : null);
      if (host.canEdit) {
        column.addEventListener("dragover", (e) => e.preventDefault());
        column.addEventListener("drop", (e) => {
          e.preventDefault();
          const r = b.rows.find((x) => x.id === e.dataTransfer?.getData("text/plain"));
          if (!r || valueOf(r, p) === g.key) return;
          const made = rowPost(b, { ...r, values: { ...r.values, [p.id]: g.key ?? "" } });
          if ("problem" in made) { say.textContent = made.problem; return; }
          say.textContent = "Saving…";
          void host.post(made.body).then(() => { say.textContent = ""; host.changed(); }, () => { say.textContent = "Couldn’t move that row. Try again."; });
        });
      }
      return column;
    }));
  };
  const gallery = (rows: DbRow[], v: DbView): Node => grouped(rows, v, (g) => h("div", { class: "db-gallery" }, ...g.rows.map((r) => {
    const s = status ? valueOf(r, status) : null, d = detail(r, v, undefined);
    return rowButton(r, "db-card tall", s ? h("span", { class: "chip" }, s) : null, h("b", {}, titleOf(r, b)), d ? h("span", { class: "chat-sub" }, d) : null);
  })));
  const timeline = (rows: DbRow[], v: DbView): Node => {
    const all = spans(rows, prop(v.startProperty), date(v));
    if (!all.length) return h("div", { class: "card empty" }, h("h2", {}, "No dated rows"));
    const from = Math.min(...all.map((s) => dayNumber(s.start))), to = Math.max(...all.map((s) => dayNumber(s.end)));
    const days = to - from + 1, step = Math.max(1, Math.ceil(days / 6)), pct = (n: number) => `${(n / days) * 100}%`;
    const day = (n: number) => new Date(n * 86_400_000).toISOString().slice(0, 10);
    const p = prop(v.groupBy), of = new Map(all.map((s) => [s.row.id, s]));
    const bar = (r: DbRow): Node => {
      const s = of.get(r.id)!, who = person ? valueOf(r, person) : null;
      const track = h("span", { class: "db-bar", title: `${shortDay(s.start)} to ${shortDay(s.end)}` }, who ? `@${who}` : "");
      track.style.insetInlineStart = pct(dayNumber(s.start) - from);
      track.style.width = pct(dayNumber(s.end) - dayNumber(s.start) + 1);
      const b1 = rowButton(r, "db-tl-row", h("b", {}, titleOf(r, b)), h("span", { class: "db-track" }, track));
      b1.setAttribute("aria-label", `${titleOf(r, b)}, ${shortDay(s.start)} to ${shortDay(s.end)}${who ? `, @${who}` : ""}`);
      return b1;
    };
    const marks = h("span", { class: "db-track" });
    for (let n = 0; n < days && (n === 0 || n / days < 0.9); n += step) { const m = h("span", { class: "db-mark" }, shortDay(day(from + n))); m.style.insetInlineStart = pct(n); marks.append(m); }
    return h("div", { class: "db-wrap db-timeline" }, h("div", { class: "db-tl-row head", "aria-hidden": "true" }, h("span", {}, b.properties.find((x) => x.kind === "text")?.name ?? "Row"), marks),
      ...groupRows(all.map((s) => s.row), p, true).flatMap((g) => [heading(g, p), ...g.rows.map(bar)].filter((x): x is HTMLElement => !!x)));
  };

  const say = h("p", { class: "status small", role: "status" });
  function draw(): void {
    const v = view(), layout = layoutOf(v.layout), rows = shownRows(b, v), saved = shared.find((s) => s.id === v.id);
    const tool = (label: string, on: boolean, run: () => void) => seg(label, on, run);
    const bar = h("div", { class: "db-bar-row" },
      h("div", { class: "db-seg", role: "group", "aria-label": "Layout" }, ...LAYOUTS.map(([k, name]) => seg(name, layout === k, () => set({ layout: k })))),
      h("span", { class: "grow" }),
      shared.length > 1 ? select(shared.map((s): [string, string] => [s.id, s.name]), saved?.id ?? "", { "aria-label": "View", onchange: (e) => { const s = shared.find((x) => x.id === (e.target as HTMLSelectElement).value); if (s) { open.set(host.room, { ...s }); draw(); } } }) : null,
      tool(v.filters.length ? `Filter · ${v.filters.length}` : "Filter", v.filters.length > 0, filterSheet), tool("Sort", !!v.sort, sortSheet), tool("Group", !!v.groupBy, groupSheet),
      host.canEdit ? addButton() : null);
    const content = !b.rows.length ? h("div", { class: "card empty" }, h("h2", {}, "No rows yet"), host.canEdit ? addButton() : null)
      : !rows.length ? h("div", { class: "card empty" }, h("h2", {}, "No matching rows"), h("button", { type: "button", class: "quiet small-btn", onclick: () => set({ filters: [] }) }, "Clear filters"))
        : layout === "table" ? table(rows, v) : layout === "board" ? board(rows, v) : layout === "gallery" ? gallery(rows, v) : timeline(rows, v);
    root.replaceChildren(bar, ...(shared.length ? [h("p", { class: "chat-head-sub" }, icon(LOCK, 12), "Editors-only views")] : []), say, content);
  }
  draw();
  return root;
}
