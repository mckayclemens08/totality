import { type AuthUser, hasFreshTotp, passedSecondStep, SECOND_STEP_HEADER } from "../_shared/second-step.ts";
import { handle, type ReplaceArgs, type ReplaceOutcome } from "./lib.ts";

const url = Deno.env.get("SUPABASE_URL");
const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

const unauthorized = () =>
  new Response(null, { status: 401, headers: { "Cache-Control": "no-store", [SECOND_STEP_HEADER]: "1" } });

async function rpc(name: string, input: Record<string, unknown>): Promise<{ ok: boolean; status: number; body: unknown }> {
  const service = { apikey: serviceKey!, Authorization: `Bearer ${serviceKey}`, "Content-Type": "application/json" };
  const answer = await fetch(`${url}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: service,
    body: JSON.stringify(input),
    signal: AbortSignal.timeout(10_000),
  });
  const text = await answer.text();
  let parsed: unknown = null;
  if (text) {
    try { parsed = JSON.parse(text); } catch { parsed = null; }
  }
  return { ok: answer.ok, status: answer.status, body: parsed };
}

Deno.serve(async (request) => {
  if (!url || !anonKey || !serviceKey) return new Response(null, { status: 503 });
  const authorization = request.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) return unauthorized();

  const userResponse = await fetch(`${url}/auth/v1/user`, {
    headers: { Authorization: authorization, apikey: anonKey },
    signal: AbortSignal.timeout(10_000),
  });
  if (!userResponse.ok) return unauthorized();
  const account = await userResponse.json() as AuthUser;
  if (!passedSecondStep(account, authorization)) return unauthorized();

  const hasTwoFactor = Boolean(account.factors?.some((f) => f?.status === "verified"));
  return handle(
    request,
    { owner: account.id, hasTwoFactor, hasFreshTotp: hasFreshTotp(authorization) },
    {
      secret: serviceKey,
      now: Date.now,
      lookup: async (owner) => {
        const res = await rpc("key_backup_replace_lookup", { p_user: owner });
        if (!res.ok) throw new Error("lookup");
        return res.body as { key_id: string; reset_key: string } | null;
      },
      replace: async (args: ReplaceArgs): Promise<ReplaceOutcome> => {
        const res = await rpc("replace_key_backup", {
          p_owner: args.owner,
          p_expected_key_id: args.expectedKeyID,
          p_expected_reset_key: args.expectedResetKey,
          p_challenge_hash: args.challengeHash,
          p_key_id: args.keyID,
          p_backup: args.backup,
          p_reset_key: args.resetKey,
          p_two_factor_reset_key: args.twoFactorResetKey,
          p_has_fresh_totp: args.hasFreshTotp,
        });
        if (!res.ok) {
          const code = (res.body as { code?: unknown } | null)?.code;
          if (code === "PT403") return "fresh_code_needed";
          throw new Error("replace");
        }
        if (res.body === "replaced" || res.body === "conflict" || res.body === "replayed" || res.body === "refused") {
          return res.body;
        }
        throw new Error("replace");
      },
    },
  );
});
