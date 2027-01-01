export const DELETION_STEPS = [
  "account_database",
  "matrix_account",
  "sealed_files",
  "social_media",
  "mailbox",
  "profile_and_photo",
  "push_tokens",
  "group_invites",
  "saved_keys",
] as const;

export type DeletionStep = (typeof DELETION_STEPS)[number];

export interface DeletionRecord {
  ownerId: string;
  username: string;
  mxid?: string | null;
  scheduledFor: string;
  ownershipVerifiedAt?: string | null;
  accessRevokedAt?: string | null;
  attemptCount?: number;
  nextRetryAt?: string | null;
  completedSteps: DeletionStep[];
}

export interface PurgeExecutors {
  accountDatabase: (ownerId: string) => Promise<void>;
  matrixAccount: (ownerId: string, username: string, mxid: string) => Promise<void>;
  sealedFiles: (ownerId: string) => Promise<void>;
  socialMedia: (ownerId: string) => Promise<void>;
  mailbox: (ownerId: string, username: string) => Promise<void>;
  profileAndPhoto: (ownerId: string, username: string) => Promise<void>;
  pushTokens: (ownerId: string) => Promise<void>;
  groupInvites: (ownerId: string) => Promise<void>;
  savedKeys: (ownerId: string) => Promise<void>;
}

export interface MatrixStateEvent {
  type?: string;
  state_key?: string;
  sender?: string;
  content?: Record<string, unknown>;
}

export interface OwnedGroupRoom {
  roomId: string;
  name?: string;
}

const GROUP_ROOM_TOPIC = "app.totality.groups.v1";
const OWNER_POWER_LEVEL = 100;

/**
 * Matches server/matrix-guard/guard.mjs effective power semantics:
 * room v12 creators always hold owner power even when omitted from power_levels.users.
 */
export function effectiveMatrixPower(
  createEv: MatrixStateEvent | undefined,
  powerEv: MatrixStateEvent | undefined,
  mxid: string,
): number {
  const version = String(createEv?.content?.room_version ?? "");
  if (version === "12" && createEv?.sender === mxid) {
    return OWNER_POWER_LEVEL;
  }
  const users = (powerEv?.content?.users ?? {}) as Record<string, unknown>;
  const explicit = users[mxid];
  if (typeof explicit === "number") return explicit;
  const fallback = powerEv?.content?.users_default;
  return typeof fallback === "number" ? fallback : 0;
}

export function isGroupRoomState(events: MatrixStateEvent[]): boolean {
  const createEv = events.find((e) => e.type === "m.room.create" && (e.state_key ?? "") === "");
  const topicEv = events.find((e) => e.type === "m.room.topic" && (e.state_key ?? "") === "");
  return createEv?.content?.type === "app.totality.group"
    || topicEv?.content?.topic === GROUP_ROOM_TOPIC;
}

/**
 * Calls an internal service deletion route and requires an explicit `{ deleted: true, store, ... }`
 * acknowledgement. HTTP 404 or missing confirmation is always treated as failure.
 */
export async function requireStoreDeletion(
  url: string,
  secret: string,
  expected: { store: string; account?: string; username?: string; mxid?: string },
  options: { method?: "DELETE" | "POST"; fetchImpl?: typeof fetch } = {},
): Promise<void> {
  if (!url || !secret) throw new Error(`store_unconfigured:${expected.store}`);
  const fetchImpl = options.fetchImpl ?? fetch;
  const res = await fetchImpl(url, {
    method: options.method ?? "DELETE",
    headers: { Authorization: `Bearer ${secret}` },
    signal: AbortSignal.timeout(15_000),
  });
  if (!res.ok) throw new Error(`store_delete_failed:${expected.store}:${res.status}`);
  const body = await res.json().catch(() => null) as Record<string, unknown> | null;
  if (!body || body.deleted !== true || body.store !== expected.store) {
    throw new Error(`store_delete_unconfirmed:${expected.store}`);
  }
  if (expected.account !== undefined && body.account !== expected.account) {
    throw new Error(`store_delete_unconfirmed:${expected.store}`);
  }
  if (expected.username !== undefined && body.username !== expected.username) {
    throw new Error(`store_delete_unconfirmed:${expected.store}`);
  }
  if (expected.mxid !== undefined && body.mxid !== expected.mxid) {
    throw new Error(`store_delete_unconfirmed:${expected.store}`);
  }
}

/**
 * Checks owned groups through matrix-guard's Tuwunel adapter (`/internal/account-deletion/owned-groups/:mxid`).
 * Requires `{ ok: true, store: "matrix", mxid, owned: [...] }`; fails closed on any error or 404.
 */
export async function checkGuardOwnedGroups(
  mxid: string,
  config: { guardUrl: string; deletionSecret: string },
  fetchImpl: typeof fetch = fetch,
): Promise<OwnedGroupRoom[]> {
  if (!mxid || !config.guardUrl || !config.deletionSecret) {
    throw new Error("matrix_ownership_unavailable");
  }
  const endpoint = `${config.guardUrl.replace(/\/$/, "")}/internal/account-deletion/owned-groups/${encodeURIComponent(mxid)}`;
  const res = await fetchImpl(endpoint, {
    headers: { Authorization: `Bearer ${config.deletionSecret}` },
    signal: AbortSignal.timeout(10_000),
  });
  if (!res.ok) throw new Error(`matrix_ownership_unavailable:${res.status}`);
  const body = await res.json().catch(() => null) as { ok?: unknown; store?: unknown; mxid?: unknown; owned?: unknown } | null;
  if (!body || body.ok !== true || body.store !== "matrix" || body.mxid !== mxid || !Array.isArray(body.owned)) {
    throw new Error("matrix_ownership_unavailable:shape");
  }
  return body.owned as OwnedGroupRoom[];
}

export async function checkMatrixOwnedGroups(
  mxid: string,
  config: { baseUrl: string; adminToken: string },
  fetchImpl: typeof fetch = fetch,
): Promise<OwnedGroupRoom[]> {
  if (!mxid || !config.baseUrl || !config.adminToken) {
    throw new Error("matrix_ownership_unavailable");
  }
  const headers = { Authorization: `Bearer ${config.adminToken}` };
  const roomsRes = await fetchImpl(
    `${config.baseUrl.replace(/\/$/, "")}/_synapse/admin/v1/users/${encodeURIComponent(mxid)}/joined_rooms`,
    { headers, signal: AbortSignal.timeout(10_000) },
  );
  if (!roomsRes.ok) throw new Error(`matrix_ownership_unavailable:${roomsRes.status}`);
  const roomsJson = await roomsRes.json() as { joined_rooms?: unknown };
  if (!Array.isArray(roomsJson.joined_rooms)) throw new Error("matrix_ownership_unavailable:shape");

  const owned: OwnedGroupRoom[] = [];
  for (const roomId of roomsJson.joined_rooms) {
    if (typeof roomId !== "string") continue;
    const stateRes = await fetchImpl(
      `${config.baseUrl.replace(/\/$/, "")}/_synapse/admin/v1/rooms/${encodeURIComponent(roomId)}/state`,
      { headers, signal: AbortSignal.timeout(10_000) },
    );
    if (!stateRes.ok) throw new Error(`matrix_ownership_unavailable:${stateRes.status}`);
    const stateJson = await stateRes.json() as { state?: unknown };
    if (!Array.isArray(stateJson.state)) throw new Error("matrix_ownership_unavailable:state");
    const events = stateJson.state as MatrixStateEvent[];
    if (!isGroupRoomState(events)) continue;
    const createEv = events.find((e) => e.type === "m.room.create" && (e.state_key ?? "") === "");
    const powerEv = events.find((e) => e.type === "m.room.power_levels" && (e.state_key ?? "") === "");
    if (effectiveMatrixPower(createEv, powerEv, mxid) >= OWNER_POWER_LEVEL) {
      const nameEv = events.find((e) => e.type === "m.room.name" && (e.state_key ?? "") === "");
      const name = typeof nameEv?.content?.name === "string" ? nameEv.content.name : undefined;
      owned.push({ roomId, name });
    }
  }
  return owned;
}

/**
 * Runs each remaining deletion step idempotently. If any step throws, previously completed steps
 * remain recorded so a subsequent run safely resumes without repeating already-finished work.
 */
export async function runIdempotentPurge(
  record: DeletionRecord,
  executors: PurgeExecutors,
  markDone: (ownerId: string, step: DeletionStep) => Promise<void>,
): Promise<{ completedSteps: DeletionStep[]; pendingSteps: DeletionStep[]; failedStep?: DeletionStep }> {
  const done = new Set<DeletionStep>(record.completedSteps);
  const runners: Record<DeletionStep, () => Promise<void>> = {
    account_database: () => executors.accountDatabase(record.ownerId),
    matrix_account: () => executors.matrixAccount(record.ownerId, record.username, record.mxid ?? ""),
    sealed_files: () => executors.sealedFiles(record.ownerId),
    social_media: () => executors.socialMedia(record.ownerId),
    mailbox: () => executors.mailbox(record.ownerId, record.username),
    profile_and_photo: () => executors.profileAndPhoto(record.ownerId, record.username),
    push_tokens: () => executors.pushTokens(record.ownerId),
    group_invites: () => executors.groupInvites(record.ownerId),
    saved_keys: () => executors.savedKeys(record.ownerId),
  };

  for (const step of DELETION_STEPS) {
    if (done.has(step)) continue;
    try {
      await runners[step]();
      await markDone(record.ownerId, step);
      done.add(step);
    } catch {
      const completedSteps = DELETION_STEPS.filter((s) => done.has(s));
      const pendingSteps = DELETION_STEPS.filter((s) => !done.has(s));
      return { completedSteps, pendingSteps, failedStep: step };
    }
  }

  return {
    completedSteps: [...DELETION_STEPS],
    pendingSteps: [],
  };
}

export interface DueWorkerDeps {
  dueJobs: () => Promise<DeletionRecord[]>;
  resolveMxid: (ownerId: string) => Promise<string | null>;
  checkOwnership: (ownerId: string, mxid: string) => Promise<OwnedGroupRoom[]>;
  checkpointOwnership: (ownerId: string, mxid: string) => Promise<void>;
  /** Disables Auth access (bans user / blocks new writes & refreshes) BEFORE destructive cleanup begins. */
  revokeAccess: (ownerId: string) => Promise<void>;
  markAccessRevoked: (ownerId: string) => Promise<void>;
  executors: PurgeExecutors;
  markDone: (ownerId: string, step: DeletionStep) => Promise<void>;
  markFailed: (ownerId: string, error: string) => Promise<void>;
  finish: (ownerId: string) => Promise<void>;
  deleteAuthUser: (ownerId: string) => Promise<void>;
}

export interface DueWorkerSummary {
  processed: number;
  deleted: string[];
  blocked: { ownerId: string; reason: string }[];
  failed: { ownerId: string; step: string }[];
}

/**
 * Stores that accept authenticated user uploads and must be re-cleaned once if a legacy job
 * ran before `access_revoked_at` was recorded.
 */
const WRITABLE_UPLOAD_STEPS: readonly DeletionStep[] = ["sealed_files", "social_media", "mailbox"];

/**
 * Processes overdue deletion requests safely:
 * 1. Before destructive work starts, resolves/checks Matrix ownership and checkpoints `mxid` + timestamp.
 * 2. Bans/revokes Auth access BEFORE destructive cleanup starts so other signed-in devices cannot upload
 *    files into already-cleaned stores while retries are in flight. If a legacy job had already completed
 *    writable upload steps before access was revoked, re-runs those cleanups once access is blocked.
 * 3. On retries after destructive steps already started (e.g. after `profile_and_photo` deleted `profiles`
 *    or during Auth deletion), resumes directly from recorded progress without re-querying `profiles`.
 * 4. Calls finish() and deletes the authentication account strictly last.
 */
export async function runDueDeletions(deps: DueWorkerDeps): Promise<DueWorkerSummary> {
  const jobs = await deps.dueJobs();
  const summary: DueWorkerSummary = { processed: jobs.length, deleted: [], blocked: [], failed: [] };

  for (const job of jobs) {
    let activeJob: DeletionRecord = job;
    const alreadyVerified = Boolean(job.ownershipVerifiedAt && job.completedSteps.length > 0);

    if (!alreadyVerified) {
      let mxid = job.mxid ?? null;
      if (!mxid) {
        try {
          mxid = await deps.resolveMxid(job.ownerId);
        } catch {
          await deps.markFailed(job.ownerId, "ownership_check_unavailable");
          summary.blocked.push({ ownerId: job.ownerId, reason: "ownership_check_unavailable" });
          continue;
        }
      }
      if (!mxid) {
        await deps.markFailed(job.ownerId, "ownership_check_unavailable");
        summary.blocked.push({ ownerId: job.ownerId, reason: "ownership_check_unavailable" });
        continue;
      }

      let owned: OwnedGroupRoom[];
      try {
        owned = await deps.checkOwnership(job.ownerId, mxid);
      } catch {
        await deps.markFailed(job.ownerId, "ownership_check_unavailable");
        summary.blocked.push({ ownerId: job.ownerId, reason: "ownership_check_unavailable" });
        continue;
      }
      if (owned.length > 0) {
        await deps.markFailed(job.ownerId, "owned_groups_remaining");
        summary.blocked.push({ ownerId: job.ownerId, reason: "owned_groups_remaining" });
        continue;
      }

      try {
        await deps.checkpointOwnership(job.ownerId, mxid);
      } catch {
        await deps.markFailed(job.ownerId, "ownership_checkpoint_failed");
        summary.blocked.push({ ownerId: job.ownerId, reason: "ownership_checkpoint_failed" });
        continue;
      }
      activeJob = { ...job, mxid, ownershipVerifiedAt: new Date().toISOString() };
    }

    // Block further logins/refreshes/uploads BEFORE deleting or skipping any writable store.
    if (!activeJob.accessRevokedAt) {
      try {
        await deps.revokeAccess(job.ownerId);
        await deps.markAccessRevoked(job.ownerId);
      } catch {
        await deps.markFailed(job.ownerId, "access_revoke_failed");
        summary.failed.push({ ownerId: job.ownerId, step: "revoke_access" });
        continue;
      }
      // A legacy job that previously completed writable upload steps while Auth was still active
      // must re-clean those stores now that further writes are blocked.
      const priorSet = new Set<DeletionStep>(activeJob.completedSteps);
      const needsReclean = WRITABLE_UPLOAD_STEPS.some((s) => priorSet.has(s));
      activeJob = {
        ...activeJob,
        accessRevokedAt: new Date().toISOString(),
        completedSteps: needsReclean
          ? activeJob.completedSteps.filter((s) => !WRITABLE_UPLOAD_STEPS.includes(s))
          : activeJob.completedSteps,
      };
    }

    const result = await runIdempotentPurge(activeJob, deps.executors, deps.markDone);
    if (result.failedStep) {
      await deps.markFailed(job.ownerId, `step_failed:${result.failedStep}`);
      summary.failed.push({ ownerId: job.ownerId, step: result.failedStep });
      continue;
    }

    try {
      await deps.finish(job.ownerId);
      await deps.deleteAuthUser(job.ownerId);
      summary.deleted.push(job.ownerId);
    } catch {
      await deps.markFailed(job.ownerId, "auth_delete_failed");
      summary.failed.push({ ownerId: job.ownerId, step: "auth_user" });
    }
  }

  return summary;
}

export function constantTimeEqual(a: string, b: string): boolean {
  const enc = new TextEncoder();
  const left = enc.encode(a);
  const right = enc.encode(b);
  // No early return: a wrong length takes as long to refuse as a wrong letter.
  let diff = left.length ^ right.length;
  for (let i = 0; i < left.length; i++) diff |= left[i] ^ (right[i] ?? 0);
  return diff === 0;
}

export interface DeleteAccountHandlerDeps {
  workerSecrets: string[];
  userRpc: (authHeader: string, name: string, input?: Record<string, unknown>) => Promise<unknown>;
  resolveCallerOwner: (authHeader: string) => Promise<string | null>;
  pull?: (body: Record<string, unknown>) => Promise<Response>;
  checkOwnership?: (ownerId: string) => Promise<OwnedGroupRoom[]>;
  runDue?: () => Promise<DueWorkerSummary>;
  /** How many deletions are more than a day past due. */
  overdue: () => Promise<number>;
}

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}

export function createDeleteAccountHandler(deps: DeleteAccountHandlerDeps) {
  return async (request: Request): Promise<Response> => {
    const authHeader = request.headers.get("Authorization");
    if (!authHeader?.startsWith("Bearer ")) return jsonResponse({ error: "unauthorized" }, 401);
    const token = authHeader.slice("Bearer ".length);

    try {
      if (request.method === "GET") {
        const status = await deps.userRpc(authHeader, "account_deletion_status");
        if (!status) return new Response(null, { status: 204 });
        return jsonResponse(formatStatus(status as { scheduledFor: string; completedSteps: DeletionStep[] }));
      }

      if (request.method === "POST") {
        const body = await request.json() as { action?: string; username?: string };
        if (body.action === "run_due" || body.action === "report") {
          const allowed = deps.workerSecrets.some((s) => s.length > 0 && constantTimeEqual(token, s));
          if (!allowed) return jsonResponse({ error: "unauthorized" }, 401);
          if (deps.pull) return await deps.pull(body);
          if (!deps.runDue || body.action !== "run_due") return jsonResponse({}, 400);
          const { processed, deleted, blocked, failed } = await deps.runDue();
          // Counts only: whoever calls this has no use for who.
          return jsonResponse({
            processed,
            deleted: deleted.length,
            blocked: blocked.length,
            failed: failed.length,
            overdue: await deps.overdue(),
          });
        }
        if (body.action === "request") {
          if (!body.username) return jsonResponse({ error: "username required" }, 400);
          // Enforce session + two-factor (aal2) gate BEFORE any privileged identity or Matrix lookup.
          const ownerId = await deps.resolveCallerOwner(authHeader);
          if (!ownerId) return jsonResponse({ error: "unauthorized" }, 401);
          await deps.userRpc(authHeader, "account_deletion_status");
          let owned: OwnedGroupRoom[];
          try {
            owned = deps.checkOwnership ? await deps.checkOwnership(ownerId) : [];
          } catch {
            return jsonResponse({ error: "ownership_check_unavailable" }, 503);
          }
          if (owned.length > 0) {
            return jsonResponse({ error: "owned_groups", groups: owned }, 409);
          }
          const status = await deps.userRpc(authHeader, "request_account_deletion", { p_username: body.username });
          return jsonResponse(formatStatus(status as { scheduledFor: string; completedSteps: DeletionStep[] }));
        }
        if (body.action === "cancel") {
          const cancelled = await deps.userRpc(authHeader, "cancel_account_deletion");
          if (cancelled !== true) return jsonResponse({ error: "not_cancelled" }, 409);
          return new Response(null, { status: 204 });
        }
        return jsonResponse({ error: "unknown action" }, 400);
      }

      return new Response(null, { status: 405 });
    } catch (err) {
      const message = err instanceof Error ? err.message : "";
      if (message.includes(":401") || message.includes(":403")) return jsonResponse({ error: "unauthorized" }, 401);
      if (message.includes(":400") || message.includes(":422")) return jsonResponse({ error: "bad_request" }, 400);
      return jsonResponse({ error: "failed" }, 500);
    }
  };
}

export function formatStatus(record: { scheduledFor: string; completedSteps: string[] }) {
  const done = new Set(record.completedSteps);
  return {
    scheduledFor: record.scheduledFor,
    completedSteps: DELETION_STEPS.filter((s) => done.has(s)),
    pendingSteps: DELETION_STEPS.filter((s) => !done.has(s)),
    backupRetentionNote: "Backups let go of deleted data about a week later.",
  };
}

interface PullDeps {
  rpc: (name: string, args?: Record<string, unknown>) => Promise<unknown>;
  ban: (owner: string) => Promise<void>;
  removeBucketFolder: (bucket: string, owner: string) => Promise<void>;
}

const privateSteps = ["ownership", "matrix_account", "sealed_files", "social_media", "mailbox", "profile_and_photo", "push_tokens"];

export async function pullDeletion(body: Record<string, unknown>, deps: PullDeps): Promise<Response> {
  const report = (claim: string, step: string, ok: boolean) =>
    deps.rpc("account_deletion_report", { p_claim: claim, p_step: step, p_ok: ok });
  let result: unknown;
  if (body.action === "run_due" && Object.keys(body).length === 1) {
    const overdue = await deps.rpc("account_deletion_overdue");
    const jobs = await deps.rpc("account_deletion_due_jobs", { p_limit: 1 }) as unknown[];
    return jsonResponse({ overdue, job: jobs[0] ?? null });
  }
  if (body.action !== "report" || Object.keys(body).length !== 4 ||
      typeof body.claim !== "string" || !/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(body.claim) ||
      typeof body.step !== "string" || !privateSteps.includes(body.step) || typeof body.ok !== "boolean") {
    return jsonResponse({}, 400);
  }
  result = await report(body.claim, body.step, body.ok);
  const job = result as { step?: string; ownerId: string } | null;
  // Neither of these transitions can be submitted by the timer.
  if (job?.step === "ban" || job?.step === "storage") {
    let ok = true;
    try {
      if (job.step === "ban") await deps.ban(job.ownerId);
      else for (const bucket of ["content", "social-media", "avatars", "profile-backgrounds"]) {
        await deps.removeBucketFolder(bucket, job.ownerId);
      }
    } catch {
      ok = false;
    }
    result = await report(body.claim, job.step, ok);
  }
  return result ? jsonResponse(result) : jsonResponse({}, 409);
}
