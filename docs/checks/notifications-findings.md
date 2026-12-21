# Notifications · December 19

**Approved targets (B3, 2026-12-21):** 5 s delivery when the app is open, 30 s in the background.

Use notifications.md for targets. No real delivery measurements were authorized.

- **Necessary** NotificationHub.swift:128,198–221,248–275. An old round can block the next account for 25 seconds and fetch its replacement source. Bind work to the original session, discard stale results and recheck delivered alerts after suspension. Deduplicate within each account.
- **Necessary** N14. SystemReminders.swift:56, SystemAIReminders.swift:21 and HealthReminders.swift:59 omit shared capacity for personal calendar, Ask and Health. Count other requests, keep earliest eligible reminders and honor quiet hours. Preserve existing allocations. No arbitrary eviction.
- **Necessary** HealthReminders.swift:64 and NotificationsSetup.swift:105–112. Bind Health alerts to the active owner and clear pending goals at account change so previous health details cannot ring later.
- **Necessary** N1, N4, N6, N7. push.mjs:249,554 distinguishes silent wakes from visible Matrix pushes. Mail delivery (mail.mjs:289) has no equivalent notifier. VoiceCalls.swift:81 needs a live timeline. Delivery guarantees require server rollout, call capabilities and two real phones. No deployment or live send.
- **Necessary** N21 and S24. push.mjs:460,713–723 derives a stable lookup key only when configured with a persistent address key (`lastingNames`), and `/push/health` exposes `persistentNameKey` and `refuseUnstamped` directly (backed by `store.lastingNames`, not ephemeral `nameKey`). push.test.mjs:365,393–404 checks both simulated restart persistence and both `/push/health` modes. Owner must confirm persistence and stamped traffic before enabling rejection. No production values inspected.
- **Unnecessary: disregard** Adding browser notifications or guessing Social grouping or muted mention behavior would introduce unapproved behavior.

## Real-phone checklist

All three columns remain unchecked. Record send and arrival times, duplicate count, visible text with previews on/off, quiet and mute status, badge before and after reading elsewhere, activity inbox and tap destination. Record permission denial and re-enable, then sign out and verify no old alerts appear. Use synthetic content only.

| Case | Front | Background locked | Swiped away locked |
|---|---|---|---|
| DM and group, five messages ten seconds apart | — | — | — |
| Mention, reply and reaction | — | — | — |
| Call | — | — | — |
| Own mail, Gmail and iCloud separately | — | — | — |
| Social likes, comments, follows and requests | — | — | — |
| Invite, acceptance, access request and document | — | — | — |
| Calendar, tasks, alarm, timer, Health and Ask separately | — | — | — |
| Weather warnings | — | — | — |

No APNs, real sign-out, website read sync or extension timing proof. NotificationService.swift:66–90 checks the shared account again after fetch. NotificationHub.swift:363 is the permission path. Ask tap routing belongs to the separate Ask branch. Snapshot budgets cannot guarantee fairness across concurrent schedulers or reserve alarm slots. Owner decisions remain the 5/30 s targets, instant versus grouped Social, muted mentions and any priority split when full.

Local results on `claude/final-notifications` cover filtered notification unit tests (including deterministic session-ID reconciliation, same-ID overwrite isolation, mid-batch source replacement, and departing-owner cleanup fakes), all `server/push/push.test.mjs` tests, and the `Totality` Release iOS simulator build; no real-phone APNs or live server state was run. Under Swift concurrency, `NotificationHub` and session-stamped `NotificationCenterBackend` checks close async suspension gaps before/during removal and posting, while `UNUserNotificationCenter` itself has no atomic compare-and-remove predicate on iOS and existing unscoped seen identifiers will not match the new owner-scoped SHA-256 hashes (so alerts could repeat once after upgrading). Snapshot-based `PendingAlertBudget` remains subject to concurrent-scheduler slot competition and cannot reallocate slots globally across modules without replacing non-prefix alerts.
