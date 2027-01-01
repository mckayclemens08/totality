// Shared stateless HMAC challenge and Ed25519 signature helpers for recovery-key proofs.
// Used by both password-reset and replace-key-backup so there is one implementation.

export const CHALLENGE_GOOD_FOR_MS = 5 * 60_000;
const text = new TextEncoder();

export const bytesFromHex = (hex: string): Uint8Array<ArrayBuffer> =>
  Uint8Array.from(hex.match(/../g) ?? [], (pair) => parseInt(pair, 16));

export const hexFromBytes = (data: ArrayBuffer | Uint8Array): string =>
  [...new Uint8Array(data)].map((b) => b.toString(16).padStart(2, "0")).join("");

export async function sha256Hex(value: string): Promise<string> {
  return hexFromBytes(await crypto.subtle.digest("SHA-256", text.encode(value)));
}

const macKey = (secret: string) =>
  crypto.subtle.importKey("raw", text.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign", "verify"]);

const macBody = (domain: string, scope: string, head: string) =>
  text.encode(`${domain}\n${scope}\n${head}`);

/** Expiration timestamp, random nonce, and HMAC tied to `domain` and `scope`. */
export async function makeChallenge(
  domain: string,
  scope: string,
  secret: string,
  now: number,
  goodForMs = CHALLENGE_GOOD_FOR_MS,
): Promise<string> {
  const head = `${(now + goodForMs).toString(16).padStart(12, "0")}${hexFromBytes(crypto.getRandomValues(new Uint8Array(16)))}`;
  const tag = hexFromBytes(await crypto.subtle.sign("HMAC", await macKey(secret), macBody(domain, scope, head)));
  return head + tag;
}

/** Verifies the HMAC, scope, and expiration time of a previously issued challenge. */
export async function verifyChallenge(
  given: string,
  domain: string,
  scope: string,
  secret: string,
  now: number,
): Promise<boolean> {
  if (!/^[0-9a-f]{108}$/.test(given)) return false;
  const head = given.slice(0, 44);
  const valid = await crypto.subtle.verify(
    "HMAC",
    await macKey(secret),
    bytesFromHex(given.slice(44)),
    macBody(domain, scope, head),
  );
  return valid && parseInt(head.slice(0, 12), 16) >= now;
}

export async function verifyEd25519(
  publicKeyHex: string,
  signatureHex: string,
  message: Uint8Array<ArrayBuffer>,
): Promise<boolean> {
  if (!/^[0-9a-f]{64}$/.test(publicKeyHex) || !/^[0-9a-f]{128}$/.test(signatureHex)) return false;
  try {
    const pub = await crypto.subtle.importKey("raw", bytesFromHex(publicKeyHex), "Ed25519", false, ["verify"]);
    return await crypto.subtle.verify("Ed25519", pub, bytesFromHex(signatureHex), message);
  } catch {
    return false;
  }
}
