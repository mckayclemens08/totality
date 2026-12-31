# Trial restore checklist

Proves a night's backup can be brought back. Do it on a spare, disposable copy, never over the running
one, and only with the owner's OK. Commands are in `server/backup/README.md`. Write no secret,
address or name into notes or screenshots.

1. Right after a night succeeds, run `server/backup/counts.sql` on the live database and save the output.
2. `sudo backup/verify.sh` says PASS (the chat database opens with no network).
3. Restore the night into an empty folder, then `backup/check-restore.sh <night> <restored>` says PASS.
4. `check-accounts.sh` with `LIVE_COUNTS` set to the saved output says PASS.
5. Restore the accounts into a fresh project with the migrations applied, then run
   `scripts/check-schema-invariants.sql` there: no output.
6. With two test accounts on the restored copy: each reads their own things; neither reads the other's
   private things; an old sealed message and file open; an uninvited account is refused.
7. Record the date, the night used and PASS or FAIL for each step. One FAIL means the restore failed.
8. Delete the spare copy.

Still to decide or record: a copy kept off the server's disk (today every night is on that one disk),
and Supabase Storage files, which the account copy lists but does not hold.
