import { publicArticle } from "./net";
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

export async function showPublicArticle(app: HTMLElement): Promise<boolean> {
  const match = route.exec(location.pathname);
  if (!match) return false;
  const shell = h("main", { class: "public-article" }, h("a", { href: "/" }, "Totality"));
  const status = h("p", { role: "status" }, "Loading article…");
  shell.append(status);
  app.replaceChildren(shell);

  try {
    const article = await publicArticle(match[1] ?? "", match[2] ?? "");
    if (!article) {
      status.textContent = "This article is unavailable.";
      return true;
    }
    status.remove();
    document.title = `${article.title} · Totality`;
    const words = article.body.trim().split(/\s+/).length;
    const stamp = new Date(article.edited_at ?? article.published_at).toLocaleDateString(undefined, { dateStyle: "medium" });
    const details = `${article.author || article.handle} · ${Math.max(1, Math.ceil(words / 220))} min read · ${article.edited_at ? "Edited " : ""}${stamp}`;
    shell.append(
      h("header", {}, h("h1", {}, article.title), ...article.subtitle ? [h("p", { class: "public-article-subtitle" }, article.subtitle)] : [],
        h("p", { class: "public-article-byline" }, details)),
      h("article", {}, ...blocks(article.body)),
      h("footer", {}, article.tags.length ? article.tags.map(tag => `#${tag}`).join("  ") : "Public article"),
    );
  } catch {
    status.textContent = "The article couldn’t load. Refresh to try again.";
  }
  return true;
}
