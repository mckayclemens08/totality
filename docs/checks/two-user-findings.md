# Account isolation · Step 3 arbitration

Scope and pass criteria follow `docs/two-user-test-plan.md` §§1–9. Layer A uses PostgreSQL/PGlite (`backend-tests/`, CI job `backend/two-user-tests`), Layer B uses test doubles and independent keys (`Tests/Totality*Tests/*TwoUserTests.swift`), and Layer C requires two people on separate physical iPhones with owner-prepared accounts. A pass in one layer cannot substitute for another.

## Layer B coverage

- Added/updated discoverable `<Module>TwoUserTests.swift` suites across all 12 rows in `docs/two-user-test-plan.md` §1 (`AITests`, `AccountTests`, `CalendarTests`, `ClockTests`, `MailTests`, `MessagesTests`, `MusicTests`, `NewsTests`, `PhotosTests`, `ReaderTests`, `TasksTests`, `WebTests`), naming `CryptoError.authenticationFailed` / `CryptoKitError.authenticationFailure` on foreign keys and forged ID swaps across all multi-record `SealedObject` vaults.
- Honest per-module Layer B boundaries are documented in each file header:
  - Covered directly or via existing suites: Tasks (`SharingTwoUserTests`), Reader (`SharedDocTwoUserTests`, `SharedDocCopyTwoUserTests`), Groups (`TwoUserTests.swift`), Social (`SocialTwoUserTests.swift`), Messages Once/draft/disconnect (`MessagesTwoUserTests`, `MessagesOnceTwoUserTests`), Photos ciphertext AAD/album isolation (`PhotosTwoUserTests`), Account `AccountModel.signOut()` + `SessionStorage` + `DeviceKey` (`AccountTwoUserTests`), Mail iCloud/Gmail credentials + drafts (`MailTwoUserTests`).
  - Waiting on Layer C / separate UI sharing checks: Calendar recipient chat cards vs outsider placeholders, Music shared track cards, Photos username-share resolution, Messages Matrix room-key isolation & push-word UserDefaults cleanup, Account keychain clearing, Mail invite/block flows.
- Preserved `ReadableText.mime(forFilename:)` `.png`/`.jpg`/`.jpeg` fallback when `UTType` lookup is unavailable.
- Fixed data race (`NSLock` over `settings`, `rows`, `follows`, `now`) in `RankedHikingTests.Server` (`RankedTwoUserTests`).

## Scripted two-simulator harness (`scripts/two-user.sh` & `scripts/two-user.yaml`)

- Validates distinct hexadecimal simulator UUIDs (case-insensitive duplicate rejection), checks Maestro and installed `app.totality.ios` containers, sets `clearState: false` and `MAESTRO_CLI_NO_ANALYTICS=1`, and never creates accounts, handles credentials, or resets state.
- Run `bash scripts/test-two-user.sh` for offline role and invalid-ID stub verification.
- **Coverage boundary:** this harness prepares and checks simulator UI only (not physical-iPhone Layer C), and `scripts/two-user.yaml` covers **only the initial Tasks viewport** (`Trail check ${OWN}` vs `Shared camp supplies` vs absence of `Trail check ${FOREIGN}`), without scrolling or driving §§4–7 across other modules.

## Blocked / not covered

- **Live Layer C (blocked on owner):** requires owner-created throwaway User 1 / User 2 accounts on `usetotality.com`, manual sign-in on two devices, and Maestro installed locally.
- **Simulators cannot cover (never reported as passed):** real APNs push delivery on a locked iPhone, CallKit lock-screen ringing, real microphone/speaker call audio, and hardware Secure Enclave / Face ID biometric prompts.
- **Local PGlite Layer A:** local `backend-tests/node_modules` symlink is self-referential without offline `@electric-sql/pglite`; server Layer A coverage includes `backend-tests/two-user.test.js`, `group-invites.test.js`, `hike-boards.test.js`, and `mail.test.js` and runs in GitHub CI (`backend/two-user-tests`).
