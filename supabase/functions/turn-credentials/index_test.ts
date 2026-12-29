import { createTurnCredentialsHandler, MONTHLY_CAP_BYTES, RATE_LIMIT_MAX } from "./lib.ts";

function assert(cond: boolean, message: string) {
  if (!cond) throw new Error(message);
}

const makeReq = (auth = "Bearer valid-test-token-value-12345") =>
  new Request("https://example.supabase.co/functions/v1/turn-credentials", {
    method: "POST",
    headers: auth ? { Authorization: auth } : {},
  });

Deno.test("rejects missing auth header", async () => {
  const handler = createTurnCredentialsHandler({
    keyId: "k1",
    apiToken: "t1",
    authUser: async () => ({ id: "u1" }),
  });
  const res = await handler(makeReq(""));
  assert(res.status === 401, `expected 401, got ${res.status}`);
});

Deno.test("returns 503 when relay secrets are not configured", async () => {
  const handler = createTurnCredentialsHandler({
    authUser: async () => ({ id: "u1" }),
  });
  const res = await handler(makeReq());
  assert(res.status === 503, `expected 503, got ${res.status}`);
});

Deno.test("stops issuing passes at 900 GB monthly cap", async () => {
  const handler = createTurnCredentialsHandler({
    keyId: "k1",
    apiToken: "t1",
    authUser: async () => ({ id: "u1" }),
    monthlyBytesUsed: async () => MONTHLY_CAP_BYTES,
  });
  const res = await handler(makeReq());
  assert(res.status === 429, `expected 429, got ${res.status}`);
});

Deno.test("rate limits repeated pass requests per user", async () => {
  let called = 0;
  const handler = createTurnCredentialsHandler({
    keyId: "k1",
    apiToken: "t1",
    authUser: async () => ({ id: "u1" }),
    fetchFn: async () => {
      called += 1;
      return new Response(
        JSON.stringify({ iceServers: [{ urls: ["turn:relay.example.com:3478"], username: "u", credential: "p" }] }),
        { status: 200 },
      );
    },
  });
  for (let i = 0; i < RATE_LIMIT_MAX; i++) {
    const res = await handler(makeReq());
    assert(res.status === 200, `expected 200 on request ${i + 1}, got ${res.status}`);
  }
  const limited = await handler(makeReq());
  assert(limited.status === 429, `expected 429 after limit, got ${limited.status}`);
  assert(called === RATE_LIMIT_MAX, `expected ${RATE_LIMIT_MAX} calls, got ${called}`);
});

Deno.test("filters to allowed STUN/TURN URLs from stand-in response", async () => {
  const handler = createTurnCredentialsHandler({
    keyId: "test-key",
    apiToken: "test-token",
    authUser: async () => ({ id: "u1" }),
    fetchFn: async () =>
      new Response(
        JSON.stringify({
          iceServers: [
            {
              urls: ["stun:stun.example.com:3478", "turns:relay.example.com:5349", "https://bad.example.com"],
              username: "abc",
              credential: "xyz",
            },
          ],
        }),
        { status: 200 },
      ),
  });
  const res = await handler(makeReq());
  assert(res.status === 200, `expected 200, got ${res.status}`);
  const data = await res.json() as { iceServers: { urls: string[]; username: string; credential: string }[]; ttl: number };
  assert(data.iceServers.length === 1, "expected 1 server");
  assert(data.iceServers[0].urls.length === 2, "expected https URL filtered out");
  assert(data.ttl === 3600, "expected 1-hour ttl");
});

Deno.test("missing or capped measurements never issue a relay pass", async () => {
  for (const verdict of ["unavailable", "capped"] as const) {
    let issued = false;
    const handler = createTurnCredentialsHandler({
      keyId: "stand-in",
      apiToken: "stand-in",
      authUser: async () => ({ id: "test_account1" }),
      reserveMonthlyUsage: async () => verdict,
      fetchFn: async () => {
        issued = true;
        return new Response();
      },
    });
    const response = await handler(makeReq());
    assert(response.status === (verdict === "capped" ? 429 : 503), "wrong cutoff status");
    assert(!issued, "credential provider must not be called");
  }
});
