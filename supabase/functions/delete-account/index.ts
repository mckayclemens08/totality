import { formatStatus, type DeletionStep } from "./lib.ts";

const url = Deno.env.get("SUPABASE_URL");
const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

async function userRpc(authHeader: string, name: string, input: Record<string, unknown> = {}) {
  const answer = await fetch(`${url}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: {
      apikey: anonKey ?? serviceKey!,
      Authorization: authHeader,
      "Content-Type": "application/json",
    },
    body: JSON.stringify(input),
    signal: AbortSignal.timeout(10_000),
  });
  const text = await answer.text();
  if (!answer.ok) {
    throw new Error(`${name}:${answer.status}`);
  }
  return text ? JSON.parse(text) : null;
}

Deno.serve(async (request) => {
  if (!url || !serviceKey) return new Response(null, { status: 503 });
  const authHeader = request.headers.get("Authorization");
  if (!authHeader?.startsWith("Bearer ")) return json({ error: "unauthorized" }, 401);

  try {
    if (request.method === "GET") {
      const status = await userRpc(authHeader, "account_deletion_status");
      if (!status) return new Response(null, { status: 204 });
      return json(formatStatus(status as { scheduledFor: string; completedSteps: DeletionStep[] }));
    }

    if (request.method === "POST") {
      const body = await request.json() as { action?: string; username?: string };
      if (body.action === "request") {
        if (!body.username) return json({ error: "username required" }, 400);
        const status = await userRpc(authHeader, "request_account_deletion", { p_username: body.username });
        return json(formatStatus(status as { scheduledFor: string; completedSteps: DeletionStep[] }));
      }
      if (body.action === "cancel") {
        const cancelled = await userRpc(authHeader, "cancel_account_deletion");
        if (cancelled !== true) return json({ error: "not_cancelled" }, 409);
        return new Response(null, { status: 204 });
      }
      return json({ error: "unknown action" }, 400);
    }

    return new Response(null, { status: 405 });
  } catch (err) {
    const message = err instanceof Error ? err.message : "";
    if (message.includes(":401") || message.includes(":403")) return json({ error: "unauthorized" }, 401);
    if (message.includes(":400") || message.includes(":422")) return json({ error: "bad_request" }, 400);
    return json({ error: "failed" }, 500);
  }
});
