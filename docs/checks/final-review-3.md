# Final Review — Step 3: Two-User Test

- **Branches compared:** `claude/two-user` (`00d53066`) vs `agy/two-user` (`9c953531`), against `main` (`a027fd59` rebased onto `2524a47c`)
- **Final branch:** `claude/final-two-user`

## Confirmed issues in `claude/two-user`

1. **`Tests/Totality*Tests/*TwoUserTests.swift` (Important — incomplete §2 coverage):** All 12 new `<Module>TwoUserTests.swift` files tested only 1 case (wrong key or same-phone switch) and used a generic two-line comment instead of testing forged `SealedObject` swaps (`§2.2`), cross-referencing existing suites (`SharingTwoUserTests`, `SharedDocTwoUserTests`, `MessagesOnceTwoUserTests`), or noting unbuilt/Layer-C gaps honestly per `docs/two-user-test-plan.md:47-55`. Expanded all 12 files cleanly.
2. **`scripts/two-user.yaml:1-11` (Important — limited scope disclosure):** Drives only the initial Tasks viewport (seeded `Aspen` vs `Juniper`), without scrolling or other modules. Explicitly documented in `docs/checks/two-user-findings.md` and PR notes.
3. **`Sources/TotalityReader/Vault/ReadableText.swift:82-88` (Nit — bundled Reader MIME fallback):** Fallback classification for `.png`/`.jpg`/`.jpeg` when `UTType` lookup fails was bundled on a test branch. Kept and covered by `ReaderAccountSwitchTwoUserTests.importedFigureTypes()`.

## Confirmed issues in `agy/two-user`

1. **`scripts/two-user-sim.sh:19-47` (Blocker — broken two-simulator runner):** `check` succeeded with 1 simulator and unset roles, `boot` suppressed errors (`2>/dev/null || true`), and `unit` only wrapped macOS `xcodebuild test` with zero Maestro/UI driving. Replaced with Codex's `scripts/two-user.sh`, `scripts/two-user.yaml`, and `scripts/test-two-user.sh`.
2. **`Tests/TotalityAccountTests/AccountTwoUserTests.swift:9-20`, `Tests/TotalityMessagesTests/MessagesTwoUserTests.swift:10-36`, `Tests/TotalityMailTests/MailTwoUserTests.swift:31-39` (Important — shallow teardown/lifecycle checks):** Account wrote a dummy `"marigold-token"` rather than `AccountModel.signOut()` + `SessionStorage`, Messages only counted `ChatModel.onClosing` without testing `MessagesModel.disconnect()` + `ComposerStore` wipe, and Mail missed outside-account credential isolation (`MailVault.signIn` for iCloud and Gmail). Replaced with combined lifecycle + isolation tests.
3. **`docs/checks/two-user-agy.md:17-23,30` (Important — incomplete mapping & T15 dismissal):** Dismissed Layer A server checks without noting `backend-tests/group-invites.test.js` / `hike-boards.test.js`, and did not map `SharingTwoUserTests` / `SharedDocTwoUserTests`. Resolved in `docs/checks/two-user-findings.md` and test headers.

## Additional fixes applied from Codex review of `claude/final-two-user`

1. Tightened forged `SealedObject` swap assertions from `(any Error).self` to `CryptoError.authenticationFailed` across all 7 swap suites (`Calendar`, `Clock`, `Mail`, `Music`, `Reader`, `Tasks`, `Web`), plus explicit `CryptoKitError.authenticationFailure` in `MessagesTwoUserTests`.
2. Exercised real `AccountModel.signOut()` (`FakeAccountService` + `AccountMarks`) in `AccountTwoUserTests`, Gmail OAuth + iCloud credential isolation in `MailTwoUserTests`, `.money == nil` exclusion in `AITwoUserTests`, and `.jpeg` check in `ReaderTwoUserTests`.
3. Synchronized `_now` inside `NSLock` in `Tests/TotalityHikingTests/RankedHikingTests.swift` so all mutable state on `Server` is protected across `async` calls.
4. Scoped all Layer B headers and `docs/checks/two-user-findings.md` strictly to what each suite actually proves (separating simulator readiness from physical-iPhone Layer C, and listing hex UUID validation accurately).

## Decision

**Combination (`claude/two-user` + `agy/two-user`):**
- Take **`claude/two-user`** for `scripts/two-user.sh` + `two-user.yaml` + `test-two-user.sh`, `ReadableText.swift` fallback, `SessionStorage` teardown (`Account`), `MessagesModel.disconnect()` + `ComposerStore` isolation (`Messages`), `MailVault` outside-account secret isolation (`Mail`), `PhotoLibrary` album isolation (`Photos`), and strict `CryptoError.authenticationFailed` checks.
- Merge **`agy/two-user`**'s forged `SealedObject` swap tests (`Calendar`, `Clock`, `Mail`, `Music`, `Reader`, `Tasks`, `Web`), `ContentCipher` AAD/metadata checks (`Photos`), `DeviceKey` isolation (`Account`), `ChatModel.close()` idempotency (`Messages`), and `AIPlan.isValid` outward-step gating (`AI`), plus full `RankedHikingTests.Server` synchronization and honest §2 documentation.
