# Final review: step 5 (notifications)

**Decision:** Combine Codex's `claude/notification-sweep` as the base with Antigravity's `/push/health` observability signal from `agy/notification-sweep`, fixing every confirmed bug from both cross-reviews and the Step 5 second-check review.

## Confirmed issues in Codex (`claude/notification-sweep`)
1. **`Sources/TotalityAI/Services/SystemAIReminders.swift` — Unsorted budget slice:** Filtered reminders were sliced before sorting by `fireDate`, risking far-future alerts crowding out sooner ones. Fixed via `SystemAIReminders.eligible(_:room:now:)` sorting earliest-first within available slots.
2. **`SystemReminders.swift`, `SystemAIReminders.swift`, `HealthReminders.swift`, `RootView.swift` — Stale removal and in-flight addition races:** Calendar and Ask deleted pending requests before validating session ownership, async sign-out cleanup ran without session scoping (and omitted `SystemReminders(groups: true)`), expired Calendar items could consume budget slots, and `center.add(...)` did not reconcile an account switch or toggle-off occurring while `add` suspended. Fixed via `NotificationCenterBackend` + session-revision/owner validation before removal, pre-add and post-add reconciliation (removing both pending and delivered alerts on mismatch), expired date filtering in `SystemReminders.eligible`, and revision-scoped `clearPending(...)` in `RootView`.
3. **`NotificationHub.swift` — Same-session source replacement:** Checked `sources[module] === source` when yielding into `AsyncStream`, but not when consuming after another module suspended `post(...)`. Now tracks `(module, ObjectIdentifier(source), notes)` and validates active identity before posting.
4. **Budget limitation (documented, not hidden):** `PendingAlertBudget` inspects a per-call snapshot of `pendingIdentifiers()`; concurrent schedulers cannot reserve slots atomically across modules, and sorting happens within each scheduler's eligible set rather than globally preempting existing alerts.

## Confirmed issues in Antigravity (`agy/notification-sweep`)
1. **`server/push/push.mjs:460` & `server/push/push.test.mjs` — False positive `persistentNameKey`:** Used `Boolean(this.store?.nameKey)`, which is always `true` because `PushStore` generates an ephemeral key (`randomBytes(32)`) when `nameKey` is omitted. Fixed to report `Boolean(this.store?.lastingNames)` and test both unkeyed (`false`) and keyed (`true`) `/push/health` responses with `pushGate` set alongside `refuseUnstamped: true`.
2. **`HealthReminders.swift` — Default `owner: String? = nil` fallback:** Rejected in favor of Codex's mandatory owner binding (`HealthModel.reminderOwner` + `hub.owner` + `NotificationsSetup.disconnect`).
3. **Skipped `NotificationHub` fixes:** Omitted session revision cancellation, owner-scoped SHA-256 `seenID`, post-suspension abort, and shared `PendingAlertBudget`.

## Cross-review points adjudicated
- **Rejected:** Antigravity's per-module `maxPending = 6` hard cap. Kept `PendingAlertBudget` using remaining unallocated iOS pending capacity (`max(0, 64 - otherPendingCount)`) per scheduler.
- **Accepted:** Codex's `lastingNames` catch + P1 removal/in-flight-add races + expired Calendar filter + same-session source check; Antigravity's `SystemAIReminders` sorting & post-await owner/preference catches.
