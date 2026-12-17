// The signed-in frame: a sidebar of modules and the module beside it (website canvas, Home and Reader boards).
// Only modules that exist are links. The rest wait, as the owner's order says: Reader, Mail, Calendar,
// Messages, Tasks, Photos.
import { h, svg } from "./dom";
import { showReader, stopReader, type Ctx } from "./reader/view";
import { showCalendar, stopCalendar } from "./calendar/view";
import { showTasks, stopTasks } from "./tasks/view";
import { showPhotos, stopPhotos } from "./photos/view";
import { showMail, stopMail } from "./mail/view";
import { showMessages, showGroups, stopMessages, endMessages } from "./messages/view";
import { showWeather, stopWeather } from "./weather/view";
import { showClock, stopClock } from "./clock/view";
import { showHikeBoard, stopHikeBoard } from "./hiking/board";
import { closeCommandBar, forgetCommandBar, showCommandBar } from "./commandbar";

interface Module { id: string; name: string; icon: string[]; ready: boolean; blurb: string }
const MODULES: Module[] = [
  { id: "reader", name: "Reader", icon: ["M4 4h7v16H4zM13 4h7v16h-7z"], ready: true, blurb: "Your docs and notes, opened in this browser." },
  { id: "mail", name: "Mail", icon: ["M3 5h18v14H3z", "m3 7 9 6 9-6"], ready: true, blurb: "Your inbox, read in this browser." },
  { id: "calendar", name: "Calendar", icon: ["M3 5h18v16H3z", "M3 10h18M8 3v4M16 3v4"], ready: true, blurb: "Your events by day, week and month." },
  { id: "messages", name: "Messages", icon: ["M21 12a8 8 0 0 1-11.6 7.1L4 20l1-4.6A8 8 0 1 1 21 12z"], ready: true, blurb: "Your chats, end-to-end encrypted." },
  { id: "groups", name: "Groups", icon: ["M15 7a4 4 0 1 1-8 0 4 4 0 1 1 8 0", "M3 21v-2a6 5 0 0 1 6-5h4a6 5 0 0 1 6 5v2", "M18 4q5 3 0 6M20 14q3 2 2 6"], ready: true, blurb: "Your groups' channels, end-to-end encrypted." },
  { id: "tasks", name: "Tasks", icon: ["M4 4h16v16H4z", "m8 12 3 3 5-6"], ready: true, blurb: "Today, Upcoming, lists and steps." },
  { id: "photos", name: "Photos", icon: ["M3 5h18v15H3z", "m21 17-5-5-9 8"], ready: true, blurb: "Your library, newest first." },
  { id: "weather", name: "Weather", icon: ["M7 18h10a4 4 0 0 0 .4-8A6 6 0 0 0 6 11.5 3.3 3.3 0 0 0 7 18z"], ready: true, blurb: "The forecast in your saved places." },
  { id: "clock", name: "Clock", icon: ["M12 21a8 8 0 1 0 0-16 8 8 0 0 0 0 16z", "M12 9v4l2 2", "M5 3 2 6M19 3l3 3"], ready: true, blurb: "Your world clock, presets and stopwatch." },
];
const HOME_ICON = ["M4 4h7v7H4zM13 4h7v7h-7zM4 13h7v7H4zM13 13h7v7h-7z"];

const icon = (paths: string[]) =>
  svg("svg", { width: "20", height: "20", viewBox: "0 0 24 24", fill: "none", stroke: "currentColor", "stroke-width": "2.2", "stroke-linecap": "round", "stroke-linejoin": "round", "aria-hidden": "true" },
    ...paths.map((d) => svg("path", { d })));

let listener: (() => void) | null = null;
let keys: ((e: KeyboardEvent) => void) | null = null;
export function teardownShell(): void {
  if (listener) removeEventListener("hashchange", listener);
  listener = null;
  if (keys) removeEventListener("keydown", keys);
  keys = null;
  closeCommandBar();
  forgetCommandBar();
  stopReader();
  stopCalendar();
  stopTasks();
  stopPhotos();
  stopWeather();
  stopClock();
  stopMail();
  void endMessages();
}

export function renderShell(into: HTMLElement, ctx: Ctx & { ownComputer: boolean }, username: string, onSignOut: () => void): void {
  teardownShell();
  const main = h("main", { class: "module", id: "module" });
  const nav = h("nav", { class: "side", "aria-label": "Modules" });

  const openBar = () => showCommandBar(ctx, [{ title: "Home", detail: "Open", href: "#/home" },
    ...MODULES.filter((m) => m.ready).map((m) => ({ title: m.name, detail: "Open", href: `#/${m.id}` }))]);
  keys = (e: KeyboardEvent) => {
    // An editor that uses ⌘K itself (the Reader's link prompt) has already handled it.
    if (e.defaultPrevented) return;
    if ((e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey && e.key.toLowerCase() === "k") { e.preventDefault(); openBar(); }
  };
  addEventListener("keydown", keys);
  const route = () => {
    const [, mod = "home", id = null] = location.hash.split("/");
    const current = mod === "reader" || mod === "calendar" || mod === "tasks" || mod === "photos" || mod === "mail" || mod === "messages" || mod === "groups" || mod === "weather" || mod === "clock" || mod === "hiking" ? mod : "home";
    nav.replaceChildren(
      h("div", { class: "brand" }, h("span", { class: "badge small" }, svg("svg", { width: "18", height: "18", viewBox: "0 0 24 24", "aria-hidden": "true" },
        ...[[12, 6], [6.5, 10], [17.5, 10], [8.5, 16.5], [15.5, 16.5]].map(([x, y]) => svg("circle", { cx: String(x), cy: String(y), r: "3.2" })), svg("circle", { cx: "12", cy: "12", r: "3" }))), h("span", { class: "brand-name" }, "Totality")),
      h("a", { href: "#/home", class: "nav-item" + (current === "home" ? " on" : ""), ...(current === "home" ? { "aria-current": "page" } : {}) }, icon(HOME_ICON), h("span", {}, "Home")),
      ...MODULES.map((m) => m.ready
        ? h("a", { href: `#/${m.id}`, class: "nav-item" + (current === m.id ? " on" : ""), ...(current === m.id ? { "aria-current": "page" } : {}) }, icon(m.icon), h("span", {}, m.name))
        : h("span", { class: "nav-item soon", "aria-disabled": "true" }, icon(m.icon), h("span", {}, m.name), h("span", { class: "soon-tag" }, "Soon"))),
      h("button", { type: "button", class: "nav-item cmd-open", onclick: openBar, "aria-keyshortcuts": "Meta+K Control+K" },
        icon(["M11 18a7 7 0 1 0 0-14 7 7 0 0 0 0 14z", "m20 20-4-4"]), h("span", {}, "Search"), h("kbd", { class: "cmd-kbd" }, "⌘K")),
      h("div", { class: "who" }, h("div", { class: "who-name" }, `@${username}`),
        h("button", { type: "button", class: "quiet small-btn", onclick: onSignOut }, "Sign out")));
    closeCommandBar();
    stopCalendar(); stopReader(); stopTasks(); stopPhotos(); stopWeather(); stopMail(); stopMessages(); stopClock(); stopHikeBoard();
    if (current === "hiking") { const [, , trail = null, slug = null] = location.hash.split("/"); void showHikeBoard(main, ctx, trail, slug); return; }
    if (current === "clock") { void showClock(main, ctx); return; }
    if (current === "reader") { void showReader(main, ctx, id && /^[0-9a-f-]{36}$/.test(id) ? id : null); return; }
    if (current === "calendar") { void showCalendar(main, ctx); return; }
    if (current === "mail") { const [, , m = null] = location.hash.split("/"); void showMail(main, ctx, m && /^[0-9a-f-]{36}$/.test(m) ? m : null); return; }
    if (current === "messages") { let room: string | null = null; try { room = id ? decodeURIComponent(id) : null; } catch { /* ignored */ } void showMessages(main, ctx, room && /^![A-Za-z0-9._~-]+:usetotality\.com$/.test(room) ? room : null); return; }
    if (current === "groups") {
      const [, , g = null, c = null, d = null] = location.hash.split("/");
      const room = (x: string | null) => { try { const r = x ? decodeURIComponent(x) : null; return r && /^![A-Za-z0-9._~-]+:usetotality\.com$/.test(r) ? r : null; } catch { return null; } };
      if (c === "doc") { void showGroups(main, ctx, room(g), null, room(d) ?? ""); return; }
      void showGroups(main, ctx, room(g), room(c)); return;
    }
    if (current === "photos") { void showPhotos(main, ctx); return; }
    if (current === "weather") { void showWeather(main, ctx); return; }
    if (current === "tasks") { const [, , v = null, t = null] = location.hash.split("/"); void showTasks(main, ctx, v && /^[a-z0-9-]+$/.test(v) ? v : null, t && /^[0-9a-f-]{36}$/.test(t) ? t : null); return; }
    main.replaceChildren(
      h("div", { class: "page-head" }, h("h1", {}, "Home")),
      h("div", { class: "tiles" }, ...MODULES.map((m) => m.ready
        ? h("a", { href: `#/${m.id}`, class: "tile" }, icon(m.icon), h("div", { class: "tile-name" }, m.name), h("div", { class: "sub" }, m.blurb))
        : h("div", { class: "tile soon", "aria-disabled": "true" }, icon(m.icon), h("div", { class: "tile-name" }, m.name), h("div", { class: "sub" }, "Coming to the website soon")))));
  };
  listener = route;
  addEventListener("hashchange", route);
  into.replaceChildren(h("div", { class: "shell" }, nav, main));
  route();
}
