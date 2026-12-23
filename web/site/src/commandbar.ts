// The website's command bar (step 6 mockup, screen 8): ⌘K or Ctrl+K anywhere in the signed-in site.
// What it searches is opened in this browser, and what's typed never leaves it.
import { h } from "./dom";
import { barActions, searchable, type Ctx } from "./registry";
import { rank, step, type Hit } from "./commandbar-rules";

let open: HTMLElement | null = null;
// What the last opening found, per account, shown at once next time while a fresh copy loads. It lives only in
// this tab's memory and is dropped when the site locks or signs out.
let kept: { userId: string; hits: Hit[] } | null = null;
export function forgetCommandBar(): void { kept = null; }

export function closeCommandBar(): void {
  open?.remove();
  open = null;
}

export function showCommandBar(ctx: Ctx, modules: Hit[]): void {
  if (open) { open.querySelector("input")?.focus(); return; }
  const before = document.activeElement as HTMLElement | null;
  const field = h("input", {
    type: "search", class: "cmd-field", placeholder: "Search or create", "aria-label": "Search or create",
    role: "combobox", "aria-expanded": "true", "aria-controls": "cmd-list", autocomplete: "off", spellcheck: "false",
  }) as HTMLInputElement;
  const list = h("ul", { class: "cmd-list", id: "cmd-list", role: "listbox", "aria-label": "Results" });
  const status = h("p", { class: "cmd-status", role: "status" });
  let loaded: Hit[] | null = kept && kept.userId === ctx.userId ? kept.hits : null;
  let failed = false;
  let missing: string[] = [];
  let busy = false;
  let at = -1;
  let rows: { label: string; detail: string; go: () => void }[] = [];

  const finish = () => { closeCommandBar(); if (before?.isConnected) before.focus(); };
  const go = (href: string) => { finish(); location.hash = href; };

  const draw = () => {
    const q = field.value.trim();
    const found = loaded ? rank(loaded.concat(modules), q) : rank(modules, q);
    rows = found.map((hit) => ({ label: hit.title, detail: hit.detail, go: () => go(hit.href) }));
    if (q) {
      for (const action of barActions()) {
        rows.push({ label: action.label(q), detail: "", go: () => void make(action.run, q) });
      }
    }
    at = rows.length ? Math.min(Math.max(at, 0), rows.length - 1) : -1;
    list.replaceChildren(...rows.map((r, i) => h("li", {
      id: `cmd-${i}`, role: "option", class: "cmd-row" + (i === at ? " on" : ""), "aria-selected": String(i === at),
      onclick: () => r.go(), onmousemove: () => { if (at !== i) { at = i; draw(); } },
    }, h("span", { class: "cmd-title" }, r.label), r.detail ? h("span", { class: "cmd-detail" }, r.detail) : null)));
    field.setAttribute("aria-activedescendant", at >= 0 ? `cmd-${at}` : "");
    if (!q) status.textContent = loaded ? "" : "Opening your items…";
    else if (!loaded && !failed) status.textContent = "Searching…";
    else if (failed && !loaded) status.textContent = "Search unavailable. Your query is still here.";
    else status.textContent = found.length ? "" : "No results";
    if (missing.length && loaded) status.textContent = (status.textContent ? status.textContent + " · " : "") + `Couldn’t search ${missing.join(" and ")}.`;
    retry.hidden = missing.length === 0;
  };

  const make = async (run: (ctx: Ctx, q: string) => Promise<string | null>, q: string) => {
    if (busy) return;
    busy = true;
    status.textContent = "Creating…";
    try {
      const href = await run(ctx, q);
      if (open !== scrim) return;
      if (href) go(href); else status.textContent = "That didn't save. Try again.";
    } catch {
      if (open === scrim) status.textContent = "That didn't save. Your query is still here.";
    } finally {
      busy = false;
    }
  };

  const load = async () => {
    failed = false;
    draw();
    const result = await searchable(ctx);
    if (open !== scrim) return;
    missing = result.failed;
    failed = missing.length > 0 && result.hits.length === 0;
    if (!failed) { loaded = result.hits; kept = { userId: ctx.userId, hits: result.hits }; }
    draw();
  };
  const retry = h("button", { type: "button", class: "quiet small-btn", hidden: true, onclick: () => void load() }, "Try again");

  field.addEventListener("input", () => { at = 0; draw(); });
  field.addEventListener("keydown", (e) => {
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault();
      at = step(at, rows.length, e.key === "ArrowDown" ? 1 : -1);
      draw();
      document.getElementById(`cmd-${at}`)?.scrollIntoView({ block: "nearest" });
    } else if (e.key === "Enter") {
      e.preventDefault();
      if (!busy) rows[at]?.go();
    }
  });

  const panel = h("div", { class: "cmd-panel", role: "dialog", "aria-modal": "true", "aria-label": "Command bar" },
    h("div", { class: "cmd-head" },
      h("span", { class: "cmd-name" }, "Command bar"),
      h("span", { class: "cmd-note" }, "Searched in this browser"),
      h("button", { type: "button", class: "quiet small-btn", onclick: finish }, "Esc")),
    field, status, retry, list,
    h("p", { class: "cmd-foot" }, "↑ ↓ to move · Return to open · Esc to close"));
  const scrim = h("div", { class: "cmd-scrim", onclick: (e: Event) => { if (e.target === scrim) finish(); } }, panel);
  scrim.addEventListener("keydown", (e) => {
    const k = e as KeyboardEvent;
    if (k.key === "Escape") { k.preventDefault(); finish(); return; }
    // Keep Tab inside the bar: the field, then its buttons, then back.
    if (k.key === "Tab") {
      const stops = Array.from(panel.querySelectorAll<HTMLElement>("input, button:not([hidden])"));
      const i = stops.indexOf(document.activeElement as HTMLElement);
      k.preventDefault();
      stops[(i + (k.shiftKey ? -1 : 1) + stops.length) % stops.length]?.focus();
    }
  });
  open = scrim;
  document.body.append(scrim);
  field.focus();
  void load();
}
