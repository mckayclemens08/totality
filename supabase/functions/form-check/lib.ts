// The bot check for public forms (decision B11). Verifies Cloudflare Turnstile's answer and swaps it for a
// single-use pass, which public.public_form_submit spends. It logs nothing and keeps no address.
const SITE = "https://app.usetotality.com";
/** Where the check page lives. A pass for any other page is refused. */
const CHECK_HOST = "invite.usetotality.com";

export interface Deps {
  secret: string | undefined;
  verify: (secret: string, token: string) => Promise<{ success?: unknown; hostname?: unknown; action?: unknown }>;
  addPass: (pass: string) => Promise<boolean>;
}

const headers = {
  "Access-Control-Allow-Origin": SITE,
  "Access-Control-Allow-Headers": "apikey, content-type",
  "Access-Control-Allow-Methods": "POST",
  "Vary": "Origin",
  "Cache-Control": "no-store",
  "Content-Type": "application/json",
};
const reply = (status: number, body?: unknown) => new Response(body === undefined ? null : JSON.stringify(body), { status, headers });

export async function handle(request: Request, deps: Deps): Promise<Response> {
  if (request.method === "OPTIONS") return reply(204);
  if (request.method !== "POST") return reply(405);
  if (!deps.secret) return reply(503);
  const text = await request.text();
  if (text.length > 4_096) return reply(413);
  let token: unknown;
  try { token = (JSON.parse(text) as { token?: unknown } | null)?.token; } catch { return reply(400); }
  if (typeof token !== "string" || token.length === 0 || token.length > 2_048) return reply(400);
  let answer;
  try { answer = await deps.verify(deps.secret, token); } catch { return reply(502); }
  if (answer.success !== true || answer.hostname !== CHECK_HOST || answer.action !== "form") return reply(403);
  const pass = [...crypto.getRandomValues(new Uint8Array(32))].map((b) => b.toString(16).padStart(2, "0")).join("");
  return await deps.addPass(pass) ? reply(200, { pass }) : reply(502);
}
