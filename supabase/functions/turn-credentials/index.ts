// Edge function handing out short-lived Cloudflare TURN passes for voice calls (D4 / GAP-04).
// Owner supplies CLOUDFLARE_TURN_KEY_ID and CLOUDFLARE_TURN_API_TOKEN as server secrets later.
// Stops handing out passes at 900 GB/month (Cloudflare free tier is 1,000 GB/month).
import { type AuthUser, passedSecondStep, SECOND_STEP_HEADER } from "../_shared/second-step.ts";
import { createTurnCredentialsHandler } from "./lib.ts";

const supabaseURL = Deno.env.get("SUPABASE_URL");
const publicKey = Deno.env.get("SUPABASE_ANON_KEY");
const keyId = Deno.env.get("CLOUDFLARE_TURN_KEY_ID");
const apiToken = Deno.env.get("CLOUDFLARE_TURN_API_TOKEN");

const handler = createTurnCredentialsHandler({
  keyId,
  apiToken,
  async authUser(authHeader: string) {
    if (!supabaseURL || !publicKey) return null;
    const res = await fetch(`${supabaseURL}/auth/v1/user`, {
      headers: { Authorization: authHeader, apikey: publicKey },
    });
    if (!res.ok) return null;
    const body = await res.json() as AuthUser;
    return typeof body.id === "string" && passedSecondStep(body, authHeader) ? { id: body.id } : null;
  },
  async monthlyBytesUsed() {
    const raw = Deno.env.get("CLOUDFLARE_TURN_MONTHLY_BYTES");
    const parsed = raw ? Number(raw) : 0;
    return Number.isFinite(parsed) && parsed >= 0 ? parsed : 0;
  },
});

Deno.serve(async (request) => {
  const answer = await handler(request);
  answer.headers.set(SECOND_STEP_HEADER, "1");
  return answer;
});
