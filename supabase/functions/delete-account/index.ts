import {
  checkMatrixOwnedGroups,
  createDeleteAccountHandler,
  type DeletionRecord,
  type DeletionStep,
  type PurgeExecutors,
  runDueDeletions,
} from "./lib.ts";

const url = Deno.env.get("SUPABASE_URL");
const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
const cronSecret = Deno.env.get("ACCOUNT_DELETION_CRON_SECRET") ?? "";
const matrixAdminUrl = Deno.env.get("MATRIX_ADMIN_URL") ?? "";
const matrixAdminToken = Deno.env.get("MATRIX_ADMIN_TOKEN") ?? "";
const mailAdminUrl = Deno.env.get("MAIL_ADMIN_URL") ?? "";
const mailAdminSecret = Deno.env.get("MAIL_ADMIN_SECRET") ?? "";
const pushAdminUrl = Deno.env.get("PUSH_ADMIN_URL") ?? "";
const pushAdminSecret = Deno.env.get("PUSH_ADMIN_SECRET") ?? "";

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
  const user = await res.json() as { id?: unknown };
  return typeof user.id === "string" ? user.id : null;
}

async function lookupMxid(ownerId: string): Promise<string | null> {
  const res = await fetch(
    `${url}/rest/v1/profiles?id=eq.${encodeURIComponent(ownerId)}&select=mxid`,
    { headers: serviceHeaders(), signal: AbortSignal.timeout(10_000) },
  );
  if (!res.ok) throw new Error(`profile_lookup:${res.status}`);
  const rows = await res.json() as { mxid?: unknown }[];
  const mxid = rows[0]?.mxid;
  return typeof mxid === "string" && mxid.length > 0 ? mxid : null;
}

async function checkOwnership(ownerId: string) {
  if (!matrixAdminUrl || !matrixAdminToken) {
    throw new Error("matrix_ownership_unavailable");
  }
  const mxid = await lookupMxid(ownerId);
  if (!mxid) throw new Error("matrix_ownership_unavailable:no_mxid");
  return await checkMatrixOwnedGroups(mxid, { baseUrl: matrixAdminUrl, adminToken: matrixAdminToken });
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
    if (!delRes.ok && delRes.status !== 404) {
      throw new Error(`storage_delete_${bucket}:${delRes.status}`);
    }
  }
}

const executors: PurgeExecutors = {
  accountDatabase: async (ownerId) => {
    await serviceRpc("account_deletion_purge_step", { p_owner: ownerId, p_step: "account_database" });
  },
  matrixAccount: async (ownerId) => {
    if (!matrixAdminUrl || !matrixAdminToken) throw new Error("matrix_admin_unconfigured");
    const mxid = await lookupMxid(ownerId);
    if (!mxid) return;
    const res = await fetch(
      `${matrixAdminUrl.replace(/\/$/, "")}/_synapse/admin/v1/deactivate/${encodeURIComponent(mxid)}`,
      {
        method: "POST",
        headers: { Authorization: `Bearer ${matrixAdminToken}`, "Content-Type": "application/json" },
        body: JSON.stringify({ erase: true }),
        signal: AbortSignal.timeout(15_000),
      },
    );
    if (!res.ok && res.status !== 404) throw new Error(`matrix_deactivate:${res.status}`);
  },
  sealedFiles: async (ownerId) => {
    await removeBucketFolder("content", ownerId);
  },
  socialMedia: async (ownerId) => {
    await removeBucketFolder("social-media", ownerId);
  },
  mailbox: async (ownerId) => {
    if (!mailAdminUrl || !mailAdminSecret) throw new Error("mail_admin_unconfigured");
    const res = await fetch(
      `${mailAdminUrl.replace(/\/$/, "")}/admin/mailboxes/${encodeURIComponent(ownerId)}`,
      {
        method: "DELETE",
        headers: { Authorization: `Bearer ${mailAdminSecret}` },
        signal: AbortSignal.timeout(10_000),
      },
    );
    if (!res.ok && res.status !== 404) throw new Error(`mailbox_delete:${res.status}`);
  },
  profileAndPhoto: async (ownerId) => {
    await removeBucketFolder("avatars", ownerId);
    await removeBucketFolder("profile-backgrounds", ownerId);
    await serviceRpc("account_deletion_purge_step", { p_owner: ownerId, p_step: "profile_and_photo" });
  },
  pushTokens: async (ownerId) => {
    await serviceRpc("account_deletion_purge_step", { p_owner: ownerId, p_step: "push_tokens" });
    if (pushAdminUrl && pushAdminSecret) {
      const res = await fetch(
        `${pushAdminUrl.replace(/\/$/, "")}/admin/devices/${encodeURIComponent(ownerId)}`,
        {
          method: "DELETE",
          headers: { Authorization: `Bearer ${pushAdminSecret}` },
          signal: AbortSignal.timeout(10_000),
        },
      );
      if (!res.ok && res.status !== 404) throw new Error(`push_revoke:${res.status}`);
    }
  },
  groupInvites: async (ownerId) => {
    await serviceRpc("account_deletion_purge_step", { p_owner: ownerId, p_step: "group_invites" });
  },
  savedKeys: async (ownerId) => {
    await serviceRpc("account_deletion_purge_step", { p_owner: ownerId, p_step: "saved_keys" });
  },
};

const handler = url && serviceKey
  ? createDeleteAccountHandler({
      workerSecrets: [serviceKey, cronSecret].filter(Boolean),
      userRpc,
      resolveCallerOwner,
      checkOwnership,
      runDue: () =>
        runDueDeletions({
          dueJobs: async () => (await serviceRpc("account_deletion_due_jobs", { p_limit: 25 })) as DeletionRecord[],
          checkOwnership,
          executors,
          markDone: async (ownerId, step: DeletionStep) => {
            await serviceRpc("account_deletion_mark_step", { p_owner: ownerId, p_step: step });
          },
          markFailed: async (ownerId, error) => {
            await serviceRpc("account_deletion_fail", { p_owner: ownerId, p_error: error });
          },
          finish: async (ownerId) => {
            await serviceRpc("account_deletion_finish", { p_owner: ownerId });
          },
          deleteAuthUser: async (ownerId) => {
            const res = await fetch(`${url}/auth/v1/admin/users/${encodeURIComponent(ownerId)}`, {
              method: "DELETE",
              headers: serviceHeaders(),
              signal: AbortSignal.timeout(10_000),
            });
            if (!res.ok && res.status !== 404) throw new Error(`auth_delete:${res.status}`);
          },
        }),
    })
  : (_req: Request) => Promise.resolve(new Response(null, { status: 503 }));

Deno.serve(handler);
