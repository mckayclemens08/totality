# Check 2: notifications

**Goal (owner, 2026-12-07):** "a comprehensive check of the notification system to determine why it's slow, nonexistent, or deficient." You also reported alerts "sending in clusters" (2026-12-15).

## What "working" means (pass targets)

Every row below is tested **on a real phone** in three phone states: **app in front, app in background, app swiped away**, with the phone **locked**. Times are from the send to the alert showing.

| Kind of alert | Target | Shows |
|---|---|---|
| Message in a 1:1 chat or group channel | ≤ 5 s, every state | sender and decrypted text (or "New message" if Show Previews is off) |
| @mention, reply in a thread, reaction to your message | ≤ 5 s | who and what |
| Incoming call (1:1, later group voice) | rings like a phone call in every state | caller name |
| Mail to your @usetotality.com address | ≤ 30 s | sender and subject |
| Gmail (instant sync on) | ≤ 30 s | sender and subject |
| iCloud mail | whenever iOS allows background refresh (no push exists) | sender and subject |
| Social: like, comment, follow, request | ≤ 30 s | who and what |
| Group invite, invite link accepted, access request, shared doc | ≤ 30 s | who and which group |
| Calendar alerts, task due, Clock alarms and timers, Health goal reminder, Ask reminders | on time to the minute; alarms ring through Focus | the item's title |
| Weather warnings | ≤ 15 min after issue | the warning |

And for every kind:
- it has a switch on the Notifications page and quiet hours apply as agreed (alarms and warnings ring through);
- muted chats and groups stay silent and don't count in the badge;
- reading something anywhere (phone or website) clears its alert and fixes the badge;
- it opens the right screen when tapped;
- it appears in the activity inbox where that inbox covers it;
- **no clustering:** 5 messages sent 10 s apart arrive as 5 alerts about 10 s apart.

A row that misses its target is a finding.

## In scope

- The push server (`server/push`), the Matrix pusher and guard stamping, the mail server's delivery push, the Gmail push path.
- The notification extension (PR 353), `NotificationHub` and every module's source, the 64-slot pending budget, background refresh.
- Permissions: the one permission prompt, what happens when it's denied, and the way back.
- Sign-out: the phone stops getting the old account's pushes.
- The activity inbox (bell and heart) as the in-app list of the same events.

## Out of scope

- New kinds of alert nobody has agreed to. They go in "seen in passing".
- How the alerts look beyond their text (sender photos via Communication Notifications), unless you ask for it.
- Website (browser) notifications. They don't exist yet; this would be a new feature with a mockup.

## Already done

N2 partly, N3, N11, N12, N13, N15, N16, N17, N18, N19, N20 (PRs 328, 336). N1 and N10 for **Messages only** (PR 353, the extension). Activity inbox, Social heart and Health reminders (PR 352).

## Still open

- **N1 for everything else:** Social, Gmail, invites and group events still use silent pushes, which iOS batches (the cause of the clustering).
- **N4:** your @usetotality.com mail has no push.
- **N6:** calls don't ring when the app is closed (no PushKit or CallKit).
- **N7:** the before/after device timing, which needs the second account.
- **N14:** confirm the 64-slot budget is shared fairly now that Groups and Health add alerts.
- **N21:** confirm `PUSH_ADDRESS_KEY` survives a server restart.
- Turning on "refuse unstamped pushers" (S24), waiting since 2026-12-12.

## Method, step by step

1. **Test matrix on device.** You and the friend's account (or a second phone of yours) send each kind in each phone state. I give you a one-page checklist; you note arrival times, or send me the device log and I read them.
2. Where a row fails, trace it: server log → APNs response → extension log → hub source.
3. Write `.claude/notification-check-2.md`: the filled matrix, causes, findings marked Necessary/Unnecessary, PR batches.
4. **You approve.** Build, then re-run only the failed rows of the matrix.

## Done when

- every row of the matrix passes in all three phone states, or the miss is listed with the reason (for example iCloud has no push);
- clustering is gone;
- every approved item is merged or listed as blocked.

## What this needs from you

- **The second account on a second phone.** Most rows can't be tested with one person. Without it I can only test what one account can send itself (reminders, alarms, mail from outside), and the rest stays "not checked".
- About 30 minutes for the first run of the checklist, and 10 for the re-run.

## Questions for you

1. Are the times right? (5 s for messages and calls, 30 s for mail and Social.)
2. Should Social likes and follows be instant alerts, or is a slower, grouped "3 new likes" fine?
3. Should a muted group still alert you when someone @mentions you?
