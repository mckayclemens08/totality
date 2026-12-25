// Replacing a forgotten password with the recovery key (docs/simpler-setup.md). The iPhone makes a signing key
// from the recovery key and signs a challenge with it, so the recovery key itself never comes here. Nobody is
// signed in, so nothing here says whether a username exists. It logs nothing.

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

const GOOD_FOR = 5 * 60_000;
const text = new TextEncoder();
const reply = (status: number, body?: unknown) =>
  new Response(body === undefined ? null : JSON.stringify(body), {
    status, headers: { "Cache-Control": "no-store", "Content-Type": "application/json" },
  });
const bytes = (hex: string) => Uint8Array.from(hex.match(/../g) ?? [], (pair) => parseInt(pair, 16));
const hex = (data: ArrayBuffer | Uint8Array) => [...new Uint8Array(data)].map((b) => b.toString(16).padStart(2, "0")).join("");

/** What gets signed. Sources/TotalityCore/Crypto/TwoFactorResetKey.swift makes the same bytes. The new password's
 *  hash is in it, so a signature sets that password and no other. */
export async function signedMessage(username: string, challenge: string, password: string) {
  const hash = hex(await crypto.subtle.digest("SHA-256", text.encode(password)));
  return text.encode(`totality/password-reset/v1\n${username}\n${challenge}\n${hash}`);
}

const macKey = (secret: string) =>
  crypto.subtle.importKey("raw", text.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign", "verify"]);
const macBody = (username: string, head: string) => text.encode(`totality/password-reset/challenge/v1\n${username}\n${head}`);

/** When it runs out, some random bytes, and a mark only this function can make, tied to the username. */
async function challenge(username: string, deps: Deps): Promise<string> {
  const head = `${(deps.now() + GOOD_FOR).toString(16).padStart(12, "0")}${hex(crypto.getRandomValues(new Uint8Array(16)))}`;
  return head + hex(await crypto.subtle.sign("HMAC", await macKey(deps.secret), macBody(username, head)));
}

async function isOurs(given: string, username: string, deps: Deps): Promise<boolean> {
  const head = given.slice(0, 44);
  return await crypto.subtle.verify("HMAC", await macKey(deps.secret), bytes(given.slice(44)), macBody(username, head)) &&
    parseInt(head.slice(0, 12), 16) >= deps.now();
}

async function signed(key: string, signature: string, message: Uint8Array<ArrayBuffer>): Promise<boolean> {
  try {
    const pub = await crypto.subtle.importKey("raw", bytes(key), "Ed25519", false, ["verify"]);
    return await crypto.subtle.verify("Ed25519", pub, bytes(signature), message);
  } catch { return false; }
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
    if (input?.step === "begin") return reply(200, { challenge: await challenge(username, deps) });
    const { challenge: given, signature, password } = input ?? {};
    if (input?.step !== "finish" || typeof given !== "string" || !/^[0-9a-f]{108}$/.test(given) ||
      typeof signature !== "string" || !/^[0-9a-f]{128}$/.test(signature) || typeof password !== "string") return reply(400);
    // The app's own limits. The account server checks the length again.
    if ([...password].length < 12 || text.encode(password).length > 72) return reply(422);
    if (!await isOurs(given, username, deps)) return reply(410);
    const held = await deps.lookup(username);
    // No account, no key on file and a wrong key all look the same.
    if (!held || !await signed(held.key, signature, await signedMessage(username, given, password))) return reply(403);
    const used = hex(await crypto.subtle.digest("SHA-256", text.encode(given)));
    if (!await deps.claim(held.user, held.key, used)) return reply(403);
    if (!await deps.setPassword(held.user, password)) {
      await deps.refused(held.user, used).catch(() => {});
      return reply(422);
    }
    return reply(204);
  } catch { return reply(502); }
}
