# Two-factor sign-in: security note

Decision B7. The codes are standard authenticator-app codes (TOTP), made and checked by Supabase Auth.
Nothing here has been deployed or run against the real server yet.

## How it works

- **On:** the iPhone asks for the recovery key, Supabase makes the authenticator's key, and nothing counts until the first code is right. Supabase then ends every session that didn't give a code. The app also removes paired browsers and signs out other Messages sessions.
- **Sign-in:** a password sign-in on the iPhone is held in memory, apart from the app's own session, until its code is right. The website does the same. Neither saves the half sign-in.
- **Off, or moving to another app:** needs a code first.
- **Lost authenticator:** password plus recovery key, on the iPhone (below).

Encryption keys play no part. The content key, its backup, the recovery key and Messages' keys are never changed, and a code never unlocks anything.

## Where a password alone is refused

Supabase marks each session `aal1` (password) or `aal2` (password and code). The rule everywhere: an account with a confirmed authenticator needs `aal2`.

| What accepts a Totality session | How it's covered |
|---|---|
| Tables, views and functions through the Data API | `gate.check_session` runs before every request and answers 401. This also covers functions that run with their owner's rights, which row policies miss. |
| Every table in `public` | A restrictive `second_step` policy as well, so it holds without the Data API (Realtime, for one, which the app doesn't use). |
| Stored files (`storage.objects`) | The same restrictive policy. |
| `matrix-login` | Refuses, so no new Matrix session starts. |
| `group-invites` | Refuses. |
| `two-factor-reset` | Takes a password-only session on purpose, and does nothing without the recovery key's signature. |
| Mail, blobs, social media, push, profile, and the gateway | Each checks the account's authenticators in Supabase's answer and the level in the token. |
| Supabase Auth itself | Its own rules: `aal2` to remove an authenticator, add another, or change the password. |

These take no Totality session, so there is nothing to check: `message-gate`, the mail and send workers and alerts (shared secrets); `form-check`, invites and published pages (open to signed-out people); the Matrix server and its guard (Matrix tokens).

**A new table** must end its migration with `select gate.guard_tables();`. `scripts/check-schema-invariants.sql` fails without it.

## Getting back in with the recovery key

1. The iPhone derives an Ed25519 signing key from the recovery key (HKDF, with a label nothing else uses). Only the public half goes on file. It opens nothing, and the recovery key can't be worked out from it.
2. After the password, the server gives a random challenge: one use, five minutes, tied to that session, five an hour for each account.
3. The iPhone signs the challenge with the account's ID. The server checks it against the key on file.
4. Every other session ends first, then the authenticator is removed. If a step fails, two-factor stays on.

The recovery key never leaves the iPhone. The website never asks for it.

## Threats

| Threat | Met by |
|---|---|
| Stolen password | Gets no data (table above). Turning two-factor off needs a code or the recovery key's signature. |
| Stolen password used before two-factor was on, to put the thief's own reset key on file | The app replaces the key on file right after the first code. While two-factor is on, a different key needs a code from the last five minutes. |
| Devices and browsers already signed in | Their sessions end when it's turned on. The iPhone notices when it opens and asks for a sign-in; browsers clear themselves. |
| Replayed or shared reset challenge | Used up by any answer, right or wrong. |
| Setup key leaking | It isn't logged, saved or printed. It's hidden in the app switcher and in recordings. A screenshot of the setup screen throws that key away. Copying it stays on this iPhone for two minutes. |
| Being locked out | It can't be turned on without a recovery key that opens the backup, or before the reset function answers. |

## What's left

- **Guessing codes with a known password.** Supabase limits tries by network address (15 a minute), not by account. One address trying nonstop has roughly a 6% chance a day, and many addresses have more. A limit by account needs Supabase's MFA hook, which is on a paid plan: the owner's decision.
- **A signed-in, unlocked session.** The app asks for a fresh code to turn two-factor off, but Supabase itself only needs an `aal2` session. Someone who takes a live session's token could turn it off directly.
- **Ended sessions fade out.** The access token of a session that had given a code can work for up to an hour after it ends. Our servers remember a good sign-in for up to 60 seconds.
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

Until 1 to 3 are done, the app refuses to turn two-factor on and changes nothing. It can't tell whether step 4 is done, so the app has to go last: those servers wouldn't ask for a code until then.
