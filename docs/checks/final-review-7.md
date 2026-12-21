# Final review: step 7 (Reader redesign)

**Decision:** Take Codex's `claude/reader-refresh` as the base and pull in Antigravity's caption removals (`no-mockup-captions.md`) plus layout and player polish fixes.

## Confirmed issues in Antigravity (`agy/reader-refresh`)
1. **Incomplete scope:** Only added the `.shared` filter pill, removed the `DriveLinksSection` from `All`, deleted the folder grid switcher, and trimmed empty-state subtitles on `ReaderLibrary` / `ReaderFolderView`.
2. **Deferred core requirements:** Left `ReaderRecent`, separate `ListenBar` / `ReaderMiniPlayer` strips, Listen in the reading `More` menu rather than the bottom bar opening a shared player sheet, stock `confirmationDialog` for Add, flat Search results without type grouping, and folder view separate from Library's shelf row.

## Confirmed issues in Codex (`claude/reader-refresh`)
1. **Double `.safeAreaInset(edge: .bottom)` on EPUB books (`ReaderItemView.swift:64` & `BookPages.swift:505`):** Wrapped `BookPagesReader`'s existing `pageBar` bottom inset in a second bottom inset for `HeaderButton("Listen")`. Fixed by embedding the `Listen` play button directly inside `BookPagesReader.pageBar` alongside page controls and limiting `ReaderItemView`'s bottom inset to PDFs, plain files, and read-along notes.
2. **Explanatory empty-state captions (`ReaderFolderView.swift:401,438` & `SharedDocViews.swift:98`):** Kept `"Write a doc, or import a PDF, EPUB, or Word file."`, `"Search looks through names and the text of your docs and files."`, and `"Long press a doc and choose Share..."` subtitles in violation of `no-mockup-captions`. Replaced with clean empty titles/required encryption disclosures only (making `ReaderMessage.detail` optional).
3. **Unavailable `.shared` filter layout (`ReaderFolderView.swift:362`):** Rendered a `List`-styled `filterEmpty(...)` text row outside a `List`. Switched to `ReaderMessage`.
4. **Sheet header spacing (`ReaderHomeView.swift` player `ModuleHeader`):** `Listen` sheet `ModuleHeader` lacked horizontal/top padding matching Library and Add sheets. Added standard `Space.s4` horizontal / `Space.s2` top padding.
5. **Journal Listen playback, bottom bars, folder shelf ordering, and active-reading tracking (`JournalView.swift`, `ReadAlongView.swift`, `ReaderHomeView.swift`, `ReaderItemView.swift`, `ReaderShelf.swift`, `ReaderFolderView.swift`, `ReaderModel.swift`):**
   - `JournalView` moves earlier-day `Listen` from the date-heading speaker icon into a single bottom `HeaderButton("Listen")` opening the shared player (`openListenPlayer(for:)`), removes explanatory/tutorial hints from `JournalSearchResults` and `JournalDayPage`, tracks `visibleDayEntryID` across calendar day switches/Today via token-scoped `ReaderModel.beginReading` / `endReading` + `ReaderRoute.readingItemID`, and updates `ReaderModel.requestedJournalDay` when tapping a Journal track title while `JournalView` is already on top of `path`.
   - `ReaderHomeView` player title compares against `model.visibleReadingID(routeReadingID: path.last?.readingItemID)` so Drive and Journal routes currently on screen do not re-push navigation.
   - `ReaderItemView`, `PDFReader`, `FileReader`, `WritingNoteView.NoteEditor`, and `ReadAlongView` each expose at most one `.safeAreaInset(edge: .bottom)` combining read-along controls (`BackToReading` / PDF text status) and the `Listen` play button.
   - Added `ReaderModel.localRecentlyOpenedShelf(in:)` in `ReaderShelf.swift` used by both root Library (`nil`) and folders (`folder`), sorting strictly by actual `openingDate(of:)` with deterministic UUID tie-breaking so neither Drive recents nor editing an older item evicts recently opened local shelf entries.

## Owner decisions verified
- `Drive` is a filter pill in `ReaderFilter.libraryPills` (`All / Books / Docs / Articles / Shared / Drive`), not duplicated inside `All`.
- Folders have no list/grid switch and share the horizontal 1-row shelf + `.glassGroupRow` glass list layout.
- While reading (local docs, EPUBs, PDFs, Drive files, Journal entries), Listen opens the shared player sheet (`model.showsListenPlayer`) and preserves timer state (`model.playerTimer`) without leaving a duplicate floating strip on that screen.
- `ReaderHomeTile.swift` is untouched (`git diff main -- Sources/TotalityReader/Views/ReaderHomeTile.swift` empty).
