# Final Review — Step 4: Speed and Code Quality

- **Branches compared:** `claude/speed` (`e7ac4cf1`) vs `agy/speed` (`20429245`), against `main` (`a027fd59` rebased onto `d9943209`)
- **Final branch:** `claude/final-speed`

## Confirmed issues in `claude/speed`

1. **`Sources/TotalityPhotos/Views/PhotosModel.swift:48-65` (Nit):** `summaries(_:)` indexes `.album(id)` for every `item.details.albumIDs` without checking `model.albums`. Safe for `AlbumsScreen` (which only queries `model.albums`) and kept decoupled so `cachedSummaries` depends solely on `items`.
2. **`Sources/TotalityReader/Vault/ReaderVault.swift:417-422` (Nit):** `try? adoptCollections(in: listing)` suppresses migration errors while still calling `list()`. Note that `adoptCollections` can persist migrated folders before a later error is suppressed.
3. **`Sources/TotalityCore/Crypto/ContentKeyRing.swift:223-225` (Blocker — pre-existing gap affecting A16 fail-closed review):** `hasSealedContent()` called `identify(_:)` without `identifyChunked(_:)`, allowing a missing root key with only chunked encrypted files remaining (Reader `.pieces`, Photos `.video`, Music audio blobs) to generate a replacement key. Fixed by checking `identify($0) != nil || identifyChunked($0) != nil` and adding a regression test in `ContentKeyRingTests`.
4. **`Sources/TotalityCalendar/Views/CalendarModel.swift:759` (Important — in-flight cancellation/close gap):** `inviteDuplicate()` continued querying device and Google calendars even when `connectionEntries(on:)` returned empty due to cancellation or `connectionsClosed`. Fixed by rechecking `Task.checkCancellation()` and `!connectionsClosed` immediately after `connectionEntries(on:)`.
5. **`Sources/TotalityNews/NewsStoryArtwork.swift:9,25,30,58` (Nit — resolution cache collision):** Image cache keyed by `NSURL` only, letting a `320`-pixel thumbnail satisfy a `1000`-pixel featured request. Keyed by `(url, maxPixel)`.

## Confirmed issues in `agy/speed`

1. **`Sources/TotalityMusic/Player/MusicAudioPlayer.swift:272-278,418,429-448` (Important — retained artwork cache on teardown/stop):** `stopPlayback(clearTrack: true)` cleared `currentTrack` and `artworkData`, causing `publishNowPlaying()` to exit early before clearing `cachedArtworkData` and `cachedNowPlayingArtwork`. Fixed by calling `clearArtworkCache()` in both `stopPlayback(clearTrack: true)` and `nowPlayingArtwork(for: nil)` and tested in `MusicCoverTests`.
2. **`Sources/TotalityMusic/Model/MusicModel.swift:468,482` (Important — post-close playback initiation):** Upload and OpenSubsonic playback checked `Task.isCancelled` after awaiting artwork without checking `closed`. Fixed by guarding `!closed && !Task.isCancelled`.
3. **`Sources/TotalityMessages/Views/OnceViews.swift:485-506,663-676,1238` (Important — post-dismissal observer/playback):** Dismissing `OnceFullscreenViewer` while `await model.openOnce(message)` was suspended could resume before task cancellation (`dismissed == true`), attach a fresh observer with an async `Task` hop, and leak temp video files. Fixed by checking `Task.isCancelled || dismissed` after `openOnce`, calling `model.finishOnceViewing(...)`, and switching `addLoopObserver(for:)` to synchronous `MainActor.assumeIsolated`.
4. **`docs/checks/optimization-agy.md:15-31` (Important — renumbered IDs & omitted backlog items):** Used custom `O1–O9` numbering instead of `docs/checks/optimization.md` IDs and omitted dispositions for O3, A5, A9–A12, A17, and O3/Photos counts. Replaced with Codex's ID-aligned `docs/checks/optimization-findings.md` reconciled with `OnceViews`, `MusicAudioPlayer`, `NewsStoryArtwork`, `PostTags`, and `ContentKeyRing`.
5. **`docs/checks/run-2026-12-20-agy-log.md:30` (Nit):** Swapped Messages (232) and Social (167) test counts in its log summary.

## Cross-review items rejected

- **`review-codex-by-agy.md` #2 (`MusicHomeView.swift:1056` / `NowPlayingSheet.swift:149`):** Rejected removing `miniArtwork = nil` / `cover = nil` before async decode; clearing on track change avoids displaying the previous track's artwork alongside the new track's title while the new thumbnail decodes.

## Decision

**`claude/speed` base + hardened versions of all `agy/speed` fixes + Codex second-check fixes (`ContentKeyRing`, `CalendarModel`, `MusicModel`, `OnceViews`, `NewsStoryArtwork`, `AlbumSummaryTests`).**
- **Still open / not measured:** physical iPhone TestFlight Release signposts (`launch -> home.ready`, `module.load`), Instruments *Hitches*/*Allocations*/*Time Profiler*, Oracle `docker stats`, website Lighthouse timing, and full EventKit visible-window offload.
