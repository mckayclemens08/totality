// Edge endpoint for Groups invite links (docs/groups-invite-links-design.md).
// Verifies the caller's Supabase session, applies account/IP/link rate limits, checks Ed25519
// device and redemption-seed signatures via WebCrypto, computes versioned HMAC-SHA-256 lookup
// digests, forwards caller Matrix tokens (in memory only) to the guard for live room checks,
// and delegates atomic Postgres state changes to service_role-only RPCs.
// Never logs URLs, bodies, Matrix tokens, proofs, or previews.
import {
  createGroupInvitesHandler,
  httpGuardClient,
  jsonReply,
  parseHmacKeyRing,
  postgrestRpcClient,
} from "./lib.ts";
import { type AuthUser, passedSecondStep, SECOND_STEP_HEADER } from "../_shared/second-step.ts";

const supabaseURL = Deno.env.get("SUPABASE_URL");
const publicKey = Deno.env.get("SUPABASE_ANON_KEY");
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
const guardURL = Deno.env.get("GROUP_INVITE_GUARD_URL");
const guardSecret = Deno.env.get("GROUP_INVITE_GUARD_SECRET");

const keys = parseHmacKeyRing({
  primaryKey: Deno.env.get("GROUP_INVITE_HMAC_KEY"),
  primaryVersion: Deno.env.get("GROUP_INVITE_HMAC_KEY_VERSION"),
  previousKeys: Deno.env.get("GROUP_INVITE_HMAC_PREVIOUS_KEYS"),
});

const handleRule = /^[a-z0-9_]{3,24}$/;
const mxidRule = /^@[a-z0-9_]{3,24}:[^\s]+$/;

const ready = Boolean(
  supabaseURL && publicKey && serviceKey && keys
  && guardURL && guardSecret && guardSecret.length >= 32,
);

const handler = ready
  ? createGroupInvitesHandler({
      keys,
      async authUser(authHeader: string) {
        const res = await fetch(`${supabaseURL}/auth/v1/user`, {
          headers: { Authorization: authHeader, apikey: publicKey! },
        });
        if (!res.ok) return null;
        const body = await res.json() as AuthUser;
        return typeof body.id === "string" && passedSecondStep(body, authHeader) ? { id: body.id } : null;
      },
      async callerProfile(authHeader: string, userId: string) {
        // Read with the caller's own session token so profiles RLS applies here too.
        const res = await fetch(
          `${supabaseURL}/rest/v1/profiles?id=eq.${encodeURIComponent(userId)}&select=handle,mxid`,
          { headers: { Authorization: authHeader, apikey: publicKey! } },
        );
        if (!res.ok) return null;
        const [profile] = await res.json() as { handle?: unknown; mxid?: unknown }[];
        if (!profile || typeof profile.handle !== "string" || !handleRule.test(profile.handle)
            || typeof profile.mxid !== "string" || !mxidRule.test(profile.mxid)) {
          return null;
        }
        return { handle: profile.handle, mxid: profile.mxid };
      },
      rpc: postgrestRpcClient(supabaseURL!, serviceKey!),
      guard: httpGuardClient(guardURL!, guardSecret!),
    })
  : (_req: Request) => Promise.resolve(jsonReply(500));

Deno.serve(async (request) => {
  const answer = await handler(request);
  answer.headers.set(SECOND_STEP_HEADER, "1");
  return answer;
});
