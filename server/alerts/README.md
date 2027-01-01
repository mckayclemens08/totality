# Alerts and the account deletion timer

Once an hour alerts posts `{"action":"run_due"}` over HTTPS to
`$SUPABASE_URL/functions/v1/delete-account`. The database clock determines when
the seven days are over. Each pull leases one due job for 15 minutes. A timer
handles up to 25 jobs in a round. Only the worker receives identities. Keep
request and response bodies out of logs.

Alerts checks Matrix ownership over Docker. The function bans sign-in and
revokes sessions. Alerts then deactivates Matrix and clears blobs, social media,
mail, the profile card and push registrations. Each reply must identify the
right store and account. Reports contain only action, claim, step and success.
The database locks the claim and accepts only its next step before expiry.
The function clears Storage and the last database transaction checks ownership
and completion again, purges records and removes the Auth user.

A failed step backs off. An interrupted run expires. A new claim repeats the
private checks and idempotent cleanup. A deletion overdue by a day or a worker
silent for a day triggers one warning and one recovery note. Set `ALERT_EMAIL`
or `ALERT_USERNAME` for notices. They contain counts only.

## Undeployed — run order

1. Get owner approval and prove the Matrix case in `server/matrix-tests` with
   a disposable account. Confirm retry after deactivation. Require reviewed,
   merged changes, a restorable backup and a passing spare database run.
2. Apply pending migrations in timestamp order. Run
   `scripts/check-schema-invariants.sql` after each file and stop on any row.
   Include `20261225000001_password_reset.sql`, `20261228000001_account_deletion.sql`,
   `20261228000002_native_device_sessions.sql` and
   `20261230000002_social_post_versions.sql`. Hold
   `20261231000002_private_doc_pages.sql` for the website release below.
3. Deploy `supabase/functions/password-reset` and then `replace-key-backup`.
   Verify fresh password and authenticator enrollment, recovery, refusal of
   reuse and the gateway's appended client address for rate limits.
4. Generate two distinct random secrets of at least 32 characters each.
   Keep `ACCOUNT_DELETION_SECRET` only on the server. In `server/compose.yml`
   it connects alerts to matrix-guard, blobs, social-media, mail, profile and
   push on Docker port 8080. Run `./make-matrix-admin.sh`,
   which puts `MATRIX_ADMIN_TOKEN` in `.env` for the guard and restarts chat twice.
   Update the six services including `matrix-guard/guard.mjs` and
   `profile/profile.mjs`. Keep `DELETION_AND_GROUPS_LIVE=false`.
   Keep all administration paths outside the tunnel. Verify chat and private
   acknowledgements before enabling pulls.
5. Set `ACCOUNT_DELETION_CRON_SECRET` in the function environment and deploy
   `supabase/functions/delete-account`. It needs no store addresses or Docker
   credential. Verify request and cancellation. Set the matching cron secret
   and `SUPABASE_URL` on the server and recreate alerts with `alerts/alerts.mjs`.
   Verify a full disposable run, retry and counts. Disable pulls by removing
   the cron secret and recreating alerts. Completed removal is irreversible.
6. Only once deletion and public groups are both live, set
   `DELETION_AND_GROUPS_LIVE=true`, recreate profile and verify `/privacy`.
7. Release private document pages together with the website. Publish the
   compatible `web/site/src/net.ts` and `web/site/src/published/pages.ts` first,
   then apply the held migration in that release and repeat the schema check.
   Verify both group and individual links. If the site waits, both wait.
