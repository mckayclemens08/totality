// Edge function handing out short-lived Cloudflare TURN passes for voice calls (D4 / GAP-04).
// Owner supplies CLOUDFLARE_TURN_KEY_ID and CLOUDFLARE_TURN_API_TOKEN as server secrets later.
// Tracks durable monthly usage via Postgres RPC (`turn_usage_check_and_record`) and fails closed
// at 900 GB/month (Cloudflare free tier is 1,000 GB/month).
import { type AuthUser, passedSecondStep, SECOND_STEP_HEADER } from "../_shared/second-step.ts";
import { createTurnCredentialsHandler, MONTHLY_CAP_BYTES } from "./lib.ts";

const supabaseURL = Deno.env.get("SUPABASE_URL");
const publicKey = Deno.env.get("SUPABASE_ANON_KEY");
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
const keyId = Deno.env.get("CLOUDFLARE_TURN_KEY_ID");
const apiToken = Deno.env.get("CLOUDFLARE_TURN_API_TOKEN");

// Reserve an estimated hour of voice between measurements. This is not a hard traffic limit.
const ESTIMATED_BYTES_PER_PASS = 70 * 1024 * 1024;

function currentMonthKey(): string {
  const now = new Date();
  return `${now.getUTCFullYear()}-${String(now.getUTCMonth() + 1).padStart(2, "0")}`;
}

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
  async reserveMonthlyUsage() {
    if (!supabaseURL || !serviceKey) return "unavailable";
    try {
      const res = await fetch(`${supabaseURL}/rest/v1/rpc/turn_usage_check_and_record`, {
        method: "POST",
        headers: {
          apikey: serviceKey,
          Authorization: `Bearer ${serviceKey}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          p_month_key: currentMonthKey(),
          p_cap_bytes: MONTHLY_CAP_BYTES,
          p_bytes_per_pass: ESTIMATED_BYTES_PER_PASS,
        }),
      });
      if (!res.ok) return "unavailable";
      const rows = await res.json() as { allowed?: unknown }[];
      const row = Array.isArray(rows) ? rows[0] : rows;
      if (typeof row?.allowed !== "boolean") return "unavailable";
      return row.allowed ? "allowed" : "capped";
    } catch {
      return "unavailable";
    }
  },
});

Deno.serve(async (request) => {
  const answer = await handler(request);
  answer.headers.set(SECOND_STEP_HEADER, "1");
  return answer;
});
