// Getting back in without the authenticator (docs/two-factor-security.md). The iPhone makes a signing key from
// the recovery key and signs a one-time challenge with it, so the recovery key itself never comes here. A
// password sign-in is needed as well as that signature. It logs nothing.
import { type AuthUser, sessionID } from "../_shared/second-step.ts";

export interface Deps {
  ready: boolean;
  /** The account behind a live session, or null. Throws if the account server can't be reached. */
  user: (authorization: string) => Promise<AuthUser | null>;
  begin: (user: string, session: string) => Promise<{ state: string; challenge?: string }>;
  /** Hands the challenge back once, whatever the answer turns out to be. */
  take: (user: string, session: string) => Promise<{ challenge: string; key: string } | null>;
  endOthers: (user: string, session: string) => Promise<void>;
  removeFactor: (user: string, factor: string) => Promise<void>;
}

const reply = (status: number, body?: unknown) =>
  new Response(body === undefined ? null : JSON.stringify(body), {
    status, headers: { "Cache-Control": "no-store", "Content-Type": "application/json" },
  });
const bytes = (hex: string) => Uint8Array.from(hex.match(/../g) ?? [], (pair) => parseInt(pair, 16));

/** What gets signed. Sources/TotalityCore/Crypto/TwoFactorResetKey.swift makes the same bytes. */
export const signedMessage = (user: string, challenge: string) =>
  new TextEncoder().encode(`totality/two-factor-reset/v1\n${user}\n${challenge}`);

async function signed(key: string, user: string, challenge: string, signature: string): Promise<boolean> {
  try {
    const pub = await crypto.subtle.importKey("raw", bytes(key), "Ed25519", false, ["verify"]);
    return await crypto.subtle.verify("Ed25519", pub, bytes(signature), signedMessage(user, challenge));
  } catch { return false; }
}

export async function handle(request: Request, deps: Deps): Promise<Response> {
  if (!deps.ready) return reply(503);
  // The app asks this before turning two-factor on, so nobody turns it on without a way back in.
  if (request.method === "GET") return reply(204);
  if (request.method !== "POST") return reply(405);
  const authorization = request.headers.get("Authorization") ?? "";
  if (!/^Bearer [A-Za-z0-9._-]{1,4096}$/.test(authorization)) return reply(401);
  const text = await request.text();
  if (text.length > 1_024) return reply(413);
  let input: { step?: unknown; signature?: unknown } | null;
  try { input = JSON.parse(text); } catch { return reply(400); }

  try {
    const user = await deps.user(authorization);
    const session = sessionID(authorization);
    if (!user || !session) return reply(401);

    if (input?.step === "begin") {
      const { state, challenge } = await deps.begin(user.id, session);
      if (state === "ready" && challenge) return reply(200, { challenge });
      return state === "limited" ? reply(429) : reply(409, { error: state });
    }
    if (input?.step !== "finish" || typeof input.signature !== "string" || !/^[0-9a-f]{128}$/.test(input.signature)) return reply(400);
    const held = await deps.take(user.id, session);
    if (!held) return reply(410);
    if (!await signed(held.key, user.id, held.challenge, input.signature)) return reply(403);
    // Other sessions first: if removing the authenticator then fails, the account is still locked, not open.
    await deps.endOthers(user.id, session);
    for (const factor of user.factors ?? []) await deps.removeFactor(user.id, factor.id);
    return reply(204);
  } catch { return reply(502); }
}
