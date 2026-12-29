// Replacing a forgotten password with the recovery key (docs/simpler-setup.md). The iPhone makes a signing key
// from the recovery key and signs a challenge with it, so the recovery key itself never comes here. Nobody is
// signed in, so nothing here says whether a username exists. It logs nothing.
import { makeChallenge, sha256Hex, verifyChallenge, verifyEd25519 } from "../_shared/reset-challenge.ts";

export interface Deps {
  /** The account and the public key on file for it, or null. */
  lookup: (username: string) => Promise<{ user: string; key: string } | null>;
  /** Takes a challenge, given as its hash, for good. False if it was used before or the key is no longer on file. */
  claim: (user: string, key: string, challenge: string) => Promise<boolean>;
  /** The password wasn't taken, so that claim is over with nothing changed. */
  refused: (user: string, challenge: string) => Promise<void>;
  /** False when the account server calls the password too weak. As it changes, the database takes the key off file, ends
   *  every session, and stops the recovery key standing in for an authenticator, all at once. */
  setPassword: (user: string, password: string) => Promise<boolean>;
  /** Signs challenges, so none has to be kept. */
  secret: string;
  now: () => number;
}

const CHALLENGE_DOMAIN = "totality/password-reset/challenge/v1";
const text = new TextEncoder();
const reply = (status: number, body?: unknown) =>
  new Response(body === undefined ? null : JSON.stringify(body), {
    status, headers: { "Cache-Control": "no-store", "Content-Type": "application/json" },
  });

/** What gets signed. Sources/TotalityCore/Crypto/TwoFactorResetKey.swift makes the same bytes. The new password's
 *  hash is in it, so a signature sets that password and no other. */
export async function signedMessage(username: string, challenge: string, password: string) {
  const hash = await sha256Hex(password);
  return text.encode(`totality/password-reset/v1\n${username}\n${challenge}\n${hash}`);
}

export async function handle(request: Request, deps: Deps): Promise<Response> {
  if (request.method !== "POST") return reply(405);
  const body = await request.text();
  if (body.length > 2_048) return reply(413);
  let input: { step?: unknown; username?: unknown; challenge?: unknown; signature?: unknown; password?: unknown } | null;
  try { input = JSON.parse(body); } catch { return reply(400); }
  const username = input?.username;
  if (typeof username !== "string" || !/^[a-z0-9_]{3,24}$/.test(username)) return reply(400);

  try {
    // The same answer for every username, without looking it up.
    if (input?.step === "begin") {
      return reply(200, { challenge: await makeChallenge(CHALLENGE_DOMAIN, username, deps.secret, deps.now()) });
    }
    const { challenge: given, signature, password } = input ?? {};
    if (input?.step !== "finish" || typeof given !== "string" || !/^[0-9a-f]{108}$/.test(given) ||
      typeof signature !== "string" || !/^[0-9a-f]{128}$/.test(signature) || typeof password !== "string") return reply(400);
    // The app's own limits. The account server checks the length again.
    if ([...password].length < 12 || text.encode(password).length > 72) return reply(422);
    if (!await verifyChallenge(given, CHALLENGE_DOMAIN, username, deps.secret, deps.now())) return reply(410);
    const held = await deps.lookup(username);
    // No account, no key on file and a wrong key all look the same.
    if (!held || !await verifyEd25519(held.key, signature, await signedMessage(username, given, password))) return reply(403);
    const used = await sha256Hex(given);
    if (!await deps.claim(held.user, held.key, used)) return reply(403);
    if (!await deps.setPassword(held.user, password)) {
      await deps.refused(held.user, used).catch(() => {});
      return reply(422);
    }
    return reply(204);
  } catch { return reply(502); }
}
