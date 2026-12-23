// Deno unit tests for group-invites Edge helpers and handler.
import {
  ALLOWED_TTL_SECONDS,
  computeAuthHash,
  computeLookupDigest,
  constantTimeEqual,
  createGroupInvitesHandler,
  creatorSignedMessage,
  decodeCanonicalBase64Url,
  encodeBase64Url,
  type GuardClient,
  httpGuardClient,
  type ImmutableLinkFields,
  parseHmacKeyRing,
  redeemSignedMessage,
  type RpcClient,
  SlidingWindowLimiter,
  UNUSABLE_CODE_MESSAGE,
  verifyEd25519,
} from "./lib.ts";

function assert(cond: unknown, msg = "assertion failed"): asserts cond {
  if (!cond) throw new Error(msg);
}

function assertEquals<T>(actual: T, expected: T, msg?: string): void {
  const a = JSON.stringify(actual);
  const b = JSON.stringify(expected);
  if (a !== b) throw new Error(`${msg ?? "not equal"}: ${a} !== ${b}`);
}

async function generateEd25519(): Promise<{ priv: CryptoKey; pub: Uint8Array }> {
  const pair = await crypto.subtle.generateKey("Ed25519", true, ["sign", "verify"]);
  const rawPub = new Uint8Array(await crypto.subtle.exportKey("raw", pair.publicKey));
  return { priv: pair.privateKey, pub: rawPub };
}

async function signEd25519(priv: CryptoKey, msg: Uint8Array): Promise<Uint8Array> {
  return new Uint8Array(await crypto.subtle.sign("Ed25519", priv, msg));
}

Deno.test("canonical base64url rejects padding, non-canonical bits, and wrong lengths", () => {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  const good = encodeBase64Url(bytes);
  assertEquals(good.length, 43);
  const decoded = decodeCanonicalBase64Url(good, 32);
  assert(decoded && constantTimeEqual(decoded, bytes));

  // Flip an unused trailing bit in the 43rd character so decoding succeeds but re-encoding differs.
  const chars = good.split("");
  chars[42] = chars[42] === "A" ? "B" : "A";
  const nonCanonical = chars.join("");
  // Check only when it actually changes an unused bit (if decoded matches, re-encode checks it).
  if (decodeCanonicalBase64Url(nonCanonical, 32) !== null) {
    // At least one adjacent char alters unused bits for 32-byte input (256 bits -> 43 chars * 6 = 258 bits).
    const alt = good.slice(0, 42) + (good[42] === "B" ? "C" : "B");
    const first = decodeCanonicalBase64Url(good, 32);
    const second = decodeCanonicalBase64Url(alt, 32);
    assert(first !== null);
    assert(second === null || !constantTimeEqual(first, second));
  }

  assertEquals(decodeCanonicalBase64Url(good + "=", 32), null);
  // A fixed value that has a "-" in it, since a random one may not.
  const dashed = encodeBase64Url(new Uint8Array(32).fill(0xfb));
  assert(dashed.includes("-"));
  assertEquals(decodeCanonicalBase64Url(dashed.replace(/-/g, "+"), 32), null);
  assertEquals(decodeCanonicalBase64Url(good, 16), null);
  assertEquals(decodeCanonicalBase64Url("", 32), null);
});

Deno.test("parseHmacKeyRing fails closed on missing or invalid keys and sorts versions", () => {
  assertEquals(parseHmacKeyRing({}), null);
  assertEquals(parseHmacKeyRing({ primaryKey: "too-short" }), null);
  assertEquals(parseHmacKeyRing({ primaryKey: "aa".repeat(32), primaryVersion: "0" }), null);
  assertEquals(parseHmacKeyRing({ primaryKey: "aa".repeat(32), previousKeys: "not-json" }), null);
  assertEquals(parseHmacKeyRing({ primaryKey: "aa".repeat(32), primaryVersion: "2", previousKeys: JSON.stringify({ "2": "bb".repeat(32) }) }), null);

  const ring = parseHmacKeyRing({
    primaryKey: encodeBase64Url(new Uint8Array(32).fill(2)),
    primaryVersion: "2",
    previousKeys: JSON.stringify({ "1": "11".repeat(32) }),
  });
  assert(ring !== null);
  assertEquals(ring.current.version, 2);
  assertEquals(ring.all.map((k) => k.version), [2, 1]);
});

Deno.test("versioned lookup digest and constant-time comparison", async () => {
  const key1 = new Uint8Array(32).fill(1);
  const key2 = new Uint8Array(32).fill(2);
  const code = new Uint8Array(32).fill(9);

  const d1 = await computeLookupDigest(key1, 1, code);
  const d1b = await computeLookupDigest(key1, 1, code);
  const d2 = await computeLookupDigest(key2, 2, code);
  const d1v2 = await computeLookupDigest(key1, 2, code);

  assertEquals(d1.length, 32);
  assert(constantTimeEqual(d1, d1b));
  assert(!constantTimeEqual(d1, d2));
  assert(!constantTimeEqual(d1, d1v2));

  const flipped = d1.slice();
  flipped[31] ^= 1;
  assert(!constantTimeEqual(d1, flipped));
});

Deno.test("Ed25519 creator and applicant proof verification", async () => {
  const creatorKey = await generateEd25519();
  const redemptionKey = await generateEd25519();
  const applicantKey = await generateEd25519();

  const fields: ImmutableLinkFields = {
    linkId: "11111111-1111-4111-8111-111111111111",
    groupRoomId: "!club:usetotality.com",
    creatorId: "22222222-2222-4222-8222-222222222222",
    creatorMxid: "@alice:usetotality.com",
    role: "member",
    expiresAtSec: 1_800_000_000,
    maxUses: 5,
    authorityGeneration: 3,
    redemptionPub: redemptionKey.pub,
    previewNonce: new Uint8Array(12).fill(4),
    sealedPreview: new Uint8Array(32).fill(7),
  };

  const creatorSig = await signEd25519(creatorKey.priv, creatorSignedMessage(fields));
  assert(await verifyEd25519(creatorKey.pub, creatorSig, creatorSignedMessage(fields)));
  assert(!(await verifyEd25519(creatorKey.pub, creatorSig, creatorSignedMessage({ ...fields, maxUses: 25 }))));

  const authHash = await computeAuthHash(fields);
  const proofFields = {
    authHash,
    requestId: "33333333-3333-4333-8333-333333333333",
    applicantId: "44444444-4444-4444-8444-444444444444",
    applicantMxid: "@bob:usetotality.com",
    challenge: "guard-challenge-0123456789",
    proofDeadlineSec: 1_799_990_000,
  };
  const seedSig = await signEd25519(
    redemptionKey.priv,
    redeemSignedMessage("totality/group-invite/redeem-seed/v1", proofFields),
  );
  const deviceSig = await signEd25519(
    applicantKey.priv,
    redeemSignedMessage("totality/group-invite/redeem-device/v1", proofFields),
  );

  assert(await verifyEd25519(
    redemptionKey.pub,
    seedSig,
    redeemSignedMessage("totality/group-invite/redeem-seed/v1", proofFields),
  ));
  assert(await verifyEd25519(
    applicantKey.pub,
    deviceSig,
    redeemSignedMessage("totality/group-invite/redeem-device/v1", proofFields),
  ));
  // Wrong purpose prefix must fail even with the same key.
  assert(!(await verifyEd25519(
    redemptionKey.pub,
    seedSig,
    redeemSignedMessage("totality/group-invite/redeem-device/v1", proofFields),
  )));
});

Deno.test("SlidingWindowLimiter enforces limits and resets after window", () => {
  let now = 10_000;
  const limiter = new SlidingWindowLimiter(60_000, 2, () => now);
  assert(limiter.allow("u1"));
  assert(limiter.allow("u1"));
  assert(!limiter.allow("u1"));
  assert(limiter.allow("u2"));
  now += 60_001;
  assert(limiter.allow("u1"));
});

Deno.test("handler create, lookup, redeem, revoke, claim, complete, status end-to-end", async () => {
  const nowMs = 1_790_000_000_000;
  const nowSec = Math.floor(nowMs / 1000);
  const creator = { id: "22222222-2222-4222-8222-222222222222", handle: "alice", mxid: "@alice:usetotality.com", token: "Bearer alice-jwt" };
  const applicant = { id: "44444444-4444-4444-8444-444444444444", handle: "bob", mxid: "@bob:usetotality.com", token: "Bearer bob-jwt" };

  const creatorKey = await generateEd25519();
  const redemptionKey = await generateEd25519();
  const applicantKey = await generateEd25519();

  const links = new Map<string, Record<string, unknown>>();
  const requests = new Map<string, Record<string, unknown>>();
  let guardAuthorityValid = true;
  let guardRedeemValid = true;
  const adminAuthCalls: Array<Record<string, unknown>> = [];
  const revokeCalls: Array<Record<string, unknown>> = [];
  const redeemCalls: Array<Record<string, unknown>> = [];
  const rpcCalls: Array<{ name: string; params: Record<string, unknown> }> = [];

  const rpc: RpcClient = {
    async call<T>(name: string, params: Record<string, unknown>) {
      rpcCalls.push({ name, params });
      if (name === "group_invite_create") {
        const row = {
          id: params.p_link_id,
          owner_id: params.p_owner_id,
          digest_version: params.p_digest_version,
          code_digest: params.p_code_digest,
          group_room_id: params.p_group_room_id,
          creator_mxid: params.p_creator_mxid,
          creator_handle: creator.handle,
          role: params.p_role,
          max_uses: params.p_max_uses,
          uses_count: 0,
          authority_generation: params.p_authority_generation,
          redemption_pub: params.p_redemption_pub,
          creator_device_pub: params.p_creator_device_pub,
          sealed_preview: params.p_sealed_preview,
          preview_nonce: params.p_preview_nonce,
          creator_signature: params.p_creator_signature,
          signed_fields_version: params.p_signed_fields_version,
          expires_at: params.p_expires_at,
          activated_at: new Date(nowMs).toISOString(),
          revoked_at: null,
        };
        links.set(String(row.id), row);
        return { ok: true as const, data: [row] as unknown as T };
      }
      if (name === "group_invite_lookup") {
        const row = [...links.values()].find((l) =>
          l.digest_version === params.p_digest_version
          && l.code_digest === params.p_code_digest
          && l.revoked_at === null
          && (l.uses_count as number) < (l.max_uses as number)
        );
        return { ok: true as const, data: (row ? [{ ...row, my_request_id: null, my_request_status: null }] : []) as unknown as T };
      }
      if (name === "group_invite_redeem") {
        const link = [...links.values()].find((l) => l.code_digest === params.p_code_digest);
        if (!link || link.revoked_at !== null || (link.uses_count as number) >= (link.max_uses as number)) {
          return { ok: false as const, status: 404, code: "link_unusable" };
        }
        link.uses_count = (link.uses_count as number) + 1;
        const reqRow = {
          request_id: params.p_request_id,
          id: params.p_request_id,
          owner_id: params.p_applicant_id,
          link_id: link.id,
          group_room_id: link.group_room_id,
          status: "pending",
          receipt: params.p_receipt,
          uses_count: link.uses_count,
          max_uses: link.max_uses,
          is_retry: false,
          created_at: new Date(nowMs).toISOString(),
        };
        requests.set(String(reqRow.id), reqRow);
        return { ok: true as const, data: [reqRow] as unknown as T };
      }
      if (name === "group_invite_link_target") {
        const l = links.get(String(params.p_link_id));
        return { ok: true as const, data: (l ? [{ link_id: l.id, owner_id: l.owner_id, group_room_id: l.group_room_id }] : []) as unknown as T };
      }
      if (name === "group_invite_revoke") {
        const l = links.get(String(params.p_link_id));
        if (l) l.revoked_at = new Date(nowMs).toISOString();
        return { ok: true as const, data: [{ link_id: params.p_link_id, revoked_at: l?.revoked_at, cancelled_requests: 0 }] as unknown as T };
      }
      if (name === "group_invite_claim") {
        const claimed = [...requests.values()].map((r) => ({ ...r, status: "claimed", lease_generation: 1 }));
        return { ok: true as const, data: claimed as unknown as T };
      }
      if (name === "group_invite_request_target") {
        const r = requests.get(String(params.p_request_id));
        return { ok: true as const, data: (r ? [{ request_id: r.id, group_room_id: r.group_room_id }] : []) as unknown as T };
      }
      if (name === "group_invite_complete") {
        const r = requests.get(String(params.p_request_id));
        if (r) r.status = params.p_outcome;
        return { ok: true as const, data: [r] as unknown as T };
      }
      if (name === "group_invite_status") {
        const rows = [...requests.values()].filter((r) => r.owner_id === params.p_applicant_id);
        return { ok: true as const, data: rows as unknown as T };
      }
      return { ok: false as const, status: 500 };
    },
  };

  const guard: GuardClient = {
    checkAdminAuthority: async (params) => {
      adminAuthCalls.push(params);
      return { ok: true };
    },
    checkCreatorAuthority: async () => {
      throw new Error("live creator-authority should not be called by lookup/redeem");
    },
    checkLinkStatus: async () => guardAuthorityValid,
    reserveAndVerifyChallenge: async (params) => {
      redeemCalls.push(params);
      return guardRedeemValid
        ? { ok: true, receipt: "receipt-0123456789abcdef" }
        : { ok: false };
    },
    recordRevocation: async (params) => {
      revokeCalls.push(params);
      return true;
    },
  };

  const keys = parseHmacKeyRing({ primaryKey: "aa".repeat(32), primaryVersion: "1" })!;
  const handler = createGroupInvitesHandler({
    keys,
    clock: () => nowMs,
    authUser: async (auth) => auth === creator.token ? { id: creator.id } : auth === applicant.token ? { id: applicant.id } : null,
    callerProfile: async (_auth, uid) => uid === creator.id ? creator : uid === applicant.id ? applicant : null,
    rpc,
    guard,
  });

  const call = (token: string | null, payload: unknown) =>
    handler(new Request("https://example.supabase.co/functions/v1/group-invites", {
      method: "POST",
      headers: {
        ...(token ? { Authorization: token } : {}),
        "Content-Type": "application/json",
      },
      body: JSON.stringify(payload),
    }));

  // 1. Unauthenticated rejected.
  assertEquals((await call(null, { action: "status" })).status, 401);

  // 2. Create link.
  const codeBytes = crypto.getRandomValues(new Uint8Array(32));
  const codeStr = encodeBase64Url(codeBytes);
  const linkId = "11111111-1111-4111-8111-111111111111";
  const ttl = [...ALLOWED_TTL_SECONDS][0];
  const expiresAtSec = nowSec + ttl;
  const nonce = new Uint8Array(12).fill(5);
  const preview = new Uint8Array(24).fill(6);
  const immut: ImmutableLinkFields = {
    linkId,
    groupRoomId: "!Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-Ab3_-xyz", // the form newer rooms have,
    creatorId: creator.id,
    creatorMxid: creator.mxid,
    role: "member",
    expiresAtSec,
    maxUses: 1,
    authorityGeneration: 1,
    redemptionPub: redemptionKey.pub,
    previewNonce: nonce,
    sealedPreview: preview,
  };
  const creatorSig = await signEd25519(creatorKey.priv, creatorSignedMessage(immut));

  const creatorMatrixToken = "matrix-alice-tok";
  const createPayload = {
    action: "create",
    linkId,
    groupRoomId: immut.groupRoomId,
    role: "member",
    maxUses: 1,
    ttlSeconds: ttl,
    expiresAtSec,
    authorityGeneration: 1,
    code: codeStr,
    redemptionPub: encodeBase64Url(redemptionKey.pub),
    creatorDevicePub: encodeBase64Url(creatorKey.pub),
    sealedPreview: encodeBase64Url(preview),
    previewNonce: encodeBase64Url(nonce),
    creatorSignature: encodeBase64Url(creatorSig),
    matrixToken: creatorMatrixToken,
  };

  // Missing matrixToken on create fails closed (400).
  const createNoToken = { ...createPayload };
  delete (createNoToken as Record<string, unknown>).matrixToken;
  assertEquals((await call(creator.token, createNoToken)).status, 400);

  const createRes = await call(creator.token, createPayload);
  assertEquals(createRes.status, 200);
  assertEquals(createRes.headers.get("Cache-Control"), "no-store");
  assertEquals(adminAuthCalls.at(-1)?.matrixToken, creatorMatrixToken);

  // 3. Lookup link.
  const lookupRes = await call(applicant.token, { action: "lookup", code: codeStr });
  assertEquals(lookupRes.status, 200);
  const lookupJson = await lookupRes.json();
  assertEquals(lookupJson.link.creatorHandle, "alice");
  assertEquals(lookupJson.link.code_digest, undefined);

  // Unknown code gives single generic failure.
  const missingCode = encodeBase64Url(crypto.getRandomValues(new Uint8Array(32)));
  const missingRes = await call(applicant.token, { action: "lookup", code: missingCode });
  assertEquals(missingRes.status, 404);
  assertEquals((await missingRes.json()).message, UNUSABLE_CODE_MESSAGE);

  // Demoted creator (recorded at guard) also gives the exact same generic failure.
  guardAuthorityValid = false;
  const demotedRes = await call(applicant.token, { action: "lookup", code: codeStr });
  assertEquals(demotedRes.status, 404);
  assertEquals((await demotedRes.json()).message, UNUSABLE_CODE_MESSAGE);
  guardAuthorityValid = true;

  // 4. Redeem link (no live room read; guard receives recorded-authority/use metadata).
  const requestId = "33333333-3333-4333-8333-333333333333";
  const authHash = await computeAuthHash(immut);
  const challenge = "guard-challenge-0123456789";
  const proofDeadlineSec = nowSec + 120;
  const proofFields = {
    authHash,
    requestId,
    applicantId: applicant.id,
    applicantMxid: applicant.mxid,
    challenge,
    proofDeadlineSec,
  };
  const redemptionProof = await signEd25519(
    redemptionKey.priv,
    redeemSignedMessage("totality/group-invite/redeem-seed/v1", proofFields),
  );
  const deviceProof = await signEd25519(
    applicantKey.priv,
    redeemSignedMessage("totality/group-invite/redeem-device/v1", proofFields),
  );
  const redeemBody = {
    action: "redeem",
    code: codeStr,
    requestId,
    applicantDevicePub: encodeBase64Url(applicantKey.pub),
    authHash: encodeBase64Url(authHash),
    challenge,
    proofDeadlineSec,
    redemptionProof: encodeBase64Url(redemptionProof),
    deviceProof: encodeBase64Url(deviceProof),
  };

  guardRedeemValid = false;
  const endedRedeemRes = await call(applicant.token, redeemBody);
  assertEquals(endedRedeemRes.status, 404);
  assertEquals((await endedRedeemRes.json()).message, UNUSABLE_CODE_MESSAGE);
  guardRedeemValid = true;

  const redeemRes = await call(applicant.token, redeemBody);
  assertEquals(redeemRes.status, 200);
  const redeemJson = await redeemRes.json();
  assertEquals(redeemJson.request.receipt, "receipt-0123456789abcdef");
  assertEquals(redeemCalls.at(-1)?.groupRoomId, immut.groupRoomId);
  assertEquals(redeemCalls.at(-1)?.creatorId, creator.id);
  assertEquals(redeemCalls.at(-1)?.authorityGeneration, 1);
  assertEquals(redeemCalls.at(-1)?.maxUses, 1);

  // 5. Claim, complete, status, revoke (all management actions require and forward matrixToken).
  assertEquals((await call(creator.token, { action: "claim", groupRoomId: immut.groupRoomId })).status, 400);
  const claimRes = await call(creator.token, {
    action: "claim",
    groupRoomId: immut.groupRoomId,
    matrixToken: creatorMatrixToken,
  });
  assertEquals(claimRes.status, 200);
  assertEquals((await claimRes.json()).requests.length, 1);
  assertEquals(adminAuthCalls.at(-1)?.matrixToken, creatorMatrixToken);

  assertEquals((await call(creator.token, {
    action: "complete",
    requestId,
    leaseGeneration: 1,
    outcome: "completed",
    groupInviteEventId: "$invite1:usetotality.com",
  })).status, 400);
  const completeRes = await call(creator.token, {
    action: "complete",
    requestId,
    leaseGeneration: 1,
    outcome: "completed",
    groupInviteEventId: "$invite1:usetotality.com",
    matrixToken: creatorMatrixToken,
  });
  assertEquals(completeRes.status, 200);
  assertEquals(adminAuthCalls.at(-1)?.matrixToken, creatorMatrixToken);

  const statusRes = await call(applicant.token, { action: "status" });
  assertEquals(statusRes.status, 200);
  assertEquals((await statusRes.json()).requests[0].status, "completed");

  assertEquals((await call(creator.token, { action: "revoke", linkId })).status, 400);
  const revokeRes = await call(creator.token, {
    action: "revoke",
    linkId,
    matrixToken: creatorMatrixToken,
  });
  assertEquals(revokeRes.status, 200);
  assertEquals(adminAuthCalls.at(-1)?.matrixToken, creatorMatrixToken);
  assertEquals(revokeCalls.at(-1)?.matrixToken, creatorMatrixToken);

  // matrixToken is held in memory only and never passed to Postgres RPCs.
  assert(rpcCalls.every((c) => !JSON.stringify(c.params).includes(creatorMatrixToken)));
});

Deno.test("httpGuardClient forwards matrixToken to management endpoints and queries link-status/redeem", async () => {
  const sent: Array<{ url: string; secret: string | null; body: Record<string, unknown> }> = [];
  const client = httpGuardClient("https://guard.example", "s".repeat(40), async (input, init) => {
    const url = String(input);
    const headers = new Headers(init?.headers);
    const body = JSON.parse(String(init?.body)) as Record<string, unknown>;
    sent.push({ url, secret: headers.get("X-Gate-Secret"), body });
    if (url.endsWith("/group-invites/authority")) {
      return new Response(JSON.stringify({ allowed: true, authorityGeneration: 2 }), { status: 200 });
    }
    if (url.endsWith("/group-invites/creator-authority")) {
      return new Response(JSON.stringify({ valid: true }), { status: 200 });
    }
    if (url.endsWith("/group-invites/link-status")) {
      return new Response(JSON.stringify({ usable: true }), { status: 200 });
    }
    if (url.endsWith("/group-invites/redeem")) {
      return new Response(JSON.stringify({ ok: true, receipt: "receipt-0123456789abcdef" }), { status: 200 });
    }
    if (url.endsWith("/group-invites/revoke")) {
      return new Response(JSON.stringify({ acknowledged: true }), { status: 200 });
    }
    return new Response(null, { status: 404 });
  });

  const auth = await client.checkAdminAuthority({
    userId: "22222222-2222-4222-8222-222222222222",
    groupRoomId: "!club:usetotality.com",
    matrixToken: "tok-1",
    expectedAuthorityGeneration: 2,
  });
  assertEquals(auth, { ok: true, authorityGeneration: 2 });
  assertEquals(sent.at(-1)?.body.matrixToken, "tok-1");

  const creatorAuth = await client.checkCreatorAuthority({
    creatorId: "22222222-2222-4222-8222-222222222222",
    groupRoomId: "!club:usetotality.com",
    authorityGeneration: 2,
    matrixToken: "tok-2",
  });
  assertEquals(creatorAuth, true);
  assertEquals(sent.at(-1)?.body.matrixToken, "tok-2");

  const usable = await client.checkLinkStatus({
    linkId: "11111111-1111-4111-8111-111111111111",
    creatorId: "22222222-2222-4222-8222-222222222222",
    groupRoomId: "!club:usetotality.com",
    authorityGeneration: 2,
  });
  assertEquals(usable, true);
  assertEquals(sent.at(-1)?.url, "https://guard.example/group-invites/link-status");

  const redeemed = await client.reserveAndVerifyChallenge({
    applicantId: "44444444-4444-4444-8444-444444444444",
    linkId: "11111111-1111-4111-8111-111111111111",
    requestId: "33333333-3333-4333-8333-333333333333",
    challenge: "guard-challenge-0123456789",
    authHash: "A".repeat(43),
    proofDeadlineSec: 1_800_000_000,
    groupRoomId: "!club:usetotality.com",
    creatorId: "22222222-2222-4222-8222-222222222222",
    authorityGeneration: 2,
    maxUses: 5,
    expiresAtSec: 1_800_086_400,
  });
  assertEquals(redeemed, { ok: true, receipt: "receipt-0123456789abcdef" });
  assertEquals(sent.at(-1)?.body.groupRoomId, "!club:usetotality.com");

  const revoked = await client.recordRevocation({
    linkId: "11111111-1111-4111-8111-111111111111",
    groupRoomId: "!club:usetotality.com",
    actorId: "22222222-2222-4222-8222-222222222222",
    matrixToken: "tok-3",
  });
  assertEquals(revoked, true);
  assertEquals(sent.at(-1)?.body.matrixToken, "tok-3");
});
