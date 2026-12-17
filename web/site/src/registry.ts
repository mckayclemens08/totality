// The website's ModuleRegistry: how one module offers its content to another without either importing the
// other (module rule 7). A module registers what it can lend; another asks by its own name and gets
// ContentRefs back, shaped exactly as Swift encodes them.
export interface ContentRef {
  module: string; kind: string; id: string; keyRef: string; preview: { title: string; thumbnailKey?: string };
}
export interface Ctx { token: () => Promise<string>; userId: string }
type Provider = { module: string; for: string[]; attachable: (ctx: Ctx) => Promise<ContentRef[]> };

const providers: Provider[] = [];
export const register = (p: Provider): void => { providers.push(p); };
/** Everything other modules offer to `module`, for the "Attach from …" pickers. A provider that fails is left out. */
export async function attachable(module: string, ctx: Ctx): Promise<ContentRef[]> {
  const out: ContentRef[] = [];
  for (const p of providers.filter((x) => x.for.includes(module))) { try { out.push(...(await p.attachable(ctx))); } catch { /* left out */ } }
  return out;
}

// The command bar's sources (website canvas, ⌘K). Each module lists what it holds, already opened in this
// browser; the bar filters it here, so nothing typed leaves the browser.
export interface Hit { title: string; detail: string; href: string }
type Searcher = { module: string; list: (ctx: Ctx) => Promise<Hit[]> };
const searchers: Searcher[] = [];
export const registerSearch = (s: Searcher): void => { searchers.push(s); };
/** Every module's items. A module that fails is named in `failed` and left out. */
export async function searchable(ctx: Ctx): Promise<{ hits: Hit[]; failed: string[] }> {
  const hits: Hit[] = [];
  const failed: string[] = [];
  await Promise.all(searchers.map(async (s) => {
    try { hits.push(...(await s.list(ctx))); } catch { failed.push(s.module); }
  }));
  return { hits, failed };
}

/** Things the bar can make from what's typed, such as "Create task". `run` returns where to go after. */
export interface Action { label: (query: string) => string; run: (ctx: Ctx, query: string) => Promise<string | null> }
const actions: Action[] = [];
export const registerAction = (a: Action): void => { actions.push(a); };
export const barActions = (): readonly Action[] => actions;
