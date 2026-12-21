# Final review: step 6 (security)

**Decision:** Take Codex's `claude/security-sweep` as the base and fix all confirmed review findings without weakening `MailSendTests` or misstating schema/PQ status.

## Confirmed issues in Antigravity (`agy/security-sweep`)
1. **Blocker — `Sources/TotalityMail/Model/MailComposer.swift:424-445`:** Bound `pendingSendAddress` to `model.mailbox.address` and compared it to `model.mailbox.address` after the Undo delay. On a real account switch, `MailAccountModel.startOver()` replaces `accounts.current` with a new `MailModel` and leaves the retired composer's `model.mailbox.address` unchanged, so the guard never fired (its unit test only passed by mutating a single store's mailbox and calling `model.load()`).
2. **False statement — `docs/checks/security-agy.md:161`:** Claimed zero `TO anon` grants in migrations, contradicting the three public-access exceptions allowed in `scripts/check-schema-invariants.sql:41-44` (`public_page(text)`, `public_form(text)`, `public_form_submit(text,jsonb,text)`).
3. **Missing PQ envelope fallback tests (S8/S9):** Omitted `BrowserPairingTests` and `web/site/test/pairing.test.mjs` version-2 envelope rejection tests.
4. **`Tests/TotalityMailTests/MailSendTests.swift:859` & `Sources/TotalityMail/Model/MailModel.swift:717`:** Removed empty-draft filtering completely, forcing never-saved blank `MailDraft()` instances to persist instead of preserving only already-stored drafts when emptied.

## Confirmed issues in Codex (`claude/security-sweep`)
1. **`App/Totality/RootView.swift:2239`:** Wrapped `account?.willSignOut` in `#if os(iOS)`, skipping `mail.current.cancelQueuedSends()` before sign-out outside iOS. Moved `willSignOut` outside `#if os(iOS)`, keeping only `PushSetup.shared.unregister()` gated on iOS.
2. **`Sources/TotalityMail/Model/MailComposer.swift:388-435`:** `pressSend()` checked `phase == .writing` across `await saveNow()` without an in-flight guard and compared `draft == approved` without checking uncommitted `typed` recipient text. Added `isPreparingSend` and `approvedTyped == typed` checks with regression tests (`doubleTapSendDuringDraftSaveStartsOnlyOneHold`).
3. **`Sources/TotalityMail/Model/ServerMailStore.swift`, `OutsideSending.swift` & `App/Totality/ContentSetup.swift:551`:** Bound `MailServerClient` tokens atomically to `AccountService.accessToken(forAccount:)`, added synchronous `MailStore.retireSynchronously()` + `SendGate` checks inside `ServerMailStore.send` and `OutsideSender.send` (after Google token retrieval / SMTP `signIn`, before submission), and preserved Sent copy recording + draft pruning whenever a retirement happens after partial delivery (`retiringDuringSuspendedPreparationStopsTransport`, `retiringDuringSMTPAuthStopsBeforeMailFrom`, `retiringAfterFirstDeliveryStillRecordsSentAndTrimsDraft`).
4. **`docs/checks/security-findings.md:25,32,38`:** Referenced unmerged `claude/speed` (already merged in Step 4) and overstated retired-composer transport recall; updated to match `claude/final-security`.

## Cross-review points adjudicated
- **Accepted:** Codex's `MailComposer` self-comparison blocker critique, schema exception note, and `BrowserPairing` v2 envelope coverage; Antigravity's catch on cross-platform `willSignOut` scoping and `pressSend()` re-entrancy.
- **No production changes:** Production Supabase schema deploys (including invite-links), Cloudflare Turnstile/rate limits (`S1`/`S17`), live Oracle SSH/TLS capture (`S11`), `PUSH_REFUSE_UNSTAMPED=1` (`S24`), and paid pentests (`S13`) remain owner-action items.
