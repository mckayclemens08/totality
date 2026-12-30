// Hands out short-lived Cloudflare TURN passes, so a voice call works between two networks (D4 / GAP-04).
// CLOUDFLARE_TURN_KEY_ID and CLOUDFLARE_TURN_API_TOKEN are server secrets. Without them it says so and the
// app calls as it did before. `turn_pass_reserve` counts the passes; without its yes nothing is given.
import { type AuthUser, passedSecondStep, SECOND_STEP_HEADER } from "../_shared/second-step.ts";
import { createTurnCredentialsHandler, type Reservation } from "./lib.ts";

const supabaseURL = Deno.env.get("SUPABASE_URL");
const publicKey = Deno.env.get("SUPABASE_ANON_KEY");
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

const handler = createTurnCredentialsHandler({
  keyId: Deno.env.get("CLOUDFLARE_TURN_KEY_ID"),
  apiToken: Deno.env.get("CLOUDFLARE_TURN_API_TOKEN"),
  async authUser(authHeader: string) {
    if (!supabaseURL || !publicKey) return null;
    const res = await fetch(`${supabaseURL}/auth/v1/user`, {
      headers: { Authorization: authHeader, apikey: publicKey },
    });
    if (!res.ok) return null;
    const body = await res.json() as AuthUser;
    return typeof body.id === "string" && passedSecondStep(body, authHeader) ? { id: body.id } : null;
  },
  async reserve(owner: string) {
    if (!supabaseURL || !serviceKey) return "unavailable";
    const res = await fetch(`${supabaseURL}/rest/v1/rpc/turn_pass_reserve`, {
      method: "POST",
      headers: { apikey: serviceKey, Authorization: `Bearer ${serviceKey}`, "Content-Type": "application/json" },
      body: JSON.stringify({ p_owner: owner }),
    });
    return res.ok ? await res.json() as Reservation : "unavailable";
  },
});

Deno.serve(async (request) => {
  const answer = await handler(request);
  answer.headers.set(SECOND_STEP_HEADER, "1");
  return answer;
});
