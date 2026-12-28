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
  scheduledFor: string;
  completedSteps: DeletionStep[];
}

export interface PurgeExecutors {
  accountDatabase: (ownerId: string) => Promise<void>;
  matrixAccount: (ownerId: string, username: string) => Promise<void>;
  sealedFiles: (ownerId: string) => Promise<void>;
  socialMedia: (ownerId: string) => Promise<void>;
  mailbox: (ownerId: string, username: string) => Promise<void>;
  profileAndPhoto: (ownerId: string, username: string) => Promise<void>;
  pushTokens: (ownerId: string) => Promise<void>;
  groupInvites: (ownerId: string) => Promise<void>;
  savedKeys: (ownerId: string) => Promise<void>;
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
    matrix_account: () => executors.matrixAccount(record.ownerId, record.username),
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
      done.add(step);
      await markDone(record.ownerId, step);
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

export function formatStatus(record: { scheduledFor: string; completedSteps: string[] }) {
  const done = new Set(record.completedSteps);
  return {
    scheduledFor: record.scheduledFor,
    completedSteps: DELETION_STEPS.filter((s) => done.has(s)),
    pendingSteps: DELETION_STEPS.filter((s) => !done.has(s)),
    backupRetentionNote: "Backups let go of deleted data about a week later.",
  };
}
