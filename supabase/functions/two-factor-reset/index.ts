import type { AuthUser } from "../_shared/second-step.ts";
import { handle } from "./lib.ts";

const url = Deno.env.get("SUPABASE_URL");
const publicKey = Deno.env.get("SUPABASE_ANON_KEY");
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
const service = { apikey: serviceKey!, Authorization: `Bearer ${serviceKey}`, "Content-Type": "application/json" };

async function rpc(name: string, user: string, session: string): Promise<unknown> {
  const answer = await fetch(`${url}/rest/v1/rpc/${name}`, {
    method: "POST", headers: service, body: JSON.stringify({ p_user: user, p_session: session }), signal: AbortSignal.timeout(10_000),
  });
  if (!answer.ok) throw new Error(name);
  const text = await answer.text();
  return text ? JSON.parse(text) : null;
}

Deno.serve((request) => handle(request, {
  ready: Boolean(url && publicKey && serviceKey),
  user: async (authorization) => {
    const answer = await fetch(`${url}/auth/v1/user`, { headers: { Authorization: authorization, apikey: publicKey! }, signal: AbortSignal.timeout(10_000) });
    if (answer.status >= 400 && answer.status < 500) return null;
    if (!answer.ok) throw new Error("user");
    return await answer.json() as AuthUser;
  },
  begin: async (user, session) => await rpc("two_factor_reset_begin", user, session) as { state: string; challenge?: string },
  take: async (user, session) => await rpc("two_factor_reset_take", user, session) as { challenge: string; key: string } | null,
  endOthers: async (user, session) => { await rpc("two_factor_reset_end_others", user, session); },
  removeFactor: async (user, factor) => {
    const answer = await fetch(`${url}/auth/v1/admin/users/${encodeURIComponent(user)}/factors/${encodeURIComponent(factor)}`, {
      method: "DELETE", headers: service, signal: AbortSignal.timeout(10_000),
    });
    if (!answer.ok && answer.status !== 404) throw new Error("factor");
  },
}));
