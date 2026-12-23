// Pure helpers and testable HTTP handler for the group-invites Edge function.
// Never logs URLs, request bodies, Matrix tokens, proofs, or encrypted previews.

export const UNUSABLE_CODE_MESSAGE =
  "This invite link isn't working. Ask whoever sent it for a new one.";

export const MAX_BODY_BYTES = 32 * 1024;
export const ALLOWED_MAX_USES = new Set([1, 5, 25]);
export const ALLOWED_TTL_SECONDS = new Set([24 * 60 * 60, 7 * 24 * 60 * 60, 30 * 24 * 60 * 60]);
export const MAX_PROOF_DEADLINE_SKEW_SECONDS = 300;

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// Rooms made since room version 12 are a 43-character hash with no ":server" part.
const ROOM_ID_RE = /^!(?:[^:\s]+:[^\s]+|[A-Za-z0-9_-]{43})$/;
const MXID_RE = /^@[a-z0-9_]{3,24}:[^\s]+$/;
const EVENT_ID_RE = /^\$[^\s]+$/;
const B64URL_RE = /^[A-Za-z0-9_-]+$/;
const encoder = new TextEncoder();

export interface HmacKeyEntry {
  version: number;
  raw: Uint8Array;
}

export interface HmacKeyRing {
  current: HmacKeyEntry;
  all: HmacKeyEntry[];
}

export function jsonReply(status: number, body?: unknown): Response {
  return new Response(body === undefined ? null : JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json",
      "Cache-Control": "no-store",
      "Referrer-Policy": "no-referrer",
      "X-Content-Type-Options": "nosniff",
    },
  });
}

export function unusableCodeReply(): Response {
  return jsonReply(404, { error: "unusable", message: UNUSABLE_CODE_MESSAGE });
}

export function encodeBase64Url(bytes: Uint8Array): string {
  let binary = "";
  for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
  return btoa(binary).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
}

/** Strict canonical unpadded base64url decode. Re-encodes to reject non-canonical padding bits. */
export function decodeCanonicalBase64Url(value: unknown, expectedBytes?: number): Uint8Array | null {
  if (typeof value !== "string" || value.length === 0 || !B64URL_RE.test(value)) return null;
  if (value.length % 4 === 1) return null;
  const padded = value.replaceAll("-", "+").replaceAll("_", "/") +
    "=".repeat((4 - (value.length % 4)) % 4);
  let binary: string;
  try {
    binary = atob(padded);
  } catch {
    return null;
  }
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  if (encodeBase64Url(bytes) !== value) return null;
  if (expectedBytes !== undefined && bytes.length !== expectedBytes) return null;
  return bytes;
}

export function decodeKeyBytes(raw: string): Uint8Array | null {
  if (/^[0-9a-f]{64}$/i.test(raw)) {
    const out = new Uint8Array(32);
    for (let i = 0; i < 32; i++) out[i] = parseInt(raw.slice(i * 2, i * 2 + 2), 16);
    return out;
  }
  const b64url = raw.replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
  return decodeCanonicalBase64Url(b64url, 32);
}

/** Parses active HMAC key ring; returns null (fail closed) on missing or invalid keys. */
export function parseHmacKeyRing(env: {
  primaryKey?: string;
  primaryVersion?: string;
  previousKeys?: string;
}): HmacKeyRing | null {
  if (!env.primaryKey) return null;
  const primaryBytes = decodeKeyBytes(env.primaryKey.trim());
  if (!primaryBytes) return null;
  const versionRaw = env.primaryVersion?.trim() ?? "1";
  if (!/^\d+$/.test(versionRaw)) return null;
  const version = Number(versionRaw);
  if (!Number.isSafeInteger(version) || version < 1 || version > 32767) return null;

  const current: HmacKeyEntry = { version, raw: primaryBytes };
  const all: HmacKeyEntry[] = [current];
  const seen = new Set<number>([version]);

  if (env.previousKeys && env.previousKeys.trim().length > 0) {
    let parsed: unknown;
    try {
      parsed = JSON.parse(env.previousKeys);
    } catch {
      return null;
    }
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return null;
    for (const [k, v] of Object.entries(parsed)) {
      if (!/^\d+$/.test(k) || typeof v !== "string") return null;
      const ver = Number(k);
      if (!Number.isSafeInteger(ver) || ver < 1 || ver > 32767 || seen.has(ver)) return null;
      const keyBytes = decodeKeyBytes(v.trim());
      if (!keyBytes) return null;
      seen.add(ver);
      all.push({ version: ver, raw: keyBytes });
    }
  }
  all.sort((a, b) => b.version - a.version);
  return { current, all };
}

export function constantTimeEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}

export function toPgBytea(bytes: Uint8Array): string {
  let hex = "\\x";
  for (let i = 0; i < bytes.length; i++) hex += bytes[i].toString(16).padStart(2, "0");
  return hex;
}

export function fromPgBytea(value: unknown): Uint8Array | null {
  if (value instanceof Uint8Array) return value;
  if (typeof value !== "string") return null;
  if (value.startsWith("\\x") || value.startsWith("\\X")) {
    const hex = value.slice(2);
    if (hex.length % 2 !== 0 || !/^[0-9a-f]*$/i.test(hex)) return null;
    const out = new Uint8Array(hex.length / 2);
    for (let i = 0; i < out.length; i++) out[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
    return out;
  }
  return decodeCanonicalBase64Url(value.replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", ""));
}

export function uint32BE(n: number): Uint8Array {
  const buf = new Uint8Array(4);
  new DataView(buf.buffer).setUint32(0, n, false);
  return buf;
}

export function uint64BE(n: number): Uint8Array {
  const buf = new Uint8Array(8);
  new DataView(buf.buffer).setBigUint64(0, BigInt(n), false);
  return buf;
}

export function concatBytes(parts: Uint8Array[]): Uint8Array {
  let total = 0;
  for (const p of parts) total += p.length;
  const out = new Uint8Array(total);
  let offset = 0;
  for (const p of parts) {
    out.set(p, offset);
    offset += p.length;
  }
  return out;
}

export function encodeLengthPrefixed(parts: Uint8Array[]): Uint8Array {
  const framed: Uint8Array[] = [];
  for (const p of parts) {
    framed.push(uint32BE(p.length), p);
  }
  return concatBytes(framed);
}

/** Versioned HMAC-SHA-256 lookup digest over the decoded invite code with a purpose prefix. */
export async function computeLookupDigest(
  keyBytes: Uint8Array,
  version: number,
  codeBytes: Uint8Array,
): Promise<Uint8Array> {
  const key = await crypto.subtle.importKey(
    "raw",
    keyBytes,
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const purpose = encoder.encode(`totality/group-invite/lookup-digest/v${version}\0`);
  const mac = await crypto.subtle.sign("HMAC", key, concatBytes([purpose, codeBytes]));
  return new Uint8Array(mac);
}

export interface ImmutableLinkFields {
  linkId: string;
  groupRoomId: string;
  creatorId: string;
  creatorMxid: string;
  role: string;
  expiresAtSec: number;
  maxUses: number;
  authorityGeneration: number;
  redemptionPub: Uint8Array;
  previewNonce: Uint8Array;
  sealedPreview: Uint8Array;
}

function immutableFieldParts(fields: ImmutableLinkFields): Uint8Array[] {
  return [
    encoder.encode(fields.linkId.toLowerCase()),
    encoder.encode(fields.groupRoomId),
    encoder.encode(fields.creatorId.toLowerCase()),
    encoder.encode(fields.creatorMxid),
    encoder.encode(fields.role),
    uint64BE(fields.expiresAtSec),
    uint32BE(fields.maxUses),
    uint64BE(fields.authorityGeneration),
    fields.redemptionPub,
    fields.previewNonce,
    fields.sealedPreview,
  ];
}

export function creatorSignedMessage(fields: ImmutableLinkFields): Uint8Array {
  return encodeLengthPrefixed([
    encoder.encode("totality/group-invite/create/v1"),
    ...immutableFieldParts(fields),
  ]);
}

export async function computeAuthHash(fields: ImmutableLinkFields): Promise<Uint8Array> {
  const msg = encodeLengthPrefixed([
    encoder.encode("totality/group-invite/auth-hash/v1"),
    ...immutableFieldParts(fields),
  ]);
  return new Uint8Array(await crypto.subtle.digest("SHA-256", msg));
}

export interface RedeemProofFields {
  authHash: Uint8Array;
  requestId: string;
  applicantId: string;
  applicantMxid: string;
  challenge: string;
  proofDeadlineSec: number;
}

export function redeemSignedMessage(
  purpose: "totality/group-invite/redeem-seed/v1" | "totality/group-invite/redeem-device/v1",
  fields: RedeemProofFields,
): Uint8Array {
  return encodeLengthPrefixed([
    encoder.encode(purpose),
    fields.authHash,
    encoder.encode(fields.requestId.toLowerCase()),
    encoder.encode(fields.applicantId.toLowerCase()),
    encoder.encode(fields.applicantMxid),
    encoder.encode(fields.challenge),
    uint64BE(fields.proofDeadlineSec),
  ]);
}

export async function verifyEd25519(
  publicKey: Uint8Array,
  signature: Uint8Array,
  message: Uint8Array,
): Promise<boolean> {
  if (publicKey.length !== 32 || signature.length !== 64) return false;
  try {
    const key = await crypto.subtle.importKey(
      "raw",
      publicKey,
      { name: "Ed25519" },
      false,
      ["verify"],
    );
    return await crypto.subtle.verify("Ed25519", key, signature, message);
  } catch {
    return false;
  }
}

export class SlidingWindowLimiter {
  private readonly hits = new Map<string, number[]>();

  constructor(
    private readonly windowMs: number,
    private readonly maxHits: number,
    private readonly clock: () => number = Date.now,
    private readonly maxKeys = 2000,
  ) {}

  allow(key: string): boolean {
    const now = this.clock();
    const recent = (this.hits.get(key) ?? []).filter((t) => now - t < this.windowMs);
    if (recent.length >= this.maxHits) {
      this.hits.set(key, recent);
      return false;
    }
    recent.push(now);
    this.hits.set(key, recent);
    if (this.hits.size > this.maxKeys) {
      for (const [k, times] of this.hits) {
        if (!times.some((t) => now - t < this.windowMs)) this.hits.delete(k);
      }
    }
    return true;
  }
}

export interface GuardClient {
  checkAdminAuthority(params: {
    userId: string;
    userMxid?: string;
    groupRoomId: string;
    matrixToken: string;
    expectedAuthorityGeneration?: number;
  }): Promise<{ ok: boolean; authorityGeneration?: number }>;

  checkCreatorAuthority(params: {
    creatorId: string;
    groupRoomId: string;
    authorityGeneration: number;
    matrixToken: string;
    callerId?: string;
  }): Promise<boolean>;

  checkLinkStatus(params: {
    linkId: string;
    creatorId: string;
    creatorMxid?: string;
    groupRoomId: string;
    authorityGeneration: number;
  }): Promise<boolean>;

  reserveAndVerifyChallenge(params: {
    applicantId: string;
    applicantMxid?: string;
    creatorMxid?: string;
    linkId: string;
    requestId: string;
    challenge: string;
    authHash: string;
    proofDeadlineSec: number;
    groupRoomId?: string;
    creatorId?: string;
    authorityGeneration?: number;
    maxUses?: number;
    expiresAtSec?: number;
  }): Promise<{ ok: boolean; receipt?: string }>;

  recordRevocation(params: {
    linkId: string;
    groupRoomId: string;
    actorId: string;
    actorMxid?: string;
    matrixToken: string;
  }): Promise<boolean>;
}

export function httpGuardClient(url: string, secret: string, fetcher: typeof fetch = fetch): GuardClient {
  const base = url.replace(/\/+$/, "");
  async function post<T>(path: string, payload: unknown): Promise<T | null> {
    try {
      const res = await fetcher(`${base}${path}`, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "X-Gate-Secret": secret,
        },
        body: JSON.stringify(payload),
        signal: AbortSignal.timeout(8_000),
      });
      if (!res.ok) return null;
      return await res.json() as T;
    } catch {
      return null;
    }
  }
  return {
    async checkAdminAuthority(params) {
      const res = await post<{ allowed?: boolean; authorityGeneration?: number }>(
        "/group-invites/authority",
        params,
      );
      return res?.allowed === true
        ? { ok: true, authorityGeneration: res.authorityGeneration }
        : { ok: false };
    },
    async checkCreatorAuthority(params) {
      const res = await post<{ valid?: boolean }>("/group-invites/creator-authority", params);
      return res?.valid === true;
    },
    async checkLinkStatus(params) {
      const res = await post<{ usable?: boolean }>("/group-invites/link-status", params);
      return res?.usable === true;
    },
    async reserveAndVerifyChallenge(params) {
      const res = await post<{ ok?: boolean; receipt?: string }>("/group-invites/redeem", params);
      if (res?.ok !== true || typeof res.receipt !== "string" || res.receipt.length < 16) {
        return { ok: false };
      }
      return { ok: true, receipt: res.receipt };
    },
    async recordRevocation(params) {
      const res = await post<{ acknowledged?: boolean }>("/group-invites/revoke", params);
      return res?.acknowledged === true;
    },
  };
}

export interface RpcClient {
  call<T>(name: string, params: Record<string, unknown>): Promise<{ ok: true; data: T } | { ok: false; status: number; code?: string }>;
}

export function postgrestRpcClient(
  supabaseURL: string,
  serviceKey: string,
  fetcher: typeof fetch = fetch,
): RpcClient {
  const base = supabaseURL.replace(/\/+$/, "");
  return {
    async call<T>(name: string, params: Record<string, unknown>) {
      const res = await fetcher(`${base}/rest/v1/rpc/${name}`, {
        method: "POST",
        headers: {
          apikey: serviceKey,
          Authorization: `Bearer ${serviceKey}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify(params),
      });
      if (res.ok) {
        return { ok: true as const, data: await res.json() as T };
      }
      let code: string | undefined;
      try {
        const err = await res.json() as { message?: string; code?: string };
        code = err.message ?? err.code;
      } catch {
        // ignore non-json error bodies
      }
      return { ok: false as const, status: res.status, code };
    },
  };
}

export type AuthUserLookup = (authHeader: string) => Promise<{ id: string } | null>;
export type CallerProfileLookup = (authHeader: string, userId: string) => Promise<{ handle: string; mxid: string } | null>;

export interface HandlerDeps {
  keys: HmacKeyRing | null;
  authUser: AuthUserLookup;
  callerProfile: CallerProfileLookup;
  rpc: RpcClient;
  guard: GuardClient | null;
  clock?: () => number;
  accountLimiter?: SlidingWindowLimiter;
  ipLimiter?: SlidingWindowLimiter;
  linkLimiter?: SlidingWindowLimiter;
}

function isUuid(v: unknown): v is string {
  return typeof v === "string" && UUID_RE.test(v);
}

function validMatrixToken(v: unknown): v is string {
  return typeof v === "string" && v.length >= 1 && v.length <= 4096 && !/[\s\x00-\x1f\x7f]/.test(v);
}

function clientIp(req: Request): string {
  const cf = req.headers.get("cf-connecting-ip")?.trim();
  if (cf) return cf;
  const xff = req.headers.get("x-forwarded-for")?.split(",")[0]?.trim();
  return xff || "unknown";
}

async function readBoundedJson(req: Request): Promise<{ ok: true; body: Record<string, unknown> } | { ok: false; status: number }> {
  const contentLength = req.headers.get("content-length");
  if (contentLength && Number(contentLength) > MAX_BODY_BYTES) return { ok: false, status: 413 };
  const reader = req.body?.getReader();
  if (!reader) return { ok: false, status: 400 };
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.length;
    if (total > MAX_BODY_BYTES) {
      await reader.cancel().catch(() => {});
      return { ok: false, status: 413 };
    }
    chunks.push(value);
  }
  try {
    const parsed = JSON.parse(new TextDecoder().decode(concatBytes(chunks)));
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return { ok: false, status: 400 };
    return { ok: true, body: parsed as Record<string, unknown> };
  } catch {
    return { ok: false, status: 400 };
  }
}

interface LookupRow {
  id: string;
  owner_id: string;
  group_room_id: string;
  creator_mxid: string;
  creator_handle: string;
  role: string;
  max_uses: number;
  uses_count: number;
  authority_generation: number;
  redemption_pub: string;
  creator_device_pub: string;
  sealed_preview: string;
  preview_nonce: string;
  creator_signature: string;
  signed_fields_version: number;
  expires_at: string;
  activated_at: string;
  code_digest: string;
  my_request_id: string | null;
  my_request_status: string | null;
}

export function createGroupInvitesHandler(deps: HandlerDeps): (req: Request) => Promise<Response> {
  const clock = deps.clock ?? Date.now;
  const accountLimiter = deps.accountLimiter ?? new SlidingWindowLimiter(60_000, 60, clock);
  const ipLimiter = deps.ipLimiter ?? new SlidingWindowLimiter(60_000, 120, clock);
  const linkLimiter = deps.linkLimiter ?? new SlidingWindowLimiter(60_000, 30, clock);

  async function findActiveLinkByCode(
    callerId: string,
    codeBytes: Uint8Array,
  ): Promise<{ entry: HmacKeyEntry; digest: Uint8Array; row: LookupRow } | null> {
    if (!deps.keys) return null;
    for (const entry of deps.keys.all) {
      const digest = await computeLookupDigest(entry.raw, entry.version, codeBytes);
      const digestKey = `${entry.version}:${encodeBase64Url(digest)}`;
      if (!linkLimiter.allow(digestKey)) return null;
      const res = await deps.rpc.call<LookupRow[]>("group_invite_lookup", {
        p_caller_id: callerId,
        p_digest_version: entry.version,
        p_code_digest: toPgBytea(digest),
      });
      if (!res.ok || !Array.isArray(res.data) || res.data.length === 0) continue;
      const row = res.data[0];
      const storedDigest = fromPgBytea(row.code_digest);
      if (!storedDigest || !constantTimeEqual(digest, storedDigest)) continue;
      return { entry, digest, row };
    }
    return null;
  }

  return async (req: Request): Promise<Response> => {
    if (!deps.keys || !deps.guard) return jsonReply(500);
    if (req.method !== "POST") return jsonReply(405);

    const authHeader = req.headers.get("Authorization");
    if (!authHeader?.startsWith("Bearer ")) return jsonReply(401);

    // Apply shared IP limit before auth/lookup work.
    if (!ipLimiter.allow(clientIp(req))) return jsonReply(429, { error: "rate_limited" });

    const user = await deps.authUser(authHeader);
    if (!user || !isUuid(user.id)) return jsonReply(401);

    if (!accountLimiter.allow(user.id.toLowerCase())) return jsonReply(429, { error: "rate_limited" });

    const parsed = await readBoundedJson(req);
    if (!parsed.ok) return jsonReply(parsed.status);
    const body = parsed.body;
    const action = body.action;

    if (action === "create") {
      const {
        linkId, groupRoomId, role, maxUses, ttlSeconds, authorityGeneration,
        code, redemptionPub, creatorDevicePub, sealedPreview, previewNonce, creatorSignature,
        matrixToken,
      } = body;
      if (!isUuid(linkId) || typeof groupRoomId !== "string" || !ROOM_ID_RE.test(groupRoomId)
          || role !== "member" || typeof maxUses !== "number" || !ALLOWED_MAX_USES.has(maxUses)
          || typeof ttlSeconds !== "number" || !ALLOWED_TTL_SECONDS.has(ttlSeconds)
          || typeof authorityGeneration !== "number" || !Number.isSafeInteger(authorityGeneration)
          || authorityGeneration < 0 || !validMatrixToken(matrixToken)) {
        return jsonReply(400, { error: "invalid_request" });
      }
      const codeBytes = decodeCanonicalBase64Url(code, 32);
      const redemptionPubBytes = decodeCanonicalBase64Url(redemptionPub, 32);
      const devicePubBytes = decodeCanonicalBase64Url(creatorDevicePub, 32);
      const sealedPreviewBytes = decodeCanonicalBase64Url(sealedPreview);
      const nonceBytes = decodeCanonicalBase64Url(previewNonce);
      const sigBytes = decodeCanonicalBase64Url(creatorSignature, 64);
      if (!codeBytes || !redemptionPubBytes || !devicePubBytes || !sealedPreviewBytes
          || sealedPreviewBytes.length < 16 || sealedPreviewBytes.length > 4096
          || !nonceBytes || (nonceBytes.length !== 12 && nonceBytes.length !== 24) || !sigBytes) {
        return jsonReply(400, { error: "invalid_request" });
      }

      const profile = await deps.callerProfile(authHeader, user.id);
      if (!profile || !MXID_RE.test(profile.mxid)) return jsonReply(403, { error: "forbidden" });

      const authCheck = await deps.guard.checkAdminAuthority({
        userId: user.id,
        userMxid: profile.mxid,
        groupRoomId,
        matrixToken,
        expectedAuthorityGeneration: authorityGeneration,
      });
      if (!authCheck.ok) return jsonReply(403, { error: "forbidden" });

      const nowSec = Math.floor(clock() / 1000);
      const expiresAtSec = typeof body.expiresAtSec === "number" && Number.isSafeInteger(body.expiresAtSec)
        ? body.expiresAtSec
        : nowSec + ttlSeconds;
      if (Math.abs((expiresAtSec - nowSec) - ttlSeconds) > 300) {
        return jsonReply(400, { error: "invalid_expiry" });
      }

      const msg = creatorSignedMessage({
        linkId,
        groupRoomId,
        creatorId: user.id,
        creatorMxid: profile.mxid,
        role: "member",
        expiresAtSec,
        maxUses,
        authorityGeneration,
        redemptionPub: redemptionPubBytes,
        previewNonce: nonceBytes,
        sealedPreview: sealedPreviewBytes,
      });
      if (!(await verifyEd25519(devicePubBytes, sigBytes, msg))) {
        return jsonReply(403, { error: "invalid_signature" });
      }

      const digest = await computeLookupDigest(deps.keys.current.raw, deps.keys.current.version, codeBytes);
      const created = await deps.rpc.call<unknown[]>("group_invite_create", {
        p_link_id: linkId,
        p_owner_id: user.id,
        p_digest_version: deps.keys.current.version,
        p_code_digest: toPgBytea(digest),
        p_group_room_id: groupRoomId,
        p_creator_mxid: profile.mxid,
        p_role: "member",
        p_max_uses: maxUses,
        p_expires_at: new Date(expiresAtSec * 1000).toISOString(),
        p_authority_generation: authorityGeneration,
        p_redemption_pub: toPgBytea(redemptionPubBytes),
        p_creator_device_pub: toPgBytea(devicePubBytes),
        p_sealed_preview: toPgBytea(sealedPreviewBytes),
        p_preview_nonce: toPgBytea(nonceBytes),
        p_creator_signature: toPgBytea(sigBytes),
        p_signed_fields_version: 1,
      });
      if (!created.ok) {
        if (created.code?.includes("unregistered_device_key")) return jsonReply(403, { error: "forbidden" });
        if (created.code?.includes("too_many_")) return jsonReply(429, { error: "limit_reached" });
        return jsonReply(created.status === 409 ? 409 : 400, { error: "create_failed" });
      }
      return jsonReply(200, { link: created.data[0] });
    }

    if (action === "lookup") {
      const codeBytes = decodeCanonicalBase64Url(body.code, 32);
      if (!codeBytes) return unusableCodeReply();

      const found = await findActiveLinkByCode(user.id, codeBytes);
      if (!found) return unusableCodeReply();
      const { row } = found;

      const linkUsable = await deps.guard.checkLinkStatus({
        linkId: row.id,
        creatorId: row.owner_id,
        creatorMxid: row.creator_mxid,
        groupRoomId: row.group_room_id,
        authorityGeneration: row.authority_generation,
      });
      if (!linkUsable) return unusableCodeReply();

      const redemptionPubBytes = fromPgBytea(row.redemption_pub);
      const creatorDevicePubBytes = fromPgBytea(row.creator_device_pub);
      const sealedPreviewBytes = fromPgBytea(row.sealed_preview);
      const previewNonceBytes = fromPgBytea(row.preview_nonce);
      const creatorSigBytes = fromPgBytea(row.creator_signature);
      if (!redemptionPubBytes || !creatorDevicePubBytes || !sealedPreviewBytes || !previewNonceBytes || !creatorSigBytes) {
        return unusableCodeReply();
      }

      return jsonReply(200, {
        link: {
          id: row.id,
          groupRoomId: row.group_room_id,
          creatorId: row.owner_id,
          creatorHandle: row.creator_handle,
          creatorMxid: row.creator_mxid,
          role: row.role,
          maxUses: row.max_uses,
          usesCount: row.uses_count,
          authorityGeneration: row.authority_generation,
          redemptionPub: encodeBase64Url(redemptionPubBytes),
          creatorDevicePub: encodeBase64Url(creatorDevicePubBytes),
          sealedPreview: encodeBase64Url(sealedPreviewBytes),
          previewNonce: encodeBase64Url(previewNonceBytes),
          creatorSignature: encodeBase64Url(creatorSigBytes),
          signedFieldsVersion: row.signed_fields_version,
          expiresAt: row.expires_at,
          myRequest: row.my_request_id ? { id: row.my_request_id, status: row.my_request_status } : null,
        },
      });
    }

    if (action === "redeem") {
      const {
        code, requestId, applicantDevicePub, authHash, challenge,
        proofDeadlineSec, redemptionProof, deviceProof,
      } = body;
      const codeBytes = decodeCanonicalBase64Url(code, 32);
      const applicantDevicePubBytes = decodeCanonicalBase64Url(applicantDevicePub, 32);
      const authHashBytes = decodeCanonicalBase64Url(authHash, 32);
      const redemptionProofBytes = decodeCanonicalBase64Url(redemptionProof, 64);
      const deviceProofBytes = decodeCanonicalBase64Url(deviceProof, 64);
      if (!codeBytes) return unusableCodeReply();
      if (!isUuid(requestId) || !applicantDevicePubBytes || !authHashBytes
          || typeof challenge !== "string" || challenge.length < 16 || challenge.length > 256
          || typeof proofDeadlineSec !== "number" || !Number.isSafeInteger(proofDeadlineSec)
          || !redemptionProofBytes || !deviceProofBytes) {
        return jsonReply(400, { error: "invalid_request" });
      }

      const nowSec = Math.floor(clock() / 1000);
      if (proofDeadlineSec <= nowSec || proofDeadlineSec > nowSec + MAX_PROOF_DEADLINE_SKEW_SECONDS) {
        return jsonReply(400, { error: "invalid_deadline" });
      }

      const applicantProfile = await deps.callerProfile(authHeader, user.id);
      if (!applicantProfile || !MXID_RE.test(applicantProfile.mxid)) {
        return jsonReply(403, { error: "forbidden" });
      }

      const found = await findActiveLinkByCode(user.id, codeBytes);
      if (!found) return unusableCodeReply();
      const { entry, digest, row } = found;

      if (row.owner_id.toLowerCase() === user.id.toLowerCase()) return unusableCodeReply();

      const redemptionPubBytes = fromPgBytea(row.redemption_pub);
      const creatorDevicePubBytes = fromPgBytea(row.creator_device_pub);
      const sealedPreviewBytes = fromPgBytea(row.sealed_preview);
      const previewNonceBytes = fromPgBytea(row.preview_nonce);
      const creatorSigBytes = fromPgBytea(row.creator_signature);
      if (!redemptionPubBytes || !creatorDevicePubBytes || !sealedPreviewBytes || !previewNonceBytes || !creatorSigBytes) {
        return unusableCodeReply();
      }

      const expiresAtSec = Math.floor(Date.parse(row.expires_at) / 1000);
      const fields: ImmutableLinkFields = {
        linkId: row.id,
        groupRoomId: row.group_room_id,
        creatorId: row.owner_id,
        creatorMxid: row.creator_mxid,
        role: row.role,
        expiresAtSec,
        maxUses: row.max_uses,
        authorityGeneration: row.authority_generation,
        redemptionPub: redemptionPubBytes,
        previewNonce: previewNonceBytes,
        sealedPreview: sealedPreviewBytes,
      };

      const expectedAuthHash = await computeAuthHash(fields);
      if (!constantTimeEqual(authHashBytes, expectedAuthHash)) {
        return jsonReply(403, { error: "invalid_proof" });
      }

      const creatorSigOk = await verifyEd25519(
        creatorDevicePubBytes,
        creatorSigBytes,
        creatorSignedMessage(fields),
      );
      if (!creatorSigOk) return unusableCodeReply();

      const proofFields: RedeemProofFields = {
        authHash: expectedAuthHash,
        requestId,
        applicantId: user.id,
        applicantMxid: applicantProfile.mxid,
        challenge,
        proofDeadlineSec,
      };
      const [seedOk, deviceOk] = await Promise.all([
        verifyEd25519(
          redemptionPubBytes,
          redemptionProofBytes,
          redeemSignedMessage("totality/group-invite/redeem-seed/v1", proofFields),
        ),
        verifyEd25519(
          applicantDevicePubBytes,
          deviceProofBytes,
          redeemSignedMessage("totality/group-invite/redeem-device/v1", proofFields),
        ),
      ]);
      if (!seedOk || !deviceOk) return jsonReply(403, { error: "invalid_proof" });

      const guardReservation = await deps.guard.reserveAndVerifyChallenge({
        applicantId: user.id,
        applicantMxid: applicantProfile.mxid,
        creatorMxid: row.creator_mxid,
        linkId: row.id,
        requestId,
        challenge,
        authHash: encodeBase64Url(expectedAuthHash),
        proofDeadlineSec,
        groupRoomId: row.group_room_id,
        creatorId: row.owner_id,
        authorityGeneration: row.authority_generation,
        maxUses: row.max_uses,
        expiresAtSec,
      });
      if (!guardReservation.ok || !guardReservation.receipt) {
        return unusableCodeReply();
      }

      const redeemed = await deps.rpc.call<unknown[]>("group_invite_redeem", {
        p_applicant_id: user.id,
        p_digest_version: entry.version,
        p_code_digest: toPgBytea(digest),
        p_request_id: requestId,
        p_applicant_device_pub: toPgBytea(applicantDevicePubBytes),
        p_auth_hash: toPgBytea(expectedAuthHash),
        p_challenge: challenge,
        p_proof_deadline: new Date(proofDeadlineSec * 1000).toISOString(),
        p_redemption_proof: toPgBytea(redemptionProofBytes),
        p_device_proof: toPgBytea(deviceProofBytes),
        p_receipt: guardReservation.receipt,
      });
      if (!redeemed.ok) {
        if (redeemed.code?.includes("link_unusable")) return unusableCodeReply();
        if (redeemed.code?.includes("unregistered_device_key")) return jsonReply(403, { error: "forbidden" });
        if (redeemed.code?.includes("too_many_open_requests")) return jsonReply(429, { error: "limit_reached" });
        return unusableCodeReply();
      }
      return jsonReply(200, { request: redeemed.data[0] });
    }

    if (action === "revoke") {
      const { linkId, matrixToken } = body;
      if (!isUuid(linkId) || !validMatrixToken(matrixToken)) {
        return jsonReply(400, { error: "invalid_request" });
      }
      const target = await deps.rpc.call<{ link_id: string; owner_id: string; group_room_id: string }[]>(
        "group_invite_link_target",
        { p_link_id: linkId },
      );
      if (!target.ok || target.data.length === 0) return jsonReply(404, { error: "not_found" });
      const link = target.data[0];

      const authCheck = await deps.guard.checkAdminAuthority({
        userId: user.id,
        userMxid: (await deps.callerProfile(authHeader, user.id))?.mxid,
        groupRoomId: link.group_room_id,
        matrixToken,
      });
      if (!authCheck.ok) return jsonReply(403, { error: "forbidden" });

      // Report revocation complete only after both the guard and Postgres acknowledge it.
      const guardAck = await deps.guard.recordRevocation({
        linkId: link.link_id,
        groupRoomId: link.group_room_id,
        actorId: user.id,
        actorMxid: (await deps.callerProfile(authHeader, user.id))?.mxid,
        matrixToken,
      });
      if (!guardAck) return jsonReply(502, { error: "guard_unavailable" });

      const revoked = await deps.rpc.call<unknown[]>("group_invite_revoke", {
        p_caller_id: user.id,
        p_link_id: link.link_id,
        p_authorized_admin: true,
      });
      if (!revoked.ok) return jsonReply(403, { error: "forbidden" });
      return jsonReply(200, { revocation: revoked.data[0] });
    }

    if (action === "claim") {
      const { groupRoomId, leaseSeconds, matrixToken } = body;
      if (typeof groupRoomId !== "string" || !ROOM_ID_RE.test(groupRoomId) || !validMatrixToken(matrixToken)) {
        return jsonReply(400, { error: "invalid_request" });
      }
      const lease = leaseSeconds === undefined ? 60 : leaseSeconds;
      if (typeof lease !== "number" || !Number.isSafeInteger(lease) || lease < 15 || lease > 300) {
        return jsonReply(400, { error: "invalid_request" });
      }

      const authCheck = await deps.guard.checkAdminAuthority({
        userId: user.id,
        userMxid: (await deps.callerProfile(authHeader, user.id))?.mxid,
        groupRoomId,
        matrixToken,
      });
      if (!authCheck.ok) return jsonReply(403, { error: "forbidden" });

      const claimed = await deps.rpc.call<unknown[]>("group_invite_claim", {
        p_admin_id: user.id,
        p_group_room_id: groupRoomId,
        p_lease_seconds: lease,
      });
      if (!claimed.ok) return jsonReply(502, { error: "claim_failed" });
      return jsonReply(200, { requests: claimed.data });
    }

    if (action === "complete") {
      const { requestId, leaseGeneration, outcome, groupInviteEventId, historyCheckpoint, matrixToken } = body;
      if (!isUuid(requestId)
          || typeof leaseGeneration !== "number" || !Number.isSafeInteger(leaseGeneration) || leaseGeneration < 1
          || (outcome !== "invited" && outcome !== "completed" && outcome !== "cancelled")
          || !validMatrixToken(matrixToken)) {
        return jsonReply(400, { error: "invalid_request" });
      }
      if (groupInviteEventId !== undefined && groupInviteEventId !== null
          && (typeof groupInviteEventId !== "string" || !EVENT_ID_RE.test(groupInviteEventId))) {
        return jsonReply(400, { error: "invalid_request" });
      }
      if (historyCheckpoint !== undefined && historyCheckpoint !== null
          && (typeof historyCheckpoint !== "string" || historyCheckpoint.length === 0 || historyCheckpoint.length > 512)) {
        return jsonReply(400, { error: "invalid_request" });
      }

      const target = await deps.rpc.call<{ request_id: string; group_room_id: string }[]>(
        "group_invite_request_target",
        { p_request_id: requestId },
      );
      if (!target.ok || target.data.length === 0) return jsonReply(404, { error: "not_found" });

      const authCheck = await deps.guard.checkAdminAuthority({
        userId: user.id,
        userMxid: (await deps.callerProfile(authHeader, user.id))?.mxid,
        groupRoomId: target.data[0].group_room_id,
        matrixToken,
      });
      if (!authCheck.ok) return jsonReply(403, { error: "forbidden" });

      const completed = await deps.rpc.call<unknown[]>("group_invite_complete", {
        p_admin_id: user.id,
        p_request_id: requestId,
        p_lease_generation: leaseGeneration,
        p_outcome: outcome,
        p_group_invite_event_id: groupInviteEventId ?? null,
        p_history_checkpoint: historyCheckpoint ?? null,
      });
      if (!completed.ok) {
        if (completed.code?.includes("stale_lease")) return jsonReply(409, { error: "stale_lease" });
        if (completed.code?.includes("terminal_outcome")) return jsonReply(409, { error: "terminal_outcome" });
        if (completed.code?.includes("link_unusable")) return jsonReply(409, { error: "link_unusable" });
        return jsonReply(400, { error: "complete_failed" });
      }
      return jsonReply(200, { request: completed.data[0] });
    }

    if (action === "status") {
      if (body.requestId !== undefined && body.requestId !== null && !isUuid(body.requestId)) {
        return jsonReply(400, { error: "invalid_request" });
      }
      const res = await deps.rpc.call<unknown[]>("group_invite_status", {
        p_applicant_id: user.id,
        p_request_id: body.requestId ?? null,
      });
      if (!res.ok) return jsonReply(502, { error: "status_failed" });
      return jsonReply(200, { requests: res.data });
    }

    return jsonReply(400, { error: "unknown_action" });
  };
}
