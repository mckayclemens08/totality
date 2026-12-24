# Ringing calls

Voice calls ring like phone calls with Totality closed or the phone locked, through CallKit and Apple's VoIP pushes. The call itself hasn't changed: its invitation, answer and end still go through the encrypted chat, and the audio is end-to-end encrypted and may travel through a relay.

## How a call rings
1. The caller's phone sends the encrypted invitation, then asks `matrix-guard` to ring the chat (`POST /_matrix/client/unstable/app.totality.ring`, a room ID and a random call ID).
2. The guard checks who is asking, that the chat has exactly two people, and the message gate: the one that already decides who may message whom, blocks included.
3. The guard tells `server/push`, which sends a VoIP push to that person's call tokens. Apple drops it after 45 seconds.
4. The phone reports the call to CallKit at once, with the name it has kept for that chat, then opens the chat to fetch the invitation.
5. An answer connects as before. CallKit owns the audio session, so WebRTC waits for it.

The homeserver can't start the ring itself: to it, a call looks like any other encrypted message.

## What each party learns

| Who | What |
|---|---|
| Our Matrix guard | That this account rang this chat, and when. Kept in memory only, to count the limits. |
| Supabase | The caller's and the other person's usernames, for the message gate, as for an invitation. |
| Our push service | The username to ring, the room ID and the call ID. It keeps none of them. It keeps the call token, as it does the ordinary one, with a random registration ID the phone made for it. |
| Apple | That this phone got a call push, when, the room ID, the call ID and the registration ID. No names. |
| The caller | Nothing about whether anyone rang. Blocked, not allowed and no phone all get the same answer. A caller over the limit is told so. |

The name is worked out on the phone. For that it keeps the names and usernames in your two-person chats, and which are blocked, in this iPhone's Keychain, readable after the first unlock and never backed up. Signing out removes them.

A call push isn't end-to-end encrypted and nothing in the app says it is. What's said on the call, and the invitation, are.

## Every push reports a call
iOS ends an app that gets a VoIP push and doesn't report a call, so `CallRules.plan` always returns one.

| The push | What's reported |
|---|---|
| A live call | Rings, with the name if this phone knows it |
| Phone not unlocked since it started | Rings as "Totality call". Once the phone is unlocked it checks whose call it is, then connects |
| Caller already hung up | A new ID, ended at once |
| Blocked | A new ID with no name, ended at once. The server should have stopped it already |
| Signed out | A new ID, ended at once |
| For an account signed in here before | A new ID with no name, ended at once |
| "Ring like a phone call" is off | A new ID, ended at once, by a CallKit provider made only for that. Nothing is turned back on |
| Malformed | A new ID, ended at once |
| 45 seconds old or more | A new ID, ended at once, kept as a missed call |
| Already in a call | Shown and ended at once, kept as a missed call |
| The same call again | The same ID, which iOS turns down |

## Limits
One person can ring one chat 5 times in 10 minutes, and make 30 calls an hour in all. Refused calls count too. The same call asked for again within an hour rings nobody. The phone keeps the first limit as well, for calls that arrive while Totality is open.

## Tokens
The call token has its own list on the push service, under the ordinary token's rules: one account at a time, only its owner removes it, forgotten when Apple says it's gone. It's removed on sign-out, when it changes, and when "Ring like a phone call" is turned off. Only the guard can use it, with `CALL_PUSH_SECRET`.

Each time an account's token is given, the phone makes a random registration ID, keeps it in its Keychain, and gets it back in every push. A push with any other ID never rings. A removal that couldn't reach the push service waits on the phone until that account signs in here again. Apple also reports the token gone, and it moves to the next account that registers it.

## China
Apple doesn't allow CallKit in apps from its China store. If the App Store country is China or the phone's region is China, Totality never registers a call token, at launch included. If one was registered before, it's turned off, and only a push already on its way is still reported and ended. Before the first unlock only the region can be read, not the store. Calls ring inside the app and arrive as ordinary alerts, and the Calls switches are hidden.

## Known limits
- A second call can't be answered in place of the first.
- Tapping a call in the Phone app's Recents only calls back once Messages has loaded.
- A phone that was off during a call gets the quiet "Voice call" alert, not a missed call in People.

## Test on two iPhones
Turn Totality's microphone on first by making one ordinary call. Phone A calls phone B.

1. B locked: it rings full screen with A's name. Slide to answer and talk both ways.
2. B with Totality swiped away: it rings. Answer, then end it from A. B's screen closes too.
3. B in another app: a banner. Decline it. A sees "Call declined."
4. A hangs up before B answers: B stops ringing and shows "Missed voice call". The chat shows it with Call back.
5. During a call, try Mute, Speaker and the lock screen's own buttons. Lock and unlock B.
6. During a call, ring B from an ordinary phone. Hold and answer, then come back. Sound returns both ways.
7. Restart B and don't unlock it. Call: it rings as "Totality call". Unlock and answer.
8. Block A on B. A calls: B stays silent.
9. Call six times in ten minutes. The sixth is refused on A.
10. Sign out on B. A calls: B stays silent.
11. In Notifications, turn off "Ring like a phone call". B gets an ordinary alert.
12. Turn on airplane mode on A mid-call. Within about 20 seconds B's call ends, and the chat says "Call dropped".
