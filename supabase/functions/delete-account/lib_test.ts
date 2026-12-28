import { assertEquals, assertRejects } from "https://deno.land/std@0.224.0/assert/mod.ts";
import {
  checkMatrixOwnedGroups,
  createDeleteAccountHandler,
  DELETION_STEPS,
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
    dueJobs: async () => [{ ownerId: "u-owner", username: "owner", scheduledFor: "2027-01-01T00:00:00Z", completedSteps: [] }],
    checkOwnership: async () => [{ roomId: "!owned:usetotality.com", name: "Unpublished Group" }],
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

  // Fail once at mailbox, ensure Auth user is NOT deleted.
  const partialEvents: string[] = [];
  const partialMarked: DeletionStep[] = [];
  const partialFailed: string[] = [];
  const retryExecs = makeExecutors(partialEvents, "mailbox");
  const firstRun = await runDueDeletions({
    dueJobs: async () => [{ ownerId: "u-1", username: "throwaway", scheduledFor: "2027-01-01T00:00:00Z", completedSteps: [] }],
    checkOwnership: async () => [],
    executors: retryExecs,
    markDone: async (_id, s) => { partialMarked.push(s); },
    markFailed: async (_id, e) => { partialFailed.push(e); },
    finish: async () => { partialEvents.push("finish"); },
    deleteAuthUser: async () => { partialEvents.push("delete_auth_user"); },
  });
  assertEquals(firstRun.deleted, []);
  assertEquals(firstRun.failed, [{ ownerId: "u-1", step: "mailbox" }]);
  assertEquals(partialEvents.includes("delete_auth_user"), false);
  assertEquals(partialFailed, ["step_failed:mailbox"]);

  // Second run resumes from completed steps and deletes Auth strictly last.
  const resumeEvents: string[] = [];
  const secondRun = await runDueDeletions({
    dueJobs: async () => [{ ownerId: "u-1", username: "throwaway", scheduledFor: "2027-01-01T00:00:00Z", completedSteps: partialMarked }],
    checkOwnership: async () => [],
    executors: makeExecutors(resumeEvents),
    markDone: async (_id, s) => { partialMarked.push(s); },
    markFailed: async () => { throw new Error("unexpected failure"); },
    finish: async () => { resumeEvents.push("finish"); },
    deleteAuthUser: async () => { resumeEvents.push("delete_auth_user"); },
  });
  assertEquals(secondRun.deleted, ["u-1"]);
  assertEquals(resumeEvents, [
    "mailbox",
    "profile_and_photo",
    "push_tokens",
    "group_invites",
    "saved_keys",
    "finish",
    "delete_auth_user",
  ]);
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
