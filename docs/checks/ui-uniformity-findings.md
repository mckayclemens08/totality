# UI and uniformity sweep (Check 4)

Automated capability and website parity arbitration (`docs/checks/final-review-8.md`), verifying what can be unified and enforced cleanly without changing approved screen visuals.

## Implemented in this step

| ID | Finding | Decision | Outcome |
|---|---|---|---|
| F8 | `DatePicker` calls spread across 7+ modules; `GroupEventEditor` duplicated Calendar duration math (`DatePicker`, inline start-shift). | **Necessary** Unified behind `Sources/TotalityUI/DateTimeField.swift` (`DateTimeField`, `EventTimeFields`) across Calendar, Clock, Contacts, Groups, Hiking, Reader, Tasks, and TotalityUI (`NotificationsSettingsView`, `RemindMeViews`, `SetAlarm`), preserving ranges, labels, Clock wheel style, and non-inverting duration shifts. | Built & tested |
| F9 | `ReaderHomeView` used a custom `250 ms` `searchPause` instead of `Motion.typingPause`. | **Necessary** Switched `ReaderHomeView` to `Motion.typingPause` (`Sources/TotalityReader/Views/ReaderHomeView.swift`). | Built |
| F15 | `UIPasteboard`/`NSPasteboard` calls duplicated across Account, Groups, Messages, Music, Reader, Tasks, UI, and Web; Mac `PublishPageViews`/`PublicFormViews` skipped `NSPasteboard` and callers lacked return-value checks or a shared concealed recovery-key provider. | **Necessary** Consolidated behind `Sources/TotalityUI/Clipboard.swift` (`Clipboard` returning `@discardableResult Bool` + `pasteText()`, and `RecoveryKeyClipboard` extracting `BackupView`'s 120 s expiry + macOS `ConcealedType` marker with fail-closed cleanup and `Bool` propagation) plus `web/site/src/clipboard.ts` (`copyText` returning `Promise<boolean>` with error status in `web/site/src/messages/view.ts`). | Built & tested |
| F21 | Toggle bindings (`ContactEditor`, `NewTaskSheet`) used `.animation()` directly; website button press tokens and reduced-motion rules did not match `Motion` tokens. | **Necessary** Replaced toggle animations with `withMotion(Motion.snappy)` `Binding`s; added `--press-scale`/`--press-opacity` CSS tokens (`web/site/src/tokens.css`, tested against `Tokens.swift` by `tokens.test.mjs`) and reduced-motion fade/transition guards (`web/site/src/styles.css`). | Built & tested |
| Website copy | Website Library empty state kept explanatory subtitle removed from the iPhone app (`"Nothing here yet. Start a doc with New doc, or add files on your iPhone."`). | **Necessary** Matched the app (`"Nothing here yet."` in `web/site/src/reader/view.ts`). | Built & tested |
| Boundary tests | Needed automated guard against capability side doors, raw animations, system font usage, and growth of open capabilities (F11/F17/F18). | **Necessary** Added `Tests/TotalityUITests/CapabilityBoundaryTests.swift`. | Built & tested |

## Deferred / blocked on owner

- **F1–F7, F10–F14, F16–F20 & F22–F23 cross-module UI/policy decisions:** Mockups or owner scope choices are still required before merging viewers/players (F3–F4), camera capture (F2), unified share/import/export sheets (F5–F7), replacing system `DatePicker` grey fills vs GroupEventEditor chrome (F8), global delete/undo surface (F14), remote image caching policy (`AsyncImage` vs `DownsampledImage`, F17), editor unifications (F18), website glass shadow migration, and expanding Ask Totality reach (F20).
- **Seeded 8-combination simulator & browser visual pass:** Requires a seeded test account (never create throwaway accounts or type passwords in unattended runs) across Light/Dark × SE/Pro Max × default/AX5 Dynamic Type × Reduce Motion.

## Disregarded (unnecessary)

- **Changing approved app screens to match website chrome:** App stays source of truth (`website-follows-app`).
- **Sending remote searches on local typing cadence (`Motion.typingPause` for remote backends):** Keeps remote debouncing cautious.
- **Pure black/white camera scanner masks (`BarcodeScanner.swift`, `StoryViews.swift` scrims):** Intentionally fixed for camera legibility across themes.
- **Blanket numeric spacing/corner replacement outside layout tokens:** Risk resizing charts, media frames, and custom geometry without visual inspection.
