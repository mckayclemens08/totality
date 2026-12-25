# Two-factor sign-in: security note

Decision B7. The codes are standard authenticator-app codes (TOTP), made and checked by Supabase Auth.
Nothing here has been deployed or run against the real server yet.

## How it works

- **On:** the iPhone uses the recovery key it holds, already checked against the account's backup, or asks for it. Supabase makes the authenticator's key, and nothing counts until the first code is right. That same code confirms the recovery key as the way back in. Supabase then ends every session that didn't give a code. The app also removes paired browsers and signs out other Messages sessions.
- **Sign-in:** a password sign-in on the iPhone is held in memory, apart from the app's own session, until its code is right. The website does the same. Neither saves the half sign-in.
- **Off:** needs a code first.
- **Moving to another app:** needs the recovery key and a code first. The old app's codes keep working until the server has the recovery key confirmed for the new one. If that's interrupted, both work until it's finished.
- **Lost authenticator:** password plus recovery key, on the iPhone (below).

Encryption keys play no part. The content key, its backup, the recovery key and Messages' keys are never changed, and a code never unlocks anything.

## Where a password alone is refused

Supabase marks each session `aal1` (password) or `aal2` (password and code). The rule everywhere: an account with a confirmed authenticator needs `aal2`.

The database also needs the session itself to be live, for every signed-in account. A token outlives its session by up to an hour, so without this, tokens refused while two-factor was on would work again once it came off. Signed-out readers of published pages and the servers' own role (`service_role`) carry no person, so neither check applies to them.

**What it costs:** two index lookups (one session, one account's authenticators) before each request to the Data API, and the same two once for each guarded table a statement touches. No extra network calls.

| What accepts a Totality session | How it's covered |
|---|---|
| Tables, views and functions through the Data API | `gate.check_session` runs before every request and answers 401. This also covers functions that run with their owner's rights, which row policies miss. |
| Every table in `public` | A restrictive `second_step` policy as well, so it holds without the Data API (Realtime, for one, which the app doesn't use). |
| Stored files (`storage.objects`) | The same restrictive policy. |
| `matrix-login` | Refuses, so no new Matrix session starts. |
| `group-invites` | Refuses. |
| `two-factor-reset` | Takes a password-only session on purpose, and does nothing without the recovery key's signature. |
| Mail, blobs, social media, push, profile, and the gateway | Each asks Supabase about the token, then checks the account's authenticators and the level in the token. Only sign-ins that gave a code are remembered (blobs, social media, push and the gateway, for 60 seconds). A password-only one is asked about every time. |
| Supabase Auth itself | Its own rules: `aal2` to remove an authenticator, add another, or change the password. |

These take no Totality session, so there is nothing to check: `message-gate`, the mail and send workers and alerts (shared secrets); `form-check`, invites and published pages (open to signed-out people); the Matrix server and its guard (Matrix tokens).

**A new table** must end its migration with `select gate.guard_tables();`. `scripts/check-schema-invariants.sql` fails without it.

## Getting back in with the recovery key

1. The iPhone derives an Ed25519 signing key from the recovery key (HKDF, with a label nothing else uses). Only the public half goes on file. It opens nothing, and the recovery key can't be worked out from it.
2. After the password, the server gives a random challenge: one use, five minutes, tied to that session, five an hour for each session.
3. The iPhone signs the challenge with the account's ID. The server checks it against the key on file.
4. Every other session ends first. Then the authenticators are removed, as the database lists them at that moment.
5. The database confirms that none is left, ends any session started meanwhile and takes the key off file. Only then does the reset report success.

**The key on file only counts for authenticators it was confirmed with**, by a code less than five minutes old. It can't be put there while two-factor is off, or with a password or an open session alone. If the connection drops before it's confirmed, recovery is refused and the app asks for a code to finish.

The app never sends the recovery key; it sends signatures. It's typed into a secure field, which keeps other companies' keyboards out and is blank in screenshots. Show displays it for ten seconds. The website never asks for it.

## Threats

| Threat | Met by |
|---|---|
| Stolen password | Gets no data (table above). Turning two-factor off needs a code or the recovery key's signature. |
| Stolen password used before two-factor was on, to put the thief's own reset key on file | The server takes a key only with a fresh code, and only for the authenticators in use then. There's nothing to plant. |
| Stolen password used to block the owner's recovery | Each session has its own challenge and its own five tries, so nobody can use up or replace someone else's. |
| An old token working again after two-factor comes off | The database refuses a token whose session has ended. |
| Devices and browsers already signed in | Their sessions end when it's turned on. The iPhone notices when it opens and asks for a sign-in; browsers clear themselves. |
| Replayed or shared reset challenge | Used up by any answer, right or wrong. |
| Setup key leaking | It isn't logged, saved or printed. It's hidden in the app switcher and in recordings. A screenshot of the setup screen throws that key away. Copying it stays on this iPhone for two minutes. |
| Being locked out | It can't be turned on without a recovery key that opens the backup, or before the server passes the check below. |

## With the recovery key kept on the iPhone

Since 2026-12-25 the recovery key is made and kept for the person (`docs/simpler-setup.md`), so most people never
type it here. The app checks the kept key against the backup before it counts. Two things follow:

- **A forgotten password can be replaced with the recovery key, but that never gets past two-factor.** The reset
  takes the two-factor key off file, so the recovery key can't stand in for a code until a code confirms it again.
  Whoever reset the password still needs a code to sign in.
- **Losing both the password and the authenticator at once locks the account.** The recovery key can replace one of
  them, not both.

## What's left

- **Guessing codes with a known password.** Supabase limits tries by network address (15 a minute), not by account. One address trying nonstop has roughly a 6% chance a day, and many addresses have more. A limit by account needs Supabase's MFA hook, which is on a paid plan: the owner's decision.
- **A signed-in, unlocked session.** The app asks for a fresh code to turn two-factor off, but Supabase itself only needs an `aal2` session. Someone who takes a live session's token could turn it off directly.
- **Ended sessions on our servers.** Blobs, social media, push and the gateway remember a sign-in that gave a code for up to 60 seconds after it ends.
- **Signing the owner out over and over.** Someone with the password can end the account's other sessions through Supabase Auth, which could interrupt a recovery while they keep at it. A recovery takes a few seconds and can be tried again.
- **After a recovery-key reset** the account has only its password until two-factor is set up again. The Account page asks for that. If the password may be known, change it too.
- **A password-only session can still reach Supabase Auth's own endpoints**: it can read the username and the list of authenticators, and sign out.
- **A password thief acting first.** While two-factor is off, someone with the password can turn it on with their own authenticator, as they could already change the password.
- **Content already on a device** stays there when its session ends, as with signing out.
- **Codes on screen** aren't hidden from a deliberate screenshot; each lasts about a minute and a half.
- **Public group managers** are asked to turn it on and can't turn it off in the app. The server doesn't enforce that.

## Turning this on, in order

1. Supabase dashboard, Authentication, Multi-Factor: TOTP enrol and verify both enabled.
2. The database:
   1. Sign in to the website with a test account and leave it open and unlocked for a minute.
   2. Run `scripts/check-before-two-factor.sql`. It counts the live sessions and checks that the website's real token names one of them. **Go on only if every row says ok.** The migration makes this a rule for every signed-in request, so a token that names no session would be refused at once. Anyone holding such a token gets back in by signing in again.
   3. Run the migration `20261223220000_two_factor.sql`.
   4. Check that the `authenticator` role has `pgrst.db_pre_request` set, that the open website still loads after a refresh, that the iPhone still syncs, and that a published page opens signed out. If any of these fails, run `scripts/rollback-two-factor-1-stop.sql`.
3. The edge functions `two-factor-reset`, `matrix-login` and `group-invites`.
4. The servers: mail, blobs, social media, push, profile and gateway.
5. The website.
6. The app.

Before turning two-factor on, the app asks `two-factor-reset` whether it's safe. That proves:

- the request check and every table's policy are in the database, and the reset function can reach its own steps there
- Supabase's admin side answers and takes the function's key
- the running `matrix-login` and `group-invites` are versions that refuse a password alone

A yes is remembered for five minutes. If codes are switched off in the dashboard (step 1), Supabase refuses to start or finish the setup. The check does not cover step 4 or 5. **The app has to go last:** without step 4 those servers accept a password alone, and without step 5 the website can't sign in to an account with two-factor on.

## Taking it back

If requests start failing, step 1 is enough to fix it and deletes nothing. **From step 1 on, a password alone reaches the data of accounts that have two-factor on.** Codes are still asked for at sign-in, and our own servers still check.

1. Run `scripts/rollback-two-factor-1-stop.sql`. The checks let everyone through at once, then the setting is cleared and the Data API is told to reload.
2. Check real requests: a published page signed out, the website signed in, and the iPhone. In the browser's network panel, answers from `/rest/v1/` must no longer carry the header `X-Second-Step-Check`. While they do, the Data API hasn't reloaded: run `notify pgrst, 'reload config';` and look again.

To take it out completely, carry on:

3. Everyone who has two-factor on turns it off in the app. The next script refuses to run until they have, because it deletes what lets a recovery key replace a code.
4. Run `scripts/rollback-two-factor-2-remove.sql`. It's one transaction: if anything newer still uses these parts, nothing is removed.
5. Repeat the checks in step 2.
6. Run `supabase migration repair --status reverted 20261223220000`, so the migration can be applied again later. A later migration that calls `gate.guard_tables()` needs that line removed until then.
7. The edge functions, servers, website and app can stay as they are. The app finds the server isn't ready and refuses to turn two-factor on.

To turn it back on after step 1 alone, run the definitions of `gate.session_ok` and `gate.check_session` from the migration again (as `create or replace`), then its `alter role` and `notify` lines.
