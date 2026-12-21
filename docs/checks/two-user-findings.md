# Account isolation · Step 3 arbitration

Scope and pass criteria follow `docs/two-user-test-plan.md` §§1–9. Layer A uses PostgreSQL/PGlite (`backend-tests/`, CI job `backend/two-user-tests`), Layer B uses test doubles and independent keys (`Tests/Totality*Tests/*TwoUserTests.swift`), and Layer C requires owner-prepared accounts on two devices. A pass in one layer cannot substitute for another.

## Layer B coverage

- Added/updated discoverable `<Module>TwoUserTests.swift` suites across all 12 rows in `docs/two-user-test-plan.md` §1 (`AITests`, `AccountTests`, `CalendarTests`, `ClockTests`, `MailTests`, `MessagesTests`, `MusicTests`, `NewsTests`, `PhotosTests`, `ReaderTests`, `TasksTests`, `WebTests`).
- Each file explicitly covers or cross-references all five §2 cases (cross-key `CryptoError.authenticationFailed`, forged `SealedObject` ID swap rejection, same-phone account switch / model disconnect cleanup, sharing audience/Viewer vs Editor roles, and block/removal).
- Preserved `ReadableText.mime(forFilename:)` `.png`/`.jpg`/`.jpeg` fallback when `UTType` lookup is unavailable.
- Fixed data race (`NSLock`) in `RankedHikingTests.Server` (`RankedTwoUserTests`).

## Scripted two-simulator harness (`scripts/two-user.sh` & `scripts/two-user.yaml`)

- Validates distinct uppercase simulator UUIDs, refuses missing Maestro or missing `app.totality.ios` containers, sets `clearState: false` and `MAESTRO_CLI_NO_ANALYTICS=1`, and never creates accounts, handles credentials, or resets state.
- Run `bash scripts/test-two-user.sh` for offline role and invalid-ID stub verification.
- **Coverage boundary:** `scripts/two-user.yaml` checks **only the initial Tasks viewport** (`Trail check ${OWN}` vs `Shared camp supplies` vs absence of `Trail check ${FOREIGN}`), without scrolling, switching accounts mid-run, or driving §§4–7 across other modules.

## Blocked / not covered

- **Live Layer C (blocked on owner):** requires owner-created throwaway User 1 / User 2 accounts on `usetotality.com`, manual sign-in on two simulators, and Maestro installed locally.
- **Simulators cannot cover (never reported as passed):** real APNs push delivery on a locked iPhone, CallKit lock-screen ringing, real microphone/speaker call audio, and hardware Secure Enclave / Face ID biometric prompts.
- **Local PGlite Layer A:** local `backend-tests/node_modules` symlink is self-referential without offline `@electric-sql/pglite`; Layer A is verified via GitHub CI job `backend/two-user-tests` (`backend-tests/`).
