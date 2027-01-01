import { type AuthUser, passedSecondStep, SECOND_STEP_HEADER } from "../_shared/second-step.ts";
import { createDeleteAccountHandler, pullDeletion } from "./lib.ts";

const url = Deno.env.get("SUPABASE_URL");
const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
const cronSecret = Deno.env.get("ACCOUNT_DELETION_CRON_SECRET") ?? "";
function serviceHeaders(): Record<string, string> {
  return {
    apikey: serviceKey!,
    Authorization: `Bearer ${serviceKey!}`,
    "Content-Type": "application/json",
  };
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
  if (!answer.ok) throw new Error(`${name}:${answer.status}`);
  return text ? JSON.parse(text) : null;
}

async function serviceRpc(name: string, input: Record<string, unknown> = {}) {
  const answer = await fetch(`${url}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: serviceHeaders(),
    body: JSON.stringify(input),
    signal: AbortSignal.timeout(10_000),
  });
  const text = await answer.text();
  if (!answer.ok) throw new Error(`${name}:${answer.status}`);
  return text ? JSON.parse(text) : null;
}

async function resolveCallerOwner(authHeader: string): Promise<string | null> {
  const res = await fetch(`${url}/auth/v1/user`, {
    headers: { Authorization: authHeader, apikey: anonKey ?? serviceKey! },
    signal: AbortSignal.timeout(10_000),
  });
  if (!res.ok) return null;
  const user = await res.json() as AuthUser;
  if (typeof user.id !== "string" || !passedSecondStep(user, authHeader)) return null;
  return user.id;
}

async function removeBucketFolder(bucket: string, prefix: string): Promise<void> {
  const listUrl = `${url}/storage/v1/object/list/${encodeURIComponent(bucket)}`;
  const queue = [prefix];
  const files: string[] = [];

  while (queue.length > 0) {
    const current = queue.shift()!;
    let offset = 0;
    while (true) {
      const res = await fetch(listUrl, {
        method: "POST",
        headers: serviceHeaders(),
        body: JSON.stringify({ prefix: current, limit: 100, offset }),
        signal: AbortSignal.timeout(10_000),
      });
      if (res.status === 404) break;
      if (!res.ok) throw new Error(`storage_list_${bucket}:${res.status}`);
      const items = await res.json() as { name?: string; id?: string | null }[];
      for (const item of items) {
        if (!item.name) continue;
        const path = `${current}/${item.name}`;
        if (item.id == null) queue.push(path);
        else files.push(path);
      }
      if (items.length < 100) break;
      offset += items.length;
    }
  }

  for (let i = 0; i < files.length; i += 100) {
    const chunk = files.slice(i, i + 100);
    const delRes = await fetch(`${url}/storage/v1/object/${encodeURIComponent(bucket)}`, {
      method: "DELETE",
      headers: serviceHeaders(),
      body: JSON.stringify({ prefixes: chunk }),
      signal: AbortSignal.timeout(10_000),
    });
    if (!delRes.ok) {
      throw new Error(`storage_delete_${bucket}:${delRes.status}`);
    }
  }
}

const handler = url && serviceKey
  ? createDeleteAccountHandler({
      workerSecrets: cronSecret.length >= 32 ? [cronSecret] : [],
      overdue: async () => Number(await serviceRpc("account_deletion_overdue")),
      userRpc,
      resolveCallerOwner,
      // Matrix ownership is checked privately at execution. The request RPC
      // checks group pages now and the worker checks again before each step.
      pull: (body) => pullDeletion(body, {
        rpc: serviceRpc,
        ban: async (owner) => {
          const res = await fetch(`${url}/auth/v1/admin/users/${encodeURIComponent(owner)}`, {
            method: "PUT", headers: serviceHeaders(), body: JSON.stringify({ ban_duration: "876000h" }),
            signal: AbortSignal.timeout(10_000),
          });
          await res.body?.cancel();
          if (!res.ok) throw new Error("ban failed");
        },
        removeBucketFolder,
      }),
    })
  : (_req: Request) => Promise.resolve(new Response(null, { status: 503 }));

Deno.serve(async (request) => {
  const answer = await handler(request);
  answer.headers.set(SECOND_STEP_HEADER, "1");
  return answer;
});
