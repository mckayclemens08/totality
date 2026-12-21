# Security · December 19

## 1. Operator trust

**Necessary · High.** groups-invite-links-design.md:55–69 explicitly limits the trust claim. Supabase authentication alone cannot prove independent identity for ordinary invitations, promotion or acceptance. Link signatures cannot replace independent enrollment. Owner decision required on the trusted enrollment and recovery channel before changing clients, device identity pins and guard enforcement together. Preserve revocation and fail closed on stale or incomplete authority history. No operator-resistant claim or production change.

## Mail

- **Necessary · High · S6.** MailAccountModel.swift:52–64 retires the prior model, but MailComposer.swift:387–436 waits through Undo and MailModel.swift:743 hands the draft to its store without checking retirement. Invalidate pending approvals synchronously before sign-out and on account departure. Bind each approval to the exact draft and mailbox generation, including after saving.
- **Necessary · Medium · S5.** MailModel.swift:717 and MailVault.swift:720 turn an emptied saved draft into a synced deletion. Save the empty edit under the same identifier. A never-saved blank draft needs no write. Only explicit discard or successful delivery removes a stored draft.

## Protocol coverage

- **Necessary · High · S8–9.** MailKey.swift:92–104, server/mail/mail.mjs:94–141, BrowserPairing.swift:78–104 and web/site/src/pairing/protocol.ts:85–94 use classical key agreement. Add paired tests for rejecting unknown pairing envelope versions without fallback. MailKeyTests.swift:56 already checks version rejection. These tests do not add post-quantum protection. A coordinated migration still needs compatible mobile, mail service and browser implementations, independent interop vectors, old-mail recovery and a rollout decision for older clients. No bespoke crypto or production format change.
- **Unnecessary: disregard · S10.** DeviceKey.swift:10–27 signs only. No device key agreement to replace.
- **Necessary · S11.** Phone TLS negotiation needs a device trace. A server-side handshake alone would not establish what the iPhone negotiated. No traffic capture performed.

## Evidence by area

| Area | Evidence | Remaining decision or check |
|---|---|---|
| Supabase | **Necessary** Q1–3,5. scripts/check-schema-invariants.sql:8–44 checks RLS, policy presence and three named public exceptions. Same main schema passed 276 offline tests in step 3. | Policy presence alone cannot establish every mutation rule. No live schema or dashboard tested. |
| Oracle and push | **Necessary** Q4,8. server/compose.yml:15–16 binds the declared Matrix port to loopback. Health checks at 52,95,150,178,210,241,285 are local. 231 mail fixture tests passed and step 5 covered 37 push cases. | Local health does not notify the owner. S4 needs an alert destination. S24 needs owner confirmation of stamped traffic. No live host or flood test. |
| Cloudflare | **Necessary** Q4. S1 and S17 remain account settings under security.md. | Owner must enable CAPTCHA and the rate limit. No account changes, production invites or Pages release. |
| iPhone | **Necessary** Q3,5,7. AccountService.swift:36–41 and AccountModel.swift:179 cover basic sign-in and sign-out. Mail changes below close the documented Undo gap. A16 key-ring change already merged in Step 4. | S3 optional versus required and lost-factor recovery need decisions. S20 approved visually but the referenced combined security mockup was inaccessible, and session revocation across web and device remains unverified. S19 deletion prohibited this run. No real credential or sign-out tests. |
| Website | **Necessary** Q1,3,6. web/site/public/_headers:2 restricts default sources. Protocol tests use shared pairing vectors. | Browser cache clearing, real device pairing and signed-in command-bar isolation still need disposable accounts. |
| Groups | **Necessary** Q1–3. MatrixTaskRooms.swift:389–443 and the December 16 shared-reader review describe separate history and event reads. | Device-signed authority transitions, historical power levels and SDK decryption evidence remain unresolved. No server trust claim. |
| Repository | **Necessary** Q5. Gitleaks 8.24.3 git --log-opts=--all reported 1,020 commits scanned, 25 generic matches. Swift log pattern check found zero matches across 769 files. | This is a pattern check only. No dependency submissions to advisory services, live testing or independent second review. |

**Unnecessary: disregard** treating all 25 scanner matches as confirmed exposures. Thirteen matched generated editor code, six Gmail test fixtures, three Swift type declarations, two web/vector fixtures and one public client key in App/Backend.xcconfig. No values reproduced. No history or generated assets edited.

**Necessary · High** S6 review. `MailModel.retire()` invalidates `sendGeneration` and calls `store.retireSynchronously()` so `ServerMailStore` and `OutsideSender` abort suspended preparation or authentication (`MailStoreError.noAccount`) before publishing, outside sending, recipient delivery, Gmail token submission, or SMTP `MAIL FROM` (`ContentSetup.makeStore` also binds `MailServerClient` HTTP requests atomically to `AccountService.accessToken(forAccount:)`). Once at least one recipient has already received a delivery, local Sent copy recording and remaining-draft pruning still finish so retries cannot duplicate delivery. Account nil constructs `UnavailableMailStore` (`ContentSetup.swift:549`). An already-transmitted HTTP provider request cannot be recalled; no live provider calls were exercised. S5 retains the sealed vault write path and suppresses never-stored blank drafts while preserving stored drafts emptied during editing.

## Not checked

No live attack scenarios, privileged accounts, monitoring sends, resets, deletion, production database or TLS checks. No exhaustive endpoint, Edge function, dependency, log, Health, Bluesky, AI, keychain or browser review. No claim that all eight questions are closed. The paid assessment remains out of scope.

Focused Step 6 verification on `claude/final-security` ran `TotalityMailTests`, `BrowserPairingTests`, `server/mail/mail.test.mjs`, `web/site/test/pairing.test.mjs`, and the Release iOS simulator build (results recorded in PR description). Live attack scenarios, production schema pushes, Cloudflare dashboard changes, TLS device capture, and paid assessments remain excluded per run rules.
