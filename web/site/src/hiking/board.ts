// A trail's "Fastest up" board on the website (step 6 mockup, screen 25), read signed in: Everyone times, your
// own, and those shared with you. Best per person, never a date. The iPhone board links here.
import { h } from "../dom";
import * as net from "../net";
import type { Ctx } from "../registry";
import { clock, currentSeason, parseBoard } from "../hike-board-rules";

let number = 0;
export function stopHikeBoard(): void { number++; }

export async function showHikeBoard(into: HTMLElement, ctx: Ctx, id: string | null, slug: string | null): Promise<void> {
  const mine = ++number;
  const board = parseBoard(id, slug);
  if (!board) {
    into.replaceChildren(h("div", { class: "page-head" }, h("h1", {}, "Trail board")), h("p", { class: "sub" }, "This board's address isn't right."));
    return;
  }
  let allTime = false;
  const list = h("ol", { class: "hike-board" });
  const status = h("p", { role: "status", class: "sub" });
  const retry = h("button", { type: "button", class: "quiet small-btn", hidden: true }, "Try again");
  const season = h("button", { type: "button", class: "seg on", "aria-pressed": "true" }, "This season");
  const ever = h("button", { type: "button", class: "seg", "aria-pressed": "false" }, "All-time");

  const load = async () => {
    const at = ++number;
    status.textContent = "Loading times…";
    retry.hidden = true;
    list.replaceChildren();
    try {
      const rows = await net.hikeBoard(await ctx.token(), board.ref, allTime ? null : currentSeason(new Date()));
      if (at !== number) return;
      status.textContent = rows.length ? "" : allTime ? "No times yet." : "No times this season.";
      list.replaceChildren(...rows.map((r) => h("li", { class: r.mine ? "mine" : "" },
        h("span", { class: "hike-board-rank" }, String(r.rank)),
        h("span", { class: "hike-board-name" }, (r.display_name || `@${r.handle}`) + (r.mine ? " · You" : "")),
        h("span", { class: "hike-board-time" }, clock(r.seconds)))));
    } catch {
      if (at !== number) return;
      status.textContent = "Couldn’t load times. Check your connection and try again.";
      retry.hidden = false;
    }
  };
  const pick = (all: boolean) => {
    allTime = all;
    season.classList.toggle("on", !all); season.setAttribute("aria-pressed", String(!all));
    ever.classList.toggle("on", all); ever.setAttribute("aria-pressed", String(all));
    void load();
  };
  season.addEventListener("click", () => pick(false));
  ever.addEventListener("click", () => pick(true));
  retry.addEventListener("click", () => void load());

  if (mine !== number) return;
  document.title = `${board.title} · Fastest up · Totality`;
  into.replaceChildren(
    h("div", { class: "page-head" }, h("h1", {}, board.title)),
    h("p", { class: "sub" }, "Fastest up · Board results are not encrypted"),
    h("div", { class: "hike-board-seg", role: "group", "aria-label": "Season" }, season, ever),
    status, retry, list,
    h("p", { class: "sub" }, "Times appear one day later. Hike dates are hidden."));
  await load();
}
