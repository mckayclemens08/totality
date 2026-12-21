# Final Review — Step 4: Speed and Code Quality

- **Branches compared:** `claude/speed` (`e7ac4cf1`) vs `agy/speed` (`20429245`), against `main` (`a027fd59` rebased onto `d9943209`)
- **Final branch:** `claude/final-speed`

## Confirmed issues in `claude/speed`

1. **`Sources/TotalityPhotos/Views/PhotosModel.swift:48-65` (Nit):** `summaries(_:)` indexes `.album(id)` for every `item.details.albumIDs` without checking `model.albums`. Safe for `AlbumsScreen` (which only queries `model.albums`) and kept decoupled so `cachedSummaries` depends solely on `items`.
2. **`Sources/TotalityReader/Vault/ReaderVault.swift:417-422` (Nit):** `try? adoptCollections(in: listing)` suppresses migration errors while returning `list()`. Safe read-only fallback; existing items remain accessible.

## Confirmed issues in `agy/speed`

1. **`Sources/TotalityMusic/Player/MusicAudioPlayer.swift:272-278,418,429-448` (Important — retained artwork cache on teardown/stop):** `stopPlayback(clearTrack: true)` cleared `currentTrack` and `artworkData`, causing `publishNowPlaying()` to exit early before clearing `cachedArtworkData` and `cachedNowPlayingArtwork`. Fixed by calling `clearArtworkCache()` in both `stopPlayback(clearTrack: true)` and `nowPlayingArtwork(for: nil)` and tested in `MusicCoverTests`.
2. **`Sources/TotalityMessages/Views/OnceViews.swift:485-506,663-676` (Important — post-cancel video observer & temp file):** Dismissing `OnceFullscreenViewer` while `await model.openOnce(message)` was suspended allowed the resumed task to attach an observer and start playback after `cleanup()` had run. Fixed by checking `Task.isCancelled` after `openOnce`, calling `model.finishOnceViewing(...)` to delete any temporary video file, and unifying `addLoopObserver(for:)`.
3. **`docs/checks/optimization-agy.md:15-31` (Important — renumbered IDs & omitted backlog items):** Used custom `O1–O9` numbering instead of `docs/checks/optimization.md` IDs and omitted dispositions for O3, A5, A9–A12, A17, and O3/Photos counts. Replaced with Codex's ID-aligned `docs/checks/optimization-findings.md` reconciled with `OnceViews`, `MusicAudioPlayer`, and `PostTags`.
4. **`docs/checks/run-2026-12-20-agy-log.md:30` (Nit):** Swapped Messages (232) and Social (167) test counts in its log summary.

## Cross-review items rejected

- **`review-codex-by-agy.md` #2 (`MusicHomeView.swift:1056` / `NowPlayingSheet.swift:149`):** Rejected removing `miniArtwork = nil` / `cover = nil` before async decode; clearing on track change avoids displaying the previous track's artwork alongside the new track's title while the new thumbnail decodes.

## Decision

**`claude/speed` base + hardened versions of all three `agy/speed` fixes:**
- Take **`claude/speed`**: Photos one-pass `AlbumSummary` (`O3`), single `ReaderVault.libraryForDisplay()` listing (`A5`), off-main EventKit lookup with cancellation/close/visibility guards (`A6`), bounded off-main `MusicCoverDecoder` + `NSCache` cost limits (`A8`/`A9`), `WritingPage.bundledResources` preload (`A10`), lazy `KeyStore.loadOrCreate` scan (`A16`), regression suites, and full `optimization.md` ID accounting.
- Integrate **`agy/speed`**: `OnceViews` `AVPlayer` loop observer cleanup + cancellation temp-video teardown (`A21`), `MusicAudioPlayer` cached `MPMediaItemArtwork` + stop/nil cache clearing (`A8`/`A9`), and static `PostTags` regex constants (`A20`/hot path).
- **Still open / not measured:** physical iPhone TestFlight Release signposts (`launch -> home.ready`, `module.load`), Instruments *Hitches*/*Allocations*/*Time Profiler*, Oracle `docker stats`, website Lighthouse timing, and full EventKit visible-window offload.
