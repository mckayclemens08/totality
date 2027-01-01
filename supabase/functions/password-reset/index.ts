import { handle } from "./lib.ts";

const url = Deno.env.get("SUPABASE_URL");
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
const service = { apikey: serviceKey!, Authorization: `Bearer ${serviceKey}`, "Content-Type": "application/json" };

async function rpc(name: string, input: Record<string, string>): Promise<unknown> {
  const answer = await fetch(`${url}/rest/v1/rpc/${name}`, {
    method: "POST", headers: service, body: JSON.stringify(input), signal: AbortSignal.timeout(10_000),
  });
  if (!answer.ok) throw new Error(name);
  const text = await answer.text();
  return text ? JSON.parse(text) : null;
}

Deno.serve((request) => {
  if (!url || !serviceKey) return new Response(null, { status: 503 });
  return handle(request, {
    secret: serviceKey,
    now: Date.now,
    attempt: async (account, address) => await rpc("password_reset_attempt", { p_account: account, p_address: address }) === true,
    lookup: async (username) => await rpc("password_reset_lookup", { p_username: username }) as { user: string; key: string } | null,
    claim: async (user, key, challenge) => await rpc("password_reset_claim", { p_user: user, p_key: key, p_challenge: challenge }) === true,
    refused: async (user, challenge) => { await rpc("password_reset_refused", { p_user: user, p_challenge: challenge }); },
    setPassword: async (user, password) => {
      const answer = await fetch(`${url}/auth/v1/admin/users/${encodeURIComponent(user)}`, {
        method: "PUT", headers: service, body: JSON.stringify({ password }), signal: AbortSignal.timeout(10_000),
      });
      await answer.body?.cancel();
      if (answer.status === 422) return false;
      if (!answer.ok) throw new Error("password");
      return true;
    },
  });
});
