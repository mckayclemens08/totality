import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { DELETION_STEPS, runIdempotentPurge, type DeletionStep, type PurgeExecutors } from "./lib.ts";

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
