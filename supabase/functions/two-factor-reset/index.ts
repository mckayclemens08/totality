import { type AuthUser, SECOND_STEP_HEADER } from "../_shared/second-step.ts";
import { handle } from "./lib.ts";

const url = Deno.env.get("SUPABASE_URL");
const publicKey = Deno.env.get("SUPABASE_ANON_KEY");
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
const NOBODY = "00000000-0000-4000-8000-000000000000";
const service = { apikey: serviceKey!, Authorization: `Bearer ${serviceKey}`, "Content-Type": "application/json" };

async function rpc(name: string, user: string, session: string): Promise<unknown> {
  const answer = await fetch(`${url}/rest/v1/rpc/${name}`, {
    method: "POST", headers: service, body: JSON.stringify({ p_user: user, p_session: session }), signal: AbortSignal.timeout(10_000),
  });
  if (!answer.ok) throw new Error(name);
  const text = await answer.text();
  return text ? JSON.parse(text) : null;
}

let readyUntil = 0;

/** Each part has to answer for itself. Nothing here changes anything. */
async function ready(): Promise<boolean> {
  if (!url || !publicKey || !serviceKey) return false;
  if (Date.now() < readyUntil) return true;
  const signal = AbortSignal.timeout(10_000);
  const database = await fetch(`${url}/rest/v1/rpc/two_factor_ready`, { method: "POST", headers: service, body: "{}", signal });
  if (!database.ok || await database.json() !== true) return false;
  // Asking about an account that doesn't exist shows the admin side is there and takes this key.
  const admin = await fetch(`${url}/auth/v1/admin/users/${NOBODY}/factors`, { headers: service, signal });
  if (admin.status !== 404 || (await admin.json().catch(() => null))?.error_code !== "user_not_found") return false;
  for (const name of ["matrix-login", "group-invites"]) {
    const answer = await fetch(`${url}/functions/v1/${name}`, { headers: { apikey: publicKey }, signal });
    await answer.body?.cancel();
    if (answer.headers.get(SECOND_STEP_HEADER) !== "1") return false;
  }
  readyUntil = Date.now() + 5 * 60_000;
  return true;
}

Deno.serve((request) => handle(request, {
  ready,
  user: async (authorization) => {
    const answer = await fetch(`${url}/auth/v1/user`, { headers: { Authorization: authorization, apikey: publicKey! }, signal: AbortSignal.timeout(10_000) });
    if (answer.status >= 400 && answer.status < 500) return null;
    if (!answer.ok) throw new Error("user");
    return await answer.json() as AuthUser;
  },
  begin: async (user, session) => await rpc("two_factor_reset_begin", user, session) as { state: string; challenge?: string },
  take: async (user, session) => await rpc("two_factor_reset_take", user, session) as { challenge: string; key: string } | null,
  endOthers: async (user, session) => await rpc("two_factor_reset_end_others", user, session) as string[],
  finish: async (user, session) => await rpc("two_factor_reset_finish", user, session) === true,
  removeFactor: async (user, factor) => {
    const answer = await fetch(`${url}/auth/v1/admin/users/${encodeURIComponent(user)}/factors/${encodeURIComponent(factor)}`, {
      method: "DELETE", headers: service, signal: AbortSignal.timeout(10_000),
    });
    // Already gone is fine; any other refusal isn't. `finish` checks what's really left either way.
    if (answer.ok) return;
    if (answer.status !== 404 || (await answer.json().catch(() => null))?.error_code !== "mfa_factor_not_found") throw new Error("factor");
  },
}));
