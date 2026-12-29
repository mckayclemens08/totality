// Atomic recovery-key replacement (ACC-05, Closing item 25).
// Requires BOTH a valid session (aal2 when 2FA is on) AND an Ed25519 signature by the OLD recovery key's
// password-reset credential over a one-time challenge naming the owner, old key ID, new key ID, backup
// digest, and new reset keys. When 2FA is on, a fresh TOTP (< 5 min) is required too. Logs nothing.
import { makeChallenge, sha256Hex, verifyChallenge, verifyEd25519 } from "../_shared/reset-challenge.ts";
import { SECOND_STEP_HEADER } from "../_shared/second-step.ts";

export interface LockedSecret {
  iv: string;
  ciphertext: string;
  mac: string;
}

export interface BackupPayload {
  keyID: string;
  check: LockedSecret;
  secret: LockedSecret;
}

export interface ReplaceArgs {
  owner: string;
  expectedKeyID: string;
  expectedResetKey: string;
  challengeHash: string;
  keyID: string;
  backup: BackupPayload;
  resetKey: string;
  twoFactorResetKey: string | null;
  hasFreshTotp: boolean;
}

export type ReplaceOutcome = "replaced" | "conflict" | "replayed" | "refused" | "fresh_code_needed";

export interface Deps {
  lookup: (owner: string) => Promise<{ key_id: string; reset_key: string } | null>;
  replace: (args: ReplaceArgs) => Promise<ReplaceOutcome>;
  secret: string;
  now: () => number;
}

export interface Caller {
  owner: string;
  hasTwoFactor: boolean;
  hasFreshTotp: boolean;
}

const CHALLENGE_DOMAIN = "totality/replace-key-backup/challenge/v1";
const MESSAGE_LABEL = "totality/replace-key-backup/v1";
const text = new TextEncoder();
const reply = (status: number, body?: unknown) =>
  new Response(body === undefined ? null : JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store", [SECOND_STEP_HEADER]: "1" },
  });

const isHex32 = (value: unknown): value is string => typeof value === "string" && /^[0-9a-f]{32}$/.test(value);
const isHex64 = (value: unknown): value is string => typeof value === "string" && /^[0-9a-f]{64}$/.test(value);
const isHex128 = (value: unknown): value is string => typeof value === "string" && /^[0-9a-f]{128}$/.test(value);
const isSecret = (value: unknown): value is LockedSecret => {
  if (typeof value !== "object" || value === null || Array.isArray(value)) return false;
  const obj = value as Record<string, unknown>;
  const keys = Object.keys(obj);
  if (keys.length !== 3 || !keys.every((k) => k === "iv" || k === "ciphertext" || k === "mac")) return false;
  return typeof obj.iv === "string" && typeof obj.ciphertext === "string" && typeof obj.mac === "string";
};
const isBackup = (value: unknown): value is BackupPayload => {
  if (typeof value !== "object" || value === null || Array.isArray(value)) return false;
  const obj = value as Record<string, unknown>;
  const keys = Object.keys(obj);
  if (keys.length !== 3 || !keys.every((k) => k === "keyID" || k === "check" || k === "secret")) return false;
  return isHex32(obj.keyID) && isSecret(obj.check) && isSecret(obj.secret);
};

/** Canonical SHA-256 hex matching Swift `KeyBackup.replacementDigest`. */
export async function backupDigest(backup: BackupPayload): Promise<string> {
  return await sha256Hex([
    backup.keyID,
    backup.check.iv,
    backup.check.ciphertext,
    backup.check.mac,
    backup.secret.iv,
    backup.secret.ciphertext,
    backup.secret.mac,
  ].join("\n"));
}

/** Exact bytes signed by the OLD recovery key's `PasswordResetKey`. */
export async function signedMessage(
  owner: string,
  challenge: string,
  oldKeyID: string,
  newKeyID: string,
  backupHash: string,
  newResetKey: string,
  newTwoFactorResetKey: string | null,
): Promise<Uint8Array<ArrayBuffer>> {
  return text.encode([
    MESSAGE_LABEL,
    owner.toLowerCase(),
    challenge,
    oldKeyID,
    newKeyID,
    backupHash,
    newResetKey,
    newTwoFactorResetKey ?? "",
  ].join("\n"));
}

export async function handle(request: Request, caller: Caller, deps: Deps): Promise<Response> {
  if (request.method !== "POST") return reply(405);
  const body = await request.text();
  if (body.length > 8_192) return reply(413);
  let input: Record<string, unknown> | null;
  try { input = JSON.parse(body); } catch { return reply(400); }
  if (!input || typeof input !== "object") return reply(400);

  const owner = caller.owner.toLowerCase();
  const oldKeyID = input.oldKeyID;
  if (!isHex32(oldKeyID)) return reply(400);

  try {
    if (input.step === "begin") {
      const challenge = await makeChallenge(CHALLENGE_DOMAIN, `${owner}\n${oldKeyID}`, deps.secret, deps.now());
      return reply(200, { challenge });
    }
    if (input.step !== "finish") return reply(400);

    const { challenge, backup, newResetKey, newTwoFactorResetKey, signature } = input;
    if (typeof challenge !== "string" || !/^[0-9a-f]{108}$/.test(challenge) ||
      !isBackup(backup) || backup.keyID === oldKeyID ||
      !isHex64(newResetKey) || !isHex128(signature)) return reply(400);
    if (newTwoFactorResetKey !== undefined && newTwoFactorResetKey !== null && !isHex64(newTwoFactorResetKey)) {
      return reply(400);
    }
    const tfKey = typeof newTwoFactorResetKey === "string" ? newTwoFactorResetKey : null;

    if (!await verifyChallenge(challenge, CHALLENGE_DOMAIN, `${owner}\n${oldKeyID}`, deps.secret, deps.now())) {
      return reply(410);
    }

    const held = await deps.lookup(owner);
    if (!held) return reply(403, { error: "refused" });
    if (held.key_id !== oldKeyID) return reply(409, { error: "conflict" });

    const digest = await backupDigest(backup);
    const message = await signedMessage(owner, challenge, oldKeyID, backup.keyID, digest, newResetKey, tfKey);
    if (!await verifyEd25519(held.reset_key, signature, message)) {
      return reply(403, { error: "refused" });
    }

    if (caller.hasTwoFactor && (!caller.hasFreshTotp || !tfKey)) {
      return reply(403, { error: "fresh_code_needed" });
    }

    const outcome = await deps.replace({
      owner,
      expectedKeyID: oldKeyID,
      expectedResetKey: held.reset_key,
      challengeHash: await sha256Hex(challenge),
      keyID: backup.keyID,
      backup,
      resetKey: newResetKey,
      twoFactorResetKey: tfKey,
      hasFreshTotp: caller.hasFreshTotp,
    });
    if (outcome === "replaced") return reply(200, { replaced: true });
    if (outcome === "conflict") return reply(409, { error: "conflict" });
    if (outcome === "fresh_code_needed") return reply(403, { error: "fresh_code_needed" });
    return reply(403, { error: "refused" });
  } catch {
    return reply(502);
  }
}
