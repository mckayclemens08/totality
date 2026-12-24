# Two-factor sign-in: security note

Decision B7. The codes are standard authenticator-app codes (TOTP), made and checked by Supabase Auth.
Nothing here has been deployed or run against the real server yet.

## How it works

- **On:** the iPhone asks for the recovery key, Supabase makes the authenticator's key, and nothing counts until the first code is right. That same code confirms the recovery key as the way back in. Supabase then ends every session that didn't give a code. The app also removes paired browsers and signs out other Messages sessions.
- **Sign-in:** a password sign-in on the iPhone is held in memory, apart from the app's own session, until its code is right. The website does the same. Neither saves the half sign-in.
- **Off, or moving to another app:** needs a code first.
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
2. The migration `20261223220000_two_factor.sql`. Then check that the `authenticator` role has `pgrst.db_pre_request` set.
3. The edge functions `two-factor-reset`, `matrix-login` and `group-invites`.
4. The servers: mail, blobs, social media, push, profile and gateway.
5. The website.
6. The app.

Before turning two-factor on, the app asks `two-factor-reset` whether it's safe. That proves:

- the request check and every table's policy are in the database, and the reset function can reach its own steps there
- Supabase's admin side answers and takes the function's key
- the running `matrix-login` and `group-invites` are versions that refuse a password alone

A yes is remembered for five minutes. If codes are switched off in the dashboard (step 1), Supabase refuses to start or finish the setup. The check does not cover step 4 or 5. **The app has to go last:** without step 4 those servers accept a password alone, and without step 5 the website can't sign in to an account with two-factor on.
