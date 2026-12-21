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

  const workspace = h("div", { class: "hike-workspace" }, list);
  const review = h("section", { class: "card hike-review", "aria-label": "Send report for review" });
  const reasons = [["speed", "Unlikely walking speed"], ["wrong_climb", "Wrong climb"], ["other", "Other issue"]] as const;

  const flag = (row: net.BoardRow, trigger: HTMLButtonElement) => {
    const at = number;
    let selected: typeof reasons[number][0] = "speed";
    const choices = reasons.map(([value, label]) => h("button", {
      type: "button", class: "quiet", "aria-pressed": String(value === selected),
      onclick: () => {
        selected = value;
        choices.forEach((button, i) => {
          const [key, title] = reasons[i]!;
          button.setAttribute("aria-pressed", String(key === selected));
          button.textContent = title + (key === selected ? " ✓" : "");
        });
      },
    }, label + (value === selected ? " ✓" : "")));
    const error = h("div", { role: "alert" });
    const close = () => { review.remove(); trigger.focus(); };
    const cancel = h("button", { type: "button", class: "quiet", onclick: close }, "Cancel");
    const send = h("button", { type: "button", onclick: async () => {
      if (send.disabled || at !== number) return;
      const controls = [...choices, send, cancel, ...Array.from(list.querySelectorAll("button"))];
      controls.forEach(b => b.disabled = true);
      error.textContent = "";
      try {
        const token = await ctx.token();
        if (at !== number) return;
        await net.flagHikeTime(token, row.time_id, selected);
        if (at !== number) return;
        status.textContent = "Report sent for review.";
        controls.forEach(b => b.disabled = false);
        close();
      } catch {
        if (at !== number) return;
        controls.forEach(b => b.disabled = false);
        error.textContent = "Couldn’t send report. Try again.";
      }
    } }, "Send report");
    review.replaceChildren(h("h2", {}, "Send report for review"),
      h("strong", {}, (row.display_name || `@${row.handle}`) + " · " + clock(row.seconds)),
      h("div", { class: "sub" }, board.title), ...choices,
      h("div", { class: "sub" }, "Reports go to reviewers and are not encrypted."), error, send, cancel);
    workspace.append(review);
    choices[0]!.focus();
  };

  const load = async () => {
    review.remove();
    const at = ++number;
    status.textContent = "Loading times…";
    retry.hidden = true;
    list.replaceChildren();
    try {
      const rows = await net.hikeBoard(await ctx.token(), board.ref, allTime ? null : currentSeason(new Date()));
      if (at !== number) return;
      status.textContent = rows.length ? "" : allTime ? "No times yet." : "No times this season.";
      list.replaceChildren(...rows.map((r) => {
        const button = h("button", { type: "button", class: "quiet small-btn", onclick: () => flag(r, button) }, "Flag time");
        return h("li", { class: r.mine ? "mine" : "" },
          h("span", { class: "hike-board-rank" }, String(r.rank)),
          h("span", { class: "hike-board-name" }, (r.display_name || `@${r.handle}`) + (r.mine ? " · You" : ""),
            h("br"), h("span", { class: "hike-board-time" }, clock(r.seconds))),
          r.mine ? null : button);
      }));
    } catch {
      if (at !== number) return;
      status.textContent = "Sign in to view trail boards, or check your connection and try again.";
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
    status, retry, workspace,
    h("p", { class: "sub" }, "Times appear one day later. Hike dates are hidden."));
  await load();
}
