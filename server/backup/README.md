# Nightly chat and account backups

From `/home/ubuntu/totality`, run `sudo backup/install.sh`, then
`docker compose up -d tuwunel alerts` to apply the mounts. Run
`sudo systemctl start totality-backup` for the first night and
`sudo backup/verify.sh` to test it. The timer runs at 10:00 UTC and catches up after downtime.

Seven dated nights share unchanged media, blobs, mailboxes and social files by hard link.
Never edit those files in place. Profiles, push and guard state, settings and secrets are
private copies. Each night records its RocksDB ID in `matrix-number`. Tuwunel keeps seven
database backups independently, so retries can expire an older ID early.
**Losing the disk loses every backup.** Keep the backup tree out of deployments and source control.

Watch reads only `backups/status/status.json`. Counts cover regular files and logical bytes
in the dated tree. Verification restores a scratch copy offline. It fails if the newest
database ID differs from the night's ID or live media counts have changed since the snapshot.

## Restore the latest complete night

1. Stop scheduling and writes with `sudo systemctl stop totality-backup.timer totality-backup.service`
   and `docker compose down`. As root, set `night=backups/nights/YYYY-MM-DD` to the chosen date.
   Check that `cat "$night/matrix-number"` matches the highest numeric file in
   `backups/matrix/meta`. Stop on a mismatch. Save the current folders and settings aside by renaming them.
2. Copy back the settings with `cp -a "$night"/{.env,secrets,cloudflared,compose.yml,tuwunel.toml,cloudflared.yml} .`
   and create empty storage with `install -d -m 0700 -o 1000 -g 1000 data`.
3. Run `docker compose run --rm --no-deps tuwunel --restore-backup --maintenance`.
   Confirm the database restored and opened. In the admin console run
   `users clear-one-time-keys` before letting clients reconnect, then exit maintenance.
4. Restore media with `cp -a "$night/data/media" data/` (move any empty media directory aside first).
   Restore the other folders with
   `cp -a "$night"/{blobs-data,mailboxes,social-media-data,profiles,push-data,matrix-guard-data} .`.
5. Run `backup/check-restore.sh "$night" .`. Go on only if it says PASS.
6. Run `docker compose up -d`, check service health, then `sudo systemctl start totality-backup.timer`.

## Account database copy

A read-only login dumps the Supabase database. The server seals the stream with a public
key before writing `accounts.cms` in the dated folder. The private key stays only on the
owner's Mac at `~/.totality-backup/key.pem`. **Without it, the copies cannot be opened.**
The dump includes the list of files in Supabase Storage, but omits the files themselves.
If the account copy fails, the night and Matrix copy are still published and Watch reports a failure.

## Server files

Keep these files in `/etc/totality-backup`, outside the repository.

- `db.env` contains shell assignments for `PGHOST`, `PGPORT`, `PGUSER`, `PGDATABASE` and
  `PGPASSWORD`, one per line. Restrict it to root.
- `public.pem` is the certificate containing the owner's public key.
- `supabase-ca.pem` is the CA certificate used to verify the database server.

## Check the account copy

On the owner's Mac, export `TOTALITY_SERVER` as the SSH destination and run
`bash server/backup/check-accounts.sh` from the repo root. It opens the latest night's
copy and restores it over SSH into a temporary, network-isolated Postgres instance
in memory on the server. Run `counts.sql` on the live database right after the night,
save its output, and pass that file as `LIVE_COUNTS`. A missing table or row fails the check, and so
does leaving the file out. The script ignores restore errors because plain Postgres lacks
Supabase roles and extensions.

## Restore accounts into Supabase

Use a fresh Supabase project with the migrations already applied. On the owner's Mac,
configure PostgreSQL connection settings for the destination with a login that can write.
From the folder containing the chosen `accounts.cms`, run these commands in Bash.
Restore `auth` first so account references resolve, then load the application and Storage data.

```bash
set -eo pipefail
restore_data() {
  openssl cms -decrypt -binary -inform DER -inkey ~/.totality-backup/key.pem -in accounts.cms |
    pg_restore --no-owner --no-acl --data-only --exit-on-error -d "${PGDATABASE:?}" "$@"
}
restore_data --schema=auth
restore_data --schema=public --schema=private --schema=storage
```

Compare row counts before switching clients over. Recover Storage files separately.
