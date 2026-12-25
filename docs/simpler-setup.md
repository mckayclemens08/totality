# Simpler setup

The owner asked for this on 2026-12-25 ("we gotta simplify the whole setup process … login, creating an account,
everything") and approved the mockup, the automatic recovery key and the password reset the same day.

## What changed

| | Before | Now |
|---|---|---|
| Create an account | Username, password, password again, then the recovery key: read it, write it down, type it back | Username and password |
| Recovery key | A step nobody could skip | Made by the iPhone and kept in its Keychain. One reminder on Home to keep a copy |
| New iPhone | Password, then the recovery key | Password. The key is typed only if iCloud Keychain didn't bring it |
| Forgotten password | No way back | Username, recovery key, new password |
| A group link | Review, Ask to join, wait, then Accept | Join. The group opens when it's ready |
| Notifications | Asked at launch | Asked once there's a group, a chat or a reminder to be told about |
| Home | Every module | Five small tiles and a place to add more. Homes that exist already don't change |

## The recovery key

- The iPhone makes it with the system's random generator, saves it to the Keychain, **reads it back**, and only then
  sends the locked backup. If the Keychain won't keep it, no backup is made.
- It's kept as an iCloud Keychain item (`kSecAttrSynchronizable`, readable only while unlocked). Apple encrypts iCloud
  Keychain end to end. If the person has it off, the key stays on that iPhone. The app can't tell which, so it says
  "Saved on this iPhone" and never that it synced.
- **Totality's servers never get it.** They hold what they held before: a backup it locks, and public halves of keys
  made from it.
- Each account's key has its own name with a hash of the key, so two devices making one at once can't overwrite each
  other's. The one that opens the account's backup counts; the rest are deleted once this device has joined.
- A kept key is used only if it opens this account's backup. One put there by something else does nothing.
- All of this belongs to one account and one sign-in. Signing out stops it at its next step, and the server refuses
  anything made for someone other than whoever is signed in.
- Signing out leaves it, or a forgotten password couldn't be replaced on that iPhone.
- Seeing it, copying it, or using it to replace a password asks for Face ID, Touch ID or the passcode first. That guards
  against someone holding an unlocked phone, not against the app itself. A device with no passcode is refused. The key
  leaves the screen after two minutes, or when the app does. Joining a backup with a kept key asks for nothing.
- A device that joined before this change keeps working and isn't changed. Its key is kept the next time it's typed.
- If both servers ever lose the backup, a device that had joined it puts it back with **the very key it used**, never one
  picked by date. A joined device without that key makes a new one only when asked.
- **A device that never joined can't replace a lost backup** once the account has anything encrypted on the server, with
  or without the key. It doesn't have the content key, so a new backup would lock the person out of their own things. It
  says so instead. (The check and the new backup are two requests. A device uploading its first encrypted thing ever
  between them, while both backups are gone, would slip through.) A lost backup of an account that only ever had chats can't be told apart from a new account.
- Content on a device that no account owns is asked about, and "Yes, it's mine" needs Face ID or the passcode.

## Replacing a forgotten password

1. The iPhone derives an Ed25519 key from the recovery key (HKDF, its own label) and puts the public half on file.
2. To reset: the server gives a challenge that lasts five minutes. The iPhone signs the username, the challenge and a
   hash of the new password. The server checks the signature against the key on file.
3. The server takes the challenge for good, then sets the password. In that same database change every session ends,
   paired browsers are told to wipe themselves, and the recovery key stops replacing an authenticator's code. If the
   password is refused, none of that happens. A second change of password within ten minutes of a reset ends every
   session too, so two resets at once can't leave one behind.
4. The iPhone signs in, then ends the other Messages sessions, and tries again each time it opens until it has. It notes
   that before asking, so an answer that never arrives doesn't lose it.

**Any change of password takes the key off file**, however it's made. So a key put on
file by someone who had the old password goes with that password. The owner's iPhone puts its own back.

The password still opens nothing. The recovery key can replace a password; a password can't get anyone the key.

## Threats

| Threat | Met by |
|---|---|
| Guessing the recovery key | 256 random bits, and only a signature is ever checked. |
| Finding out which usernames exist | Every username gets a challenge, and no account, no key on file and a wrong key get the same answer. |
| Replaying a reset, or changing the password in one | The signature covers the username, the challenge and the new password. A used challenge is kept for a day, far longer than it lasts, so it never works again, even with the same key back on file. |
| A password thief putting their own key on file | They can only where there's none, and the owner's iPhone puts one there when the account is made. A new password clears it. The app notices when the key on file isn't the person's. |
| Recovery key alone, with two-factor on | It can replace the password but not the code (`docs/two-factor-security.md`). |
| Someone holding the unlocked phone | Face ID or the passcode before the key shows. |

## What's left

- **The key now sits beside the saved password.** Someone who gets into the person's iCloud Keychain has both, and
  then everything. Before, they'd have needed a key kept elsewhere. That's the cost of not asking people to write it
  down, and two-factor is the answer for anyone it matters to.
- **iCloud Keychain off, one iPhone, no copy kept:** losing that iPhone loses the content. The reminder on Home is for
  this, and the recovery key page says it.
- **A device signed in with a stolen password** can put a key on file for an older account whose owner hasn't updated
  Totality. It lets the thief reset the password, which they could already change, and still opens nothing.
- **Trying resets nonstop** isn't limited by account. Each try is one signature check against a 256-bit key.
- **Accounts from before** can replace a password only after a device that has the key opens this version.

## Turning this on, in order

1. The migration `20261225000001_password_reset.sql`.
2. The edge function `password-reset`.
3. The invite site, whose association file lets iPhone save the password.
4. The app.
