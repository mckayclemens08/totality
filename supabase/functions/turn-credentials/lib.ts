// Pure handler for short-lived Cloudflare TURN relay credentials (D4 / GAP-04).
// Zero secrets in code: reads CLOUDFLARE_TURN_KEY_ID and CLOUDFLARE_TURN_API_TOKEN from env.
// Enforces a 900 GB/month cap (free tier is 1,000 GB/month) and per-user rate limiting.
// Never logs user IDs, IPs, credentials, or relay tokens.

export const MONTHLY_CAP_BYTES = 900_000_000_000;
export const DEFAULT_TTL_SECONDS = 3600;
export const RATE_LIMIT_MAX = 20;
export const RATE_LIMIT_WINDOW_MS = 10 * 60 * 1000;

export interface TurnIceServer {
  urls: string[];
  username?: string;
  credential?: string;
}

export interface TurnDeps {
  keyId?: string;
  apiToken?: string;
  authUser: (authHeader: string) => Promise<{ id: string } | null>;
  monthlyBytesUsed?: () => Promise<number>;
  /** Durable atomic monthly quota check + reservation. Fails closed on `"unavailable"`. */
  reserveMonthlyUsage?: () => Promise<"allowed" | "capped" | "unavailable">;
  fetchFn?: typeof fetch;
  now?: () => number;
}

export function jsonReply(status: number, body?: Record<string, unknown>): Response {
  return new Response(body ? JSON.stringify(body) : null, {
    status,
    headers: body ? { "Content-Type": "application/json", "Cache-Control": "no-store" } : { "Cache-Control": "no-store" },
  });
}

function isAllowedTurnURL(raw: unknown): raw is string {
  if (typeof raw !== "string") return false;
  return raw.startsWith("turn:") || raw.startsWith("turns:") || raw.startsWith("stun:");
}

export function createTurnCredentialsHandler(deps: TurnDeps) {
  const hits = new Map<string, number[]>();
  const nowFn = deps.now ?? (() => Date.now());
  const fetchFn = deps.fetchFn ?? fetch;

  return async (request: Request): Promise<Response> => {
    if (request.method !== "POST") return jsonReply(405, { error: "method_not_allowed" });

    const authHeader = request.headers.get("Authorization") ?? "";
    if (!authHeader.startsWith("Bearer ") || authHeader.length < 20) {
      return jsonReply(401, { error: "unauthorized" });
    }

    const user = await deps.authUser(authHeader);
    if (!user) return jsonReply(401, { error: "unauthorized" });

    if (!deps.keyId || !deps.apiToken) {
      return jsonReply(503, { error: "not_configured" });
    }

    const now = nowFn();
    const recent = (hits.get(user.id) ?? []).filter((t) => now - t < RATE_LIMIT_WINDOW_MS);
    if (recent.length >= RATE_LIMIT_MAX) {
      hits.set(user.id, recent);
      return jsonReply(429, { error: "rate_limited" });
    }
    recent.push(now);
    hits.set(user.id, recent);

    if (deps.reserveMonthlyUsage) {
      const verdict = await deps.reserveMonthlyUsage();
      if (verdict === "unavailable") {
        return jsonReply(503, { error: "usage_store_unavailable" });
      }
      if (verdict === "capped") {
        return jsonReply(429, { error: "monthly_cap_reached" });
      }
    } else if (deps.monthlyBytesUsed) {
      const used = await deps.monthlyBytesUsed();
      if (used >= MONTHLY_CAP_BYTES) {
        return jsonReply(429, { error: "monthly_cap_reached" });
      }
    }

    const endpoint = `https://rtc.live.cloudflare.com/v1/turn/keys/${encodeURIComponent(deps.keyId)}/credentials/generate-ice-servers`;
    let cfResponse: Response;
    try {
      cfResponse = await fetchFn(endpoint, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${deps.apiToken}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ ttl: DEFAULT_TTL_SECONDS }),
      });
    } catch {
      return jsonReply(502, { error: "relay_unavailable" });
    }

    if (!cfResponse.ok) {
      return jsonReply(502, { error: "relay_unavailable" });
    }

    let payload: { iceServers?: unknown };
    try {
      payload = await cfResponse.json() as { iceServers?: unknown };
    } catch {
      return jsonReply(502, { error: "invalid_relay_response" });
    }

    const rawServers = Array.isArray(payload.iceServers) ? payload.iceServers : [];
    const iceServers: TurnIceServer[] = [];
    for (const entry of rawServers) {
      if (!entry || typeof entry !== "object") continue;
      const obj = entry as { urls?: unknown; username?: unknown; credential?: unknown };
      const rawUrls = Array.isArray(obj.urls) ? obj.urls : (typeof obj.urls === "string" ? [obj.urls] : []);
      const urls = rawUrls.filter(isAllowedTurnURL);
      if (urls.length === 0) continue;
      const server: TurnIceServer = { urls };
      if (typeof obj.username === "string") server.username = obj.username;
      if (typeof obj.credential === "string") server.credential = obj.credential;
      iceServers.push(server);
    }

    if (iceServers.length === 0) {
      return jsonReply(502, { error: "invalid_relay_response" });
    }

    return jsonReply(200, { iceServers, ttl: DEFAULT_TTL_SECONDS });
  };
}
