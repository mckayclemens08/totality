import { type AuthUser, passedSecondStep, SECOND_STEP_HEADER } from "../_shared/second-step.ts";
import {
  checkGuardOwnedGroups,
  createDeleteAccountHandler,
  type DeletionRecord,
  type DeletionStep,
  type PurgeExecutors,
  requireStoreDeletion,
  runDueDeletions,
} from "./lib.ts";

const url = Deno.env.get("SUPABASE_URL");
const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
const cronSecret = Deno.env.get("ACCOUNT_DELETION_CRON_SECRET") ?? "";
const deletionSecret = Deno.env.get("ACCOUNT_DELETION_SECRET") ?? "";
const matrixGuardUrl = Deno.env.get("MATRIX_GUARD_ADMIN_URL") ?? "";
const blobsAdminUrl = Deno.env.get("BLOBS_ADMIN_URL") ?? "";
const socialMediaAdminUrl = Deno.env.get("SOCIAL_MEDIA_ADMIN_URL") ?? "";
const profileAdminUrl = Deno.env.get("PROFILE_ADMIN_URL") ?? "";
const mailAdminUrl = Deno.env.get("MAIL_ADMIN_URL") ?? "";
const pushAdminUrl = Deno.env.get("PUSH_ADMIN_URL") ?? "";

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

async function checkOwnership(_ownerId: string, mxid: string) {
  return await checkGuardOwnedGroups(mxid, { guardUrl: matrixGuardUrl, deletionSecret });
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

const executors: PurgeExecutors = {
  accountDatabase: async (ownerId) => {
    await serviceRpc("account_deletion_purge_step", { p_owner: ownerId, p_step: "account_database" });
  },
  matrixAccount: async (_ownerId, _username, mxid) => {
    if (!mxid) throw new Error("matrix_mxid_missing");
    await requireStoreDeletion(
      `${matrixGuardUrl.replace(/\/$/, "")}/internal/account-deletion/deactivate/${encodeURIComponent(mxid)}`,
      deletionSecret,
      { store: "matrix", mxid },
      { method: "POST" },
    );
  },
  sealedFiles: async (ownerId) => {
    await requireStoreDeletion(
      `${blobsAdminUrl.replace(/\/$/, "")}/blobs/admin/accounts/${encodeURIComponent(ownerId)}`,
      deletionSecret,
      { store: "blobs", account: ownerId },
    );
    await removeBucketFolder("content", ownerId);
  },
  socialMedia: async (ownerId) => {
    await requireStoreDeletion(
      `${socialMediaAdminUrl.replace(/\/$/, "")}/social/media/admin/accounts/${encodeURIComponent(ownerId)}`,
      deletionSecret,
      { store: "social_media", account: ownerId },
    );
    await removeBucketFolder("social-media", ownerId);
  },
  mailbox: async (ownerId) => {
    await requireStoreDeletion(
      `${mailAdminUrl.replace(/\/$/, "")}/mail/admin/mailboxes/${encodeURIComponent(ownerId)}`,
      deletionSecret,
      { store: "mailbox", account: ownerId },
    );
  },
  profileAndPhoto: async (ownerId, username) => {
    await requireStoreDeletion(
      `${profileAdminUrl.replace(/\/$/, "")}/profile/admin/cards/${encodeURIComponent(username.toLowerCase())}`,
      deletionSecret,
      { store: "profile", username: username.toLowerCase() },
    );
    await removeBucketFolder("avatars", ownerId);
    await removeBucketFolder("profile-backgrounds", ownerId);
    await serviceRpc("account_deletion_purge_step", { p_owner: ownerId, p_step: "profile_and_photo" });
  },
  pushTokens: async (ownerId) => {
    await requireStoreDeletion(
      `${pushAdminUrl.replace(/\/$/, "")}/push/admin/accounts/${encodeURIComponent(ownerId)}`,
      deletionSecret,
      { store: "push_tokens", account: ownerId },
    );
    await serviceRpc("account_deletion_purge_step", { p_owner: ownerId, p_step: "push_tokens" });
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
      // A short cron secret counts as none.
      workerSecrets: [serviceKey, cronSecret.length >= 32 ? cronSecret : ""].filter(Boolean),
      overdue: async () => Number(await serviceRpc("account_deletion_overdue")),
      userRpc,
      resolveCallerOwner,
      checkOwnership: async (ownerId) => {
        const mxid = await lookupMxid(ownerId);
        if (!mxid) throw new Error("matrix_ownership_unavailable:no_mxid");
        return await checkOwnership(ownerId, mxid);
      },
      runDue: () =>
        runDueDeletions({
          dueJobs: async () => (await serviceRpc("account_deletion_due_jobs", { p_limit: 25 })) as DeletionRecord[],
          resolveMxid: lookupMxid,
          checkOwnership,
          checkpointOwnership: async (ownerId, mxid) => {
            await serviceRpc("account_deletion_checkpoint_ownership", { p_owner: ownerId, p_mxid: mxid });
          },
          revokeAccess: async (ownerId) => {
            const res = await fetch(`${url}/auth/v1/admin/users/${encodeURIComponent(ownerId)}`, {
              method: "PUT",
              headers: serviceHeaders(),
              body: JSON.stringify({ ban_duration: "876000h" }),
              signal: AbortSignal.timeout(10_000),
            });
            if (!res.ok) throw new Error(`auth_ban:${res.status}`);
          },
          markAccessRevoked: async (ownerId) => {
            await serviceRpc("account_deletion_mark_access_revoked", { p_owner: ownerId });
          },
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
            if (!res.ok) throw new Error(`auth_delete:${res.status}`);
          },
        }),
    })
  : (_req: Request) => Promise.resolve(new Response(null, { status: 503 }));

Deno.serve(async (request) => {
  const answer = await handler(request);
  answer.headers.set(SECOND_STEP_HEADER, "1");
  return answer;
});
