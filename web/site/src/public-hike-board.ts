import { publicHikeBoard, type PublicBoardRow } from "./net";
import { h } from "./dom";
import { parseBoardPath, currentSeason, clock } from "./hike-board-rules";

// A trail's public "Fastest up" board: Everyone times only, best per person, no dates (step 6 mockup, screen 25).
export async function showPublicHikeBoard(app: HTMLElement): Promise<boolean> {
  const board = parseBoardPath(location.pathname);
  if (!board) return false;
  document.title = `${board.title} · Fastest up · Totality`;
  let allTime = false;
  const list = h("ol", { class: "hike-board" });
  const status = h("p", { role: "status" });
  const season = h("button", { type: "button", class: "seg on", "aria-pressed": "true" }, "This season");
  const ever = h("button", { type: "button", class: "seg", "aria-pressed": "false" }, "All-time");
  let number = 0;

  const draw = (rows: PublicBoardRow[]) => {
    list.replaceChildren(...rows.map((r) => h("li", {},
      h("span", { class: "hike-board-rank" }, String(r.rank)),
      h("span", { class: "hike-board-name" }, r.display_name || `@${r.handle}`),
      h("span", { class: "hike-board-time" }, clock(r.seconds)))));
  };
  const load = async () => {
    const mine = ++number;
    status.textContent = "Loading times…";
    list.replaceChildren();
    try {
      const rows = await publicHikeBoard(board.ref, allTime ? null : currentSeason(new Date()));
      if (mine !== number) return;
      status.textContent = rows.length ? "" : allTime ? "No times yet." : "No times this season.";
      draw(rows);
    } catch {
      if (mine !== number) return;
      status.textContent = "Couldn’t load times. Check your connection and try again.";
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

  app.replaceChildren(h("main", { class: "public-article public-hike" },
    h("a", { href: "/" }, "Totality"),
    h("header", {},
      h("h1", {}, board.title),
      h("p", { class: "public-article-subtitle" }, "Fastest up · Public · Not encrypted")),
    h("div", { class: "hike-board-seg", role: "group", "aria-label": "Season" }, season, ever),
    status, list,
    h("footer", {}, "Times appear one day later. Hike dates are hidden.")));
  await load();
  return true;
}
