# Alerts and the account deletion timer

`alerts.mjs` tells the owner when something stops working. It also runs account deletion: a person asks in
the app, has 7 days to cancel, and then the `delete-account` function removes the account. Nothing else
starts that last part.

## How the timer works
Once an hour the `alerts` service posts `{"action":"run_due"}` to
`$SUPABASE_URL/functions/v1/delete-account` with `ACCOUNT_DELETION_CRON_SECRET`. The database decides who is
due, by its own clock, and hands each job to one run at a time for 15 minutes. A run that fails or stops half
way is taken up again. The answer holds counts only, and nothing is logged.

The owner gets one note when a deletion is more than a day past due (a count), or when the worker hasn't
answered for a day, and one when that's over. These need `ALERT_EMAIL` or `ALERT_USERNAME`; the timer
itself doesn't.

## The secret
`ACCOUNT_DELETION_CRON_SECRET`: 32 or more random characters, made by the owner. It goes in two places and
never in the repository:
1. Supabase's function secrets.
2. The server's `.env`.

Without it, or if it's shorter, the timer doesn't run.

## Order of going live
1. Apply the migration `20261228000001_account_deletion.sql` (run `scripts/check-schema-invariants.sql` after).
2. Update the server's services, each with `ACCOUNT_DELETION_SECRET`: Matrix guard, files, social media,
   mail, profiles, push.
3. Set the function's secrets (`ACCOUNT_DELETION_SECRET`, `ACCOUNT_DELETION_CRON_SECRET` and the six store
   addresses `MATRIX_GUARD_ADMIN_URL`, `BLOBS_ADMIN_URL`, `SOCIAL_MEDIA_ADMIN_URL`, `PROFILE_ADMIN_URL`,
   `MAIL_ADMIN_URL`, `PUSH_ADMIN_URL`), then deploy `delete-account`.
4. Put `ACCOUNT_DELETION_CRON_SECRET` in the server's `.env` and recreate `alerts`.

Before step 1 reaches real people, run the deletion case in `server/matrix-tests`.
