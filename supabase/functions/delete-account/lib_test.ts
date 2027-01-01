import { assertEquals, assertRejects } from "https://deno.land/std@0.224.0/assert/mod.ts";
import {
  checkGuardOwnedGroups,
  checkMatrixOwnedGroups,
  createDeleteAccountHandler,
  DELETION_STEPS,
  requireStoreDeletion,
  runDueDeletions,
  runIdempotentPurge,
  type DeletionStep,
  type PurgeExecutors,
} from "./lib.ts";

function makeExecutors(calls: string[], failOnce?: DeletionStep): PurgeExecutors {
  let failed = false;
  const step = (name: DeletionStep) => async () => {
    calls.push(name);
    if (failOnce === name && !failed) {
      failed = true;
      throw new Error(`simulated failure at ${name}`);
    }
  };
  return {
    accountDatabase: step("account_database"),
    matrixAccount: step("matrix_account"),
    sealedFiles: step("sealed_files"),
    socialMedia: step("social_media"),
    mailbox: step("mailbox"),
    profileAndPhoto: step("profile_and_photo"),
    pushTokens: step("push_tokens"),
    groupInvites: step("group_invites"),
    savedKeys: step("saved_keys"),
  };
}

Deno.test("a failed checkpoint leaves the step pending for retry", async () => {
  const calls: string[] = [];
  const result = await runIdempotentPurge(
    { ownerId: "throwaway-user", username: "throwaway", scheduledFor: "2027-01-04T00:00:00Z", completedSteps: [] },
    makeExecutors(calls),
    async () => { throw new Error("checkpoint unavailable"); },
  );
  assertEquals(calls, ["account_database"]);
  assertEquals(result.completedSteps, []);
  assertEquals(result.pendingSteps, [...DELETION_STEPS]);
});

Deno.test("runs every deletion step once and completes cleanly", async () => {
  const calls: string[] = [];
  const marked: DeletionStep[] = [];
  const result = await runIdempotentPurge(
    { ownerId: "throwaway-user", username: "throwaway", scheduledFor: "2027-01-04T00:00:00Z", completedSteps: [] },
    makeExecutors(calls),
    async (_id, s) => { marked.push(s); },
  );
  assertEquals(result.failedStep, undefined);
  assertEquals(result.pendingSteps, []);
  assertEquals(result.completedSteps, [...DELETION_STEPS]);
  assertEquals(marked, [...DELETION_STEPS]);
  assertEquals(calls, [...DELETION_STEPS]);
});

Deno.test("resumes safely after a failed step without repeating completed steps", async () => {
  const calls: string[] = [];
  const marked: DeletionStep[] = [];
  const executors = makeExecutors(calls, "mailbox");

  const first = await runIdempotentPurge(
    { ownerId: "throwaway-user", username: "throwaway", scheduledFor: "2027-01-04T00:00:00Z", completedSteps: [] },
    executors,
    async (_id, s) => { marked.push(s); },
  );
  assertEquals(first.failedStep, "mailbox");
  assertEquals(first.completedSteps, ["account_database", "matrix_account", "sealed_files", "social_media"]);

  calls.length = 0;
  const second = await runIdempotentPurge(
    { ownerId: "throwaway-user", username: "throwaway", scheduledFor: "2027-01-04T00:00:00Z", completedSteps: first.completedSteps },
    executors,
    async (_id, s) => { marked.push(s); },
  );
  assertEquals(second.failedStep, undefined);
  assertEquals(second.pendingSteps, []);
  assertEquals(second.completedSteps, [...DELETION_STEPS]);
  assertEquals(calls, ["mailbox", "profile_and_photo", "push_tokens", "group_invites", "saved_keys"]);
});

Deno.test("checkMatrixOwnedGroups detects v12 implicit creator ownership and fails closed on outage", async () => {
  const mxid = "@alice:usetotality.com";
  const mockFetch = (async (input: RequestInfo | URL) => {
    const url = String(input);
    if (url.endsWith("/joined_rooms")) {
      return new Response(JSON.stringify({ joined_rooms: ["!group:usetotality.com", "!dm:usetotality.com"] }), { status: 200 });
    }
    if (url.includes("!group")) {
      return new Response(JSON.stringify({
        state: [
          { type: "m.room.create", state_key: "", sender: mxid, content: { room_version: "12" } },
          { type: "m.room.topic", state_key: "", content: { topic: "app.totality.groups.v1" } },
          { type: "m.room.name", state_key: "", content: { name: "Secret Club" } },
          { type: "m.room.power_levels", state_key: "", content: { users: {} } },
        ],
      }), { status: 200 });
    }
    return new Response(JSON.stringify({ state: [{ type: "m.room.create", state_key: "", sender: mxid, content: { room_version: "12" } }] }), { status: 200 });
  }) as typeof fetch;

  const owned = await checkMatrixOwnedGroups(mxid, { baseUrl: "http://matrix.local", adminToken: "secret" }, mockFetch);
  assertEquals(owned, [{ roomId: "!group:usetotality.com", name: "Secret Club" }]);

  const failingFetch = (async () => new Response(null, { status: 503 })) as typeof fetch;
  await assertRejects(() => checkMatrixOwnedGroups(mxid, { baseUrl: "http://matrix.local", adminToken: "secret" }, failingFetch));
});

Deno.test("runDueDeletions blocks owned groups, retries failed steps, and deletes Auth strictly last", async () => {
  const events: string[] = [];
  const marked: DeletionStep[] = [];
  const failed: string[] = [];

  const blocked = await runDueDeletions({
    dueJobs: async () => [{ ownerId: "u-owner", username: "owner", mxid: "@owner:usetotality.com", scheduledFor: "2027-01-01T00:00:00Z", completedSteps: [] }],
    resolveMxid: async () => "@owner:usetotality.com",
    checkOwnership: async () => [{ roomId: "!owned:usetotality.com", name: "Unpublished Group" }],
    checkpointOwnership: async () => { throw new Error("should not checkpoint blocked owner"); },
    revokeAccess: async () => { throw new Error("should not revoke blocked owner"); },
    markAccessRevoked: async () => { throw new Error("should not mark blocked owner"); },
    executors: makeExecutors(events),
    markDone: async (_id, s) => { marked.push(s); },
    markFailed: async (_id, e) => { failed.push(e); },
    finish: async () => { events.push("finish"); },
    deleteAuthUser: async () => { events.push("delete_auth_user"); },
  });
  assertEquals(blocked.deleted, []);
  assertEquals(blocked.blocked, [{ ownerId: "u-owner", reason: "owned_groups_remaining" }]);
  assertEquals(events, []);
  assertEquals(failed, ["owned_groups_remaining"]);

  // Fail once at push_tokens (AFTER profile_and_photo deleted the profiles row).
  const partialEvents: string[] = [];
  const partialMarked: DeletionStep[] = [];
  const partialFailed: string[] = [];
  let checkpointedMxid: string | null = null;
  let accessRevoked = false;
  const retryExecs = makeExecutors(partialEvents, "push_tokens");
  const firstRun = await runDueDeletions({
    dueJobs: async () => [{ ownerId: "u-1", username: "throwaway", scheduledFor: "2027-01-01T00:00:00Z", completedSteps: [] }],
    resolveMxid: async () => "@throwaway:usetotality.com",
    checkOwnership: async () => [],
    checkpointOwnership: async (_id, mxid) => { checkpointedMxid = mxid; },
    revokeAccess: async () => { partialEvents.push("revoke_access"); },
    markAccessRevoked: async () => { accessRevoked = true; },
    executors: retryExecs,
    markDone: async (_id, s) => { partialMarked.push(s); },
    markFailed: async (_id, e) => { partialFailed.push(e); },
    finish: async () => { partialEvents.push("finish"); },
    deleteAuthUser: async () => { partialEvents.push("delete_auth_user"); },
  });
  assertEquals(checkpointedMxid, "@throwaway:usetotality.com");
  assertEquals(accessRevoked, true);
  assertEquals(partialEvents[0], "revoke_access");
  assertEquals(firstRun.deleted, []);
  assertEquals(firstRun.failed, [{ ownerId: "u-1", step: "push_tokens" }]);
  assertEquals(partialEvents.includes("delete_auth_user"), false);
  assertEquals(partialFailed, ["step_failed:push_tokens"]);

  // Retry after profile deletion: resolveMxid & checkOwnership MUST NOT run again (profiles row is gone!).
  const resumeEvents: string[] = [];
  const resumeFailed: string[] = [];
  const secondRun = await runDueDeletions({
    dueJobs: async () => [{
      ownerId: "u-1",
      username: "throwaway",
      mxid: checkpointedMxid,
      ownershipVerifiedAt: "2027-01-01T00:00:01Z",
      accessRevokedAt: "2027-01-01T00:00:02Z",
      scheduledFor: "2027-01-01T00:00:00Z",
      completedSteps: partialMarked,
    }],
    resolveMxid: async () => { throw new Error("profiles row already deleted"); },
    checkOwnership: async () => { throw new Error("must not re-check after destructive steps began"); },
    checkpointOwnership: async () => { throw new Error("already checkpointed"); },
    revokeAccess: async () => { throw new Error("access already revoked"); },
    markAccessRevoked: async () => { throw new Error("already marked"); },
    executors: makeExecutors(resumeEvents),
    markDone: async (_id, s) => { partialMarked.push(s); },
    markFailed: async (_id, e) => { resumeFailed.push(e); },
    finish: async () => { resumeEvents.push("finish"); },
    deleteAuthUser: async () => { throw new Error("simulated auth delete outage"); },
  });
  assertEquals(secondRun.deleted, []);
  assertEquals(secondRun.failed, [{ ownerId: "u-1", step: "auth_user" }]);
  assertEquals(resumeEvents, ["push_tokens", "group_invites", "saved_keys", "finish"]);
  assertEquals(resumeFailed, ["auth_delete_failed"]);

  // Final retry after Auth outage: skips all 9 completed steps, finishes, and deletes Auth strictly last.
  const finalEvents: string[] = [];
  const thirdRun = await runDueDeletions({
    dueJobs: async () => [{
      ownerId: "u-1",
      username: "throwaway",
      mxid: checkpointedMxid,
      ownershipVerifiedAt: "2027-01-01T00:00:01Z",
      accessRevokedAt: "2027-01-01T00:00:02Z",
      scheduledFor: "2027-01-01T00:00:00Z",
      completedSteps: [...DELETION_STEPS],
    }],
    resolveMxid: async () => { throw new Error("profiles row already deleted"); },
    checkOwnership: async () => { throw new Error("must not re-check"); },
    checkpointOwnership: async () => { throw new Error("already checkpointed"); },
    revokeAccess: async () => { throw new Error("already revoked"); },
    markAccessRevoked: async () => { throw new Error("already marked"); },
    executors: makeExecutors(finalEvents),
    markDone: async () => { throw new Error("no steps left"); },
    markFailed: async () => { throw new Error("unexpected failure"); },
    finish: async () => { finalEvents.push("finish"); },
    deleteAuthUser: async () => { finalEvents.push("delete_auth_user"); },
  });
  assertEquals(thirdRun.deleted, ["u-1"]);
  assertEquals(finalEvents, ["finish", "delete_auth_user"]);
});

Deno.test("legacy retry re-cleans upload stores after revoking access, and 25 blocked jobs never starve a newer job", async () => {
  // P1-2: Legacy partial job without accessRevokedAt must ban access AND re-run sealed_files/social_media/mailbox.
  const legacyCalls: string[] = [];
  const legacy = await runDueDeletions({
    dueJobs: async () => [{
      ownerId: "u-legacy",
      username: "legacy",
      mxid: "@legacy:usetotality.com",
      ownershipVerifiedAt: "2027-01-01T00:00:01Z",
      scheduledFor: "2027-01-01T00:00:00Z",
      completedSteps: ["account_database", "matrix_account", "sealed_files", "social_media", "mailbox"],
    }],
    resolveMxid: async () => { throw new Error("already verified"); },
    checkOwnership: async () => { throw new Error("already verified"); },
    checkpointOwnership: async () => { throw new Error("already verified"); },
    revokeAccess: async () => { legacyCalls.push("revoke_access"); },
    markAccessRevoked: async () => { legacyCalls.push("mark_access_revoked"); },
    executors: makeExecutors(legacyCalls),
    markDone: async () => {},
    markFailed: async () => { throw new Error("unexpected"); },
    finish: async () => { legacyCalls.push("finish"); },
    deleteAuthUser: async () => { legacyCalls.push("delete_auth_user"); },
  });
  assertEquals(legacy.deleted, ["u-legacy"]);
  assertEquals(legacyCalls.slice(0, 5), ["revoke_access", "mark_access_revoked", "sealed_files", "social_media", "mailbox"]);

  // P1-1: 25 blocked jobs ahead of 1 eligible job in a batch still let the eligible job complete.
  const blocked25 = Array.from({ length: 25 }, (_, i) => ({
    ownerId: `blocked-${i}`,
    username: `b${i}`,
    mxid: `@b${i}:usetotality.com`,
    scheduledFor: "2027-01-01T00:00:00Z",
    completedSteps: [] as DeletionStep[],
  }));
  const goodJob = {
    ownerId: "good-26",
    username: "good",
    mxid: "@good:usetotality.com",
    scheduledFor: "2027-01-02T00:00:00Z",
    completedSteps: [] as DeletionStep[],
  };
  const goodEvents: string[] = [];
  const fair = await runDueDeletions({
    dueJobs: async () => [...blocked25, goodJob],
    resolveMxid: async () => { throw new Error("mxid present"); },
    checkOwnership: async (id) => id.startsWith("blocked-") ? [{ roomId: `!r-${id}:usetotality.com` }] : [],
    checkpointOwnership: async () => {},
    revokeAccess: async () => { goodEvents.push("revoke_access"); },
    markAccessRevoked: async () => {},
    executors: makeExecutors(goodEvents),
    markDone: async () => {},
    markFailed: async () => {},
    finish: async () => { goodEvents.push("finish"); },
    deleteAuthUser: async () => { goodEvents.push("delete_auth_user"); },
  });
  assertEquals(fair.blocked.length, 25);
  assertEquals(fair.deleted, ["good-26"]);
  assertEquals(goodEvents[0], "revoke_access");
});

Deno.test("requireStoreDeletion and checkGuardOwnedGroups reject 404 and unconfirmed payloads", async () => {
  const notFound = (async () => new Response(null, { status: 404 })) as typeof fetch;
  await assertRejects(() =>
    requireStoreDeletion("http://mail/mail/admin/mailboxes/u-1", "s".repeat(32), { store: "mailbox", account: "u-1" }, { fetchImpl: notFound })
  );

  const missingAck = (async () => new Response(JSON.stringify({ ok: true }), { status: 200 })) as typeof fetch;
  await assertRejects(() =>
    requireStoreDeletion("http://push/push/admin/accounts/u-1", "s".repeat(32), { store: "push_tokens", account: "u-1" }, { fetchImpl: missingAck })
  );

  const wrongAccount = (async () => new Response(JSON.stringify({ deleted: true, store: "blobs", account: "other" }), { status: 200 })) as typeof fetch;
  await assertRejects(() =>
    requireStoreDeletion("http://blobs/blobs/admin/accounts/u-1", "s".repeat(32), { store: "blobs", account: "u-1" }, { fetchImpl: wrongAccount })
  );

  const confirmed = (async () => new Response(JSON.stringify({ deleted: true, store: "social_media", account: "u-1" }), { status: 200 })) as typeof fetch;
  await requireStoreDeletion("http://media/social/media/admin/accounts/u-1", "s".repeat(32), { store: "social_media", account: "u-1" }, { fetchImpl: confirmed });

  await assertRejects(() =>
    checkGuardOwnedGroups("@alice:usetotality.com", { guardUrl: "http://guard", deletionSecret: "s".repeat(32) }, notFound)
  );
  const guardOk = (async () => new Response(JSON.stringify({
    ok: true, store: "matrix", mxid: "@alice:usetotality.com", owned: [{ roomId: "!g:usetotality.com", name: "Club" }],
  }), { status: 200 })) as typeof fetch;
  const rooms = await checkGuardOwnedGroups("@alice:usetotality.com", { guardUrl: "http://guard", deletionSecret: "s".repeat(32) }, guardOk);
  assertEquals(rooms, [{ roomId: "!g:usetotality.com", name: "Club" }]);
});

Deno.test("handler blocks password-only two-factor sessions before any ownership lookup", async () => {
  let ownershipCalls = 0;
  const handler = createDeleteAccountHandler({
    workerSecrets: ["cron-secret-value"],
    resolveCallerOwner: async (auth) => auth === "Bearer aal1-tok" ? null : "u-1",
    checkOwnership: async () => {
      ownershipCalls++;
      return [{ roomId: "!secret:usetotality.com", name: "Private Room" }];
    },
    userRpc: async () => null,
    runDue: async () => ({ processed: 0, deleted: [], blocked: [], failed: [] }),
    overdue: async () => 0,
  });

  const denied = await handler(new Request("http://local/delete-account", {
    method: "POST",
    headers: { Authorization: "Bearer aal1-tok", "Content-Type": "application/json" },
    body: JSON.stringify({ action: "request", username: "throwaway" }),
  }));
  assertEquals(denied.status, 401);
  assertEquals(ownershipCalls, 0);
  const text = await denied.text();
  assertEquals(text.includes("Private Room"), false);
  assertEquals(text.includes("!secret"), false);
});

Deno.test("handler enforces Matrix ownership on request and worker secret on run_due", async () => {
  let runDueCalls = 0;
  let scheduleCalls = 0;
  let owned: { roomId: string; name?: string }[] = [{ roomId: "!g:usetotality.com", name: "Club" }];
  const handler = createDeleteAccountHandler({
    workerSecrets: ["cron-secret-value"],
    resolveCallerOwner: async (auth) => auth === "Bearer user-tok" ? "u-1" : null,
    checkOwnership: async () => owned,
    userRpc: async (_auth, name) => {
      if (name === "request_account_deletion") {
        scheduleCalls++;
        return { scheduledFor: "2027-01-04T00:00:00Z", completedSteps: [] };
      }
      return null;
    },
    runDue: async () => {
      runDueCalls++;
      return { processed: 0, deleted: [], blocked: [], failed: [] };
    },
    overdue: async () => 0,
  });

  const deniedWorker = await handler(new Request("http://local/delete-account", {
    method: "POST",
    headers: { Authorization: "Bearer user-tok", "Content-Type": "application/json" },
    body: JSON.stringify({ action: "run_due" }),
  }));
  assertEquals(deniedWorker.status, 401);
  assertEquals(runDueCalls, 0);

  const blockedSchedule = await handler(new Request("http://local/delete-account", {
    method: "POST",
    headers: { Authorization: "Bearer user-tok", "Content-Type": "application/json" },
    body: JSON.stringify({ action: "request", username: "throwaway" }),
  }));
  assertEquals(blockedSchedule.status, 409);
  assertEquals(scheduleCalls, 0);

  owned = [];
  const okSchedule = await handler(new Request("http://local/delete-account", {
    method: "POST",
    headers: { Authorization: "Bearer user-tok", "Content-Type": "application/json" },
    body: JSON.stringify({ action: "request", username: "throwaway" }),
  }));
  assertEquals(okSchedule.status, 200);
  assertEquals(scheduleCalls, 1);

  const okWorker = await handler(new Request("http://local/delete-account", {
    method: "POST",
    headers: { Authorization: "Bearer cron-secret-value", "Content-Type": "application/json" },
    body: JSON.stringify({ action: "run_due" }),
  }));
  assertEquals(okWorker.status, 200);
  assertEquals(runDueCalls, 1);
});

Deno.test("run_due refuses every wrong secret as it refuses a stranger, and answers with counts only", async () => {
  let runs = 0;
  const handler = createDeleteAccountHandler({
    workerSecrets: ["c".repeat(32)],
    resolveCallerOwner: async () => null,
    checkOwnership: async () => [],
    userRpc: async () => null,
    runDue: async () => {
      runs++;
      return { processed: 2, deleted: ["u-1"], blocked: [{ ownerId: "u-2", reason: "owned_groups_remaining" }], failed: [] };
    },
    overdue: async () => 1,
  });
  const call = (auth?: string) =>
    handler(new Request("http://local/delete-account", {
      method: "POST",
      headers: auth === undefined ? {} : { Authorization: auth },
      body: JSON.stringify({ action: "run_due" }),
    }));
  const stranger = await (await call()).text();
  for (const auth of ["Bearer ", "Bearer x", `Bearer ${"c".repeat(31)}`, `Bearer ${"c".repeat(33)}`, `Bearer ${"d".repeat(32)}`]) {
    const answer = await call(auth);
    assertEquals(answer.status, 401);
    assertEquals(await answer.text(), stranger);
  }
  assertEquals(runs, 0);
  const answer = await call(`Bearer ${"c".repeat(32)}`);
  assertEquals(await answer.json(), { processed: 2, deleted: 1, blocked: 1, failed: 0, overdue: 1 });
});
