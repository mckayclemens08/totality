import { articleCover, publicArticle } from "./net";
import { h } from "./dom";

const route = /^\/@([a-z0-9_]{1,40})\/(?:[a-z0-9-]+-)?([a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})\/?$/i;

function inline(source: string): (Node | string)[] {
  const pattern = /\[([^\]]+)\]\(([^ )]+)\)|\*\*([^*]+)\*\*|\*([^*]+)\*/g;
  const pieces: (Node | string)[] = [];
  let end = 0;
  for (const match of source.matchAll(pattern)) {
    const at = match.index ?? 0;
    pieces.push(source.slice(end, at));
    const [, label, address, bold, italic] = match;
    if (label && address) {
      let url: URL | undefined;
      try { url = new URL(address); } catch { /* Invalid links remain text. */ }
      pieces.push(url && ["https:", "http:", "mailto:"].includes(url.protocol)
        ? h("a", { href: url.href, rel: "nofollow noreferrer" }, label) : label);
    } else if (bold) {
      pieces.push(h("strong", {}, bold));
    } else {
      pieces.push(h("em", {}, italic));
    }
    end = at + match[0].length;
  }
  pieces.push(source.slice(end));
  return pieces;
}

export function blocks(markdown: string): Node[] {
  const result: Node[] = [];
  for (const block of markdown.split(/\n\s*\n/)) {
    for (const line of block.split("\n")) {
      const heading = /^(#{1,6})\s+(.+)$/.exec(line);
      const bullet = /^(?:[-*+]|\d+\.)\s+(.+)$/.exec(line);
      if (heading?.[1] && heading[2]) result.push(h(heading[1].length === 1 ? "h2" : "h3", {}, ...inline(heading[2])));
      else if (/^(?:---|\*\*\*|___)$/.test(line.trim())) result.push(h("hr", {}));
      else if (line.startsWith("> ")) result.push(h("blockquote", {}, ...inline(line.slice(2))));
      else if (bullet?.[1]) result.push(h("p", { class: "public-article-bullet" }, "• ", ...inline(bullet[1])));
      else if (line.trim()) result.push(h("p", {}, ...inline(line)));
    }
  }
  return result;
}

/** The one page every public thing opens in: an article, a published page or a form. Each has the same loading, unavailable and error states. */
export function publicShell(app: HTMLElement): { shell: HTMLElement; brand(): HTMLElement; state(words: string, action?: HTMLElement): void; loading(label: string): void } {
  const shell = h("main", { class: "public-article" });
  const brand = (): HTMLElement => h("a", { class: "brand", href: "/" }, "Totality");
  app.replaceChildren(shell);
  return {
    shell, brand,
    state: (words, action) => shell.replaceChildren(brand(), h("div", { class: "public-article-state", role: "status" }, h("p", {}, words), action ?? null)),
    loading: (label) => shell.replaceChildren(brand(), h("div", { class: "public-article-skeleton", role: "status", "aria-label": label },
      ...Array.from({ length: 6 }, () => h("i", {})))),
  };
}

export const homeLink = (): HTMLElement => h("a", { class: "button-link", href: "/" }, "Back to Totality");

/** Who an article is from. A group's says its name with the writer's username under it, always, because a group can
 *  call itself anything. A server that knows nothing of groups sends no name, and the writer's shows as before. */
export function byline(article: { author: string | null; handle: string; group_name?: string | null }, details: string):
  { group: string; initials: string; under: string } | { line: string } {
  const group = typeof article.group_name === "string" ? article.group_name.trim() : "";
  if (!group) return { line: `${article.author || article.handle} · ${details}` };
  const words = group.split(/\s+/);
  const letters = words.length > 1 ? words.slice(0, 2).map(word => [...word][0] ?? "") : [...group].slice(0, 1);
  return { group, initials: letters.join("").toUpperCase(), under: `by @${article.handle} · ${details}` };
}

function bylineView(from: ReturnType<typeof byline>): HTMLElement {
  if ("line" in from) return h("p", { class: "public-article-byline" }, from.line);
  return h("div", { class: "public-article-byline public-article-group" },
    h("span", { class: "public-article-mark", "aria-hidden": "true" }, from.initials),
    h("p", {}, h("strong", {}, from.group), h("span", {}, from.under)));
}

export async function showPublicArticle(app: HTMLElement): Promise<boolean> {
  const match = route.exec(location.pathname);
  if (!match) return false;
  const handle = (match[1] ?? "").toLowerCase(), id = (match[2] ?? "").toLowerCase();
  const { shell, brand, state, loading } = publicShell(app);

  const load = async (): Promise<void> => {
    loading("Loading article");
    try {
      const article = await publicArticle(handle, id);
      if (!article) {
        document.title = "Totality";
        state("This article is unavailable.", homeLink());
        return;
      }
      document.title = `${article.title} · Totality`;
      const words = article.body.trim().split(/\s+/).length;
      const stamp = new Date(article.edited_at ?? article.published_at).toLocaleDateString(undefined, { dateStyle: "medium" });
      const details = `${Math.max(1, Math.ceil(words / 220))} min read · ${article.edited_at ? "Edited " : ""}${stamp}`;
      const cover = article.cover_path ? h("div", { class: "public-article-cover" }) : undefined;
      shell.replaceChildren(
        brand(),
        ...cover ? [cover] : [],
        h("header", {}, h("h1", {}, article.title),
          article.subtitle ? h("p", { class: "public-article-subtitle" }, article.subtitle) : null,
          bylineView(byline(article, details))),
        h("article", {}, ...blocks(article.body)),
        h("footer", {},
          article.tags.length ? h("div", { class: "public-article-tags" }, ...article.tags.map(tag => h("span", {}, `#${tag}`))) : null,
          h("p", {}, "Public article · not encrypted")),
      );
      // The words never wait for the picture, and a picture that won't load leaves no empty box.
      if (cover) {
        const picture = await articleCover(handle, id).catch(() => undefined);
        if (picture) {
          const address = URL.createObjectURL(picture);
          const image = h("img", { src: address, alt: "", onload: () => URL.revokeObjectURL(address),
            onerror: () => { URL.revokeObjectURL(address); cover.remove(); } });
          cover.append(image);
        } else {
          cover.remove();
        }
      }
    } catch {
      state("Couldn’t load article", h("button", { onclick: () => { void load(); } }, "Try again"));
    }
  };
  await load();
  return true;
}
