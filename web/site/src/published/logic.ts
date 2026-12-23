// Published pages and public forms (docs/publishing-spec.md): pure helpers, tested without a browser.

export interface PublicQuestion { id: string; name: string; kind: string; required: boolean; options: string[] }

const slug = "[a-z0-9]+(?:-[a-z0-9]+)*/[a-z0-9]+(?:-[a-z0-9]+)*";
const pageRoute = new RegExp(`^/p/(${slug})/?$`, "i");
const formRoute = new RegExp(`^/f/(${slug})/?$`, "i");

export function route(path: string): { kind: "page" | "form"; slug: string } | undefined {
  const page = pageRoute.exec(path);
  if (page?.[1]) return { kind: "page", slug: page[1].toLowerCase() };
  const form = formRoute.exec(path);
  if (form?.[1]) return { kind: "form", slug: form[1].toLowerCase() };
  return undefined;
}

/** Only well-formed questions the server could have stored; anything else is left out. */
export function questions(value: unknown): PublicQuestion[] {
  if (!Array.isArray(value)) return [];
  return value.filter((q): q is PublicQuestion => !!q && typeof q === "object"
    && typeof q.id === "string" && typeof q.name === "string" && typeof q.kind === "string"
    && typeof q.required === "boolean" && Array.isArray(q.options) && q.options.every((o: unknown) => typeof o === "string"));
}

/** The answers to send: trimmed, empty ones left out, checkboxes as "true". Returns the names of missing required questions. */
export function answers(qs: PublicQuestion[], raw: Record<string, string | boolean>): { answers: Record<string, string>; missing: string[] } {
  const out: Record<string, string> = {};
  const missing: string[] = [];
  for (const q of qs) {
    const value = raw[q.id];
    const text = typeof value === "boolean" ? (value ? "true" : "") : (value ?? "").trim().slice(0, 2000);
    if (text) out[q.id] = text;
    else if (q.required) missing.push(q.name);
  }
  return { answers: out, missing };
}

export function submitMessage(result: string): string {
  switch (result) {
    case "sent": return "Thanks. Your answers were sent.";
    case "closed": return "This form is closed";
    case "busy": return "This form is busy. Try again in a minute.";
    case "unchecked": return "We couldn’t check that you’re a person. Try again.";
    default: return "Some answers don’t fit this form. Check them and try again.";
  }
}
