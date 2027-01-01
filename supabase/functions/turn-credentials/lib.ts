// The handler behind turn-credentials, with everything it reaches passed in, so it can be tested.
// It never logs who asked, their address, or a pass.

/** `turn_pass_reserve` sets data aside for a pass that lasts this long. Change both together. */
export const TTL_SECONDS = 2 * 60 * 60;

export type Reservation = "allowed" | "limited" | "capped" | "unavailable";

export interface TurnIceServer {
  urls: string[];
  username?: string;
  credential?: string;
}

export interface TurnDeps {
  keyId?: string;
  apiToken?: string;
  authUser: (authHeader: string) => Promise<{ id: string } | null>;
  /** Counts one pass for this person and for the month. Anything but "allowed" means no pass. */
  reserve: (owner: string) => Promise<Reservation>;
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
  return async (request: Request): Promise<Response> => {
    if (request.method !== "POST") return jsonReply(405, { error: "method_not_allowed" });

    const authHeader = request.headers.get("Authorization") ?? "";
    if (!authHeader.startsWith("Bearer ") || authHeader.length < 20) {
      return jsonReply(401, { error: "unauthorized" });
    }

    let user: { id: string } | null;
    try {
      user = await deps.authUser(authHeader);
    } catch {
      return jsonReply(503, { error: "unavailable" });
    }
    if (!user) return jsonReply(401, { error: "unauthorized" });

    if (!deps.keyId || !deps.apiToken) {
      return jsonReply(503, { error: "not_configured" });
    }

    let verdict: Reservation;
    try {
      verdict = await deps.reserve(user.id);
    } catch {
      verdict = "unavailable";
    }
    if (verdict === "limited") return jsonReply(429, { error: "rate_limited" });
    if (verdict === "capped") return jsonReply(429, { error: "monthly_cap_reached" });
    if (verdict !== "allowed") return jsonReply(503, { error: "unavailable" });

    const endpoint = `https://rtc.live.cloudflare.com/v1/turn/keys/${encodeURIComponent(deps.keyId)}/credentials/generate-ice-servers`;
    let cfResponse: Response;
    try {
      cfResponse = await fetch(endpoint, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${deps.apiToken}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ ttl: TTL_SECONDS }),
        signal: AbortSignal.timeout(5_000),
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

    return jsonReply(200, { iceServers, ttl: TTL_SECONDS });
  };
}
