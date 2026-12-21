# Final review: step 5 (notifications)

**Decision:** Combine Codex's `claude/notification-sweep` as the base with Antigravity's `/push/health` observability signal from `agy/notification-sweep`, fixing every confirmed bug from both cross-reviews and both Step 5 second-check passes.

## Confirmed issues in Codex (`claude/notification-sweep`)
1. **`Sources/TotalityAI/Services/SystemAIReminders.swift` — Unsorted budget slice:** Filtered reminders were sliced before sorting by `fireDate`, risking far-future alerts crowding out sooner ones. Fixed via `SystemAIReminders.eligible(_:room:now:)` sorting earliest-first within available slots.
2. **`SystemReminders.swift`, `SystemAIReminders.swift`, `HealthReminders.swift`, `RootView.swift` — Session races across async notification calls:**
   - Pre-removal owner/revision guards (`SystemReminders`, `SystemAIReminders`, `HealthReminders`) ensure a stale account scheduler cannot remove the active account's requests before adding.
   - `totality.session` request metadata plus unified `NotificationCenterBackend.removeMatching(identifier:expectedOwner:expectedSession:)` ensure both post-add reconciliation and delayed departing/legacy cleanup remove only matching requests (`session == expectedSession`, or legacy `session == nil && owner == expectedOwner`), never deleting a newer account's replacement using the same identifier (e.g. `health.goal.calories`).
   - `RootView` captures `departingOwner` before `NotificationsSetup.disconnect()`, and `SystemReminders.clearableDeparting(...)` + `SystemReminders.clearPending` / `SystemAIReminders.clearPending` remove departing targets via `removeMatching(identifier:expectedOwner:expectedSession:)`. Removing Calendar from Home uses `SystemReminders.clearPendingForHiddenModule(...)`, clearing both session-tagged and legacy reminders scoped to the active owner and session revision.
   - `SystemReminders.eligible(_:prefix:room:now:)` filters expired items before sorting/slicing.
3. **`NotificationHub.swift` — Same-session source replacement:** Tracks `(module, ObjectIdentifier(source), notes)` and validates `sources[module]` identity before posting and across every `post(...)` iteration so mid-batch adapter replacements stop immediately.
4. **Snapshot budget limitation (documented):** `PendingAlertBudget` inspects a per-call snapshot of `pendingRequests()`; concurrent schedulers cannot reserve slots atomically across modules, and sorting applies within each scheduler's eligible set rather than preempting already-scheduled non-prefix alerts. In addition, Apple's `UNUserNotificationCenter.removePendingNotificationRequests(withIdentifiers:)` API does not offer an atomic compare-and-remove predicate on iOS, so `DefaultNotificationCenterBackend.removeMatching` checks `pendingRequests()`/`deliveredNotifications()` immediately before removal (unit-tested with a lock-serialized `FakeBackend`).

## Confirmed issues in Antigravity (`agy/notification-sweep`)
1. **`server/push/push.mjs:460` & `server/push/push.test.mjs` — False positive `persistentNameKey`:** Used `Boolean(this.store?.nameKey)`, which is always `true` because `PushStore` generates an ephemeral key (`randomBytes(32)`) when `nameKey` is omitted. Fixed to report `Boolean(this.store?.lastingNames)` and test both unkeyed (`false`) and keyed (`true`, with `pushGate` coupled) `/push/health` responses.
2. **`HealthReminders.swift` — Default `owner: String? = nil` fallback:** Rejected in favor of Codex's mandatory owner binding (`HealthModel.reminderOwner` + `hub.owner` + `NotificationsSetup.disconnect`).
3. **Skipped `NotificationHub` fixes:** Omitted session revision cancellation, owner-scoped SHA-256 `seenID`, post-suspension abort, and shared `PendingAlertBudget`.

## Cross-review points adjudicated
- **Rejected:** Antigravity's per-module `maxPending = 6` hard cap. Kept `PendingAlertBudget` using remaining unallocated iOS pending capacity (`max(0, 64 - otherPendingCount)`) per scheduler.
- **Accepted:** Codex's `lastingNames` catch, pre-removal/post-add/sign-out session-ID isolation catches, mid-batch `post(...)` source check, expired Calendar filter, and accurate documentation; Antigravity's `SystemAIReminders` sorting & post-await preference catches.
