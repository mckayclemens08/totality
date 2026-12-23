import { handle } from "./lib.ts";

const url = Deno.env.get("SUPABASE_URL");
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

Deno.serve((request) => handle(request, {
  secret: Deno.env.get("TURNSTILE_SECRET"),
  verify: async (secret, token) => {
    const answer = await fetch("https://challenges.cloudflare.com/turnstile/v0/siteverify", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ secret, response: token }),
      signal: AbortSignal.timeout(10_000),
    });
    return await answer.json();
  },
  addPass: async (pass) => {
    const added = await fetch(`${url}/rest/v1/rpc/public_form_pass_add`, {
      method: "POST",
      headers: { apikey: serviceKey!, Authorization: `Bearer ${serviceKey}`, "Content-Type": "application/json" },
      body: JSON.stringify({ p_pass: pass }),
    });
    return added.ok;
  },
}));
