import { botCheck } from "../bot-protection";
import { h } from "../dom";
import { publicForm, publicPage, submitPublicForm } from "../net";
import { blocks, homeLink, publicShell } from "../public-article";
import { answers, questions, route, submitMessage, type PublicQuestion } from "./logic";

/** Shows a published page or public form for /p/… and /f/…, signed out. True when the path was one of them. */
export async function showPublished(app: HTMLElement): Promise<boolean> {
  const match = route(location.pathname);
  if (!match) return false;
  const view = publicShell(app);
  const load = async (): Promise<void> => {
    view.loading(match.kind === "page" ? "Loading page" : "Loading form");
    try {
      if (match.kind === "page") await page(view, match.slug);
      else await form(view, match.slug);
    } catch {
      view.state(match.kind === "page" ? "Couldn’t load page" : "Couldn’t load form", h("button", { onclick: () => { void load(); } }, "Try again"));
    }
  };
  await load();
  return true;
}

type View = ReturnType<typeof publicShell>;

async function page({ shell, brand, state }: View, slug: string): Promise<void> {
  const found = await publicPage(slug);
  if (!found) { state("This page is unavailable.", homeLink()); return; }
  document.title = found.group_name ? `${found.title} · ${found.group_name}` : found.title;
  const day = (iso: string) => new Date(iso).toLocaleDateString(undefined, { dateStyle: "medium" });
  const updated = day(found.updated_at) !== day(found.published_at) ? ` · Updated ${day(found.updated_at)}` : "";
  const stamp = day(found.published_at) + updated;
  shell.replaceChildren(
    brand(),
    h("header", {}, h("h1", {}, found.title), h("p", { class: "public-article-byline" }, found.group_name ? `${found.group_name} · Published by @${found.handle} · ${stamp}` : `@${found.handle} · ${stamp}`)),
    h("article", {}, ...blocks(found.body)),
    h("footer", {}, "Published with Totality"),
  );
}

function field(q: PublicQuestion): HTMLElement {
  const id = `q-${q.id}`;
  const label = h("label", { for: id }, q.required ? `${q.name} *` : q.name);
  let input: HTMLElement;
  if (q.kind === "select" && q.options.length) {
    input = h("select", { id, name: q.id, ...(q.required ? { required: "" } : {}) },
      h("option", { value: "" }, "Choose…"), ...q.options.map(o => h("option", { value: o }, o)));
  } else if (q.kind === "checkbox") {
    input = h("input", { id, name: q.id, type: "checkbox" });
    return h("p", { class: "public-form-check" }, input, label);
  } else {
    const type = q.kind === "number" ? "number" : q.kind === "date" ? "date" : q.kind === "link" ? "url" : "text";
    input = h("input", { id, name: q.id, type, maxlength: "2000", ...(q.required ? { required: "" } : {}) });
  }
  return h("p", { class: "public-form-field" }, label, input);
}

async function form({ shell, brand, state }: View, slug: string): Promise<void> {
  const found = await publicForm(slug);
  if (!found) { state("This form is unavailable.", homeLink()); return; }
  document.title = `${found.title} · ${found.group_name}`;
  const qs = questions(found.questions);
  const header = h("header", {}, h("h1", {}, found.title), h("p", { class: "public-article-byline" }, `${found.group_name} · Shared by @${found.handle}`));
  if (!found.accepting) { state(submitMessage("closed"), homeLink()); return; }
  // A field people never see; bots that fill it are dropped quietly.
  const trap = h("input", { name: "website", tabindex: "-1", autocomplete: "off", "aria-hidden": "true", class: "public-form-trap" }) as HTMLInputElement;
  const result = h("p", { role: "status" });
  const send = h("button", { type: "submit" }, "Send") as HTMLButtonElement;
  const formEl = h("form", { class: "public-form", novalidate: "" }, ...qs.map(field), trap,
    h("p", { class: "public-form-note" }, "Answers you send are stored on Totality’s server without end-to-end encryption until the form’s owner adds them to their database."),
    send, result) as HTMLFormElement;
  formEl.addEventListener("submit", async (event) => {
    event.preventDefault();
    const raw: Record<string, string | boolean> = {};
    for (const q of qs) {
      const el = formEl.elements.namedItem(q.id) as HTMLInputElement | HTMLSelectElement | null;
      if (el) raw[q.id] = el instanceof HTMLInputElement && el.type === "checkbox" ? el.checked : el.value;
    }
    const built = answers(qs, raw);
    if (built.missing.length) { result.textContent = `Fill in: ${built.missing.join(", ")}.`; return; }
    send.disabled = true;
    result.textContent = "Sending…";
    try {
      const check = await botCheck(formEl, "form");
      const outcome = await submitPublicForm(slug, built.answers, trap.value, check);
      result.textContent = submitMessage(outcome);
      if (outcome === "sent") formEl.replaceChildren(result);
    } catch {
      result.textContent = "Your answers didn’t send. Check your connection and try again.";
    } finally {
      send.disabled = false;
    }
  });
  shell.replaceChildren(brand(), header, formEl);
}
