# Speed · December 19

**Approved targets (B1, 2026-12-21):** 1 s cold launch and 0.5 s module open on the owner's iPhone. Website: Lighthouse performance score 90 or higher.

Use optimization.md's targets and device procedure. Static counts below measure work, not iPhone latency.

- **Necessary** O3. AlbumsScreen.swift:17–20,47 scans the library once per album plus three times and sorts trash just to count it. For 5,000 photos and 20 albums that's 115,000 predicates before sorting. Keep counts and first covers in one pass on demand, invalidate on mutation.
- **Necessary** A5. ReaderModel.swift:170–174 and ReaderVault.adoptCollections both call list on a normal open. Reuse the first listing when there are no legacy collections. Preserve a fresh read after any migration attempt.
- **Necessary** A9. MusicModel.swift:110,197–199 retains every loaded cover until close. NewsStoryArtwork.swift:9,53 assigns no eviction cost. Limit artwork memory and discard late results after close.
- **Necessary** A16. ContentKeyRing.swift:76 evaluates hasSealedContent before KeyStore.swift checks for an existing key. Skip enumeration on a hit. Retain pending move processing and fail closed on missing, locked, invalid or unreadable keys and failed storage scans.
- **Unnecessary: disregard** A21 for NaturalSpeechEngine.swift:520 and StorageModel.swift:148. They already release observers. Wait: `OnceViews.swift` (`OnceFullscreenViewer` and `OnceComposeSheet`) did leak `AVPlayerItemDidPlayToEndTime` observers and retain `AVPlayer`; fixed via stored weak-capture `addLoopObserver(for:)` with synchronous `MainActor.assumeIsolated` playback loop plus cancellation/`dismissed` check and temp-video cleanup after `openOnce`. No evidence to remove additional code just for file size (A20).
- **Necessary** A8/A9. `MusicAudioPlayer.swift` caches decoded `MPMediaItemArtwork` for identical `artworkData` across `publishNowPlaying()` calls and clears both `cachedArtworkData` and `cachedNowPlayingArtwork` on `stopPlayback(clearTrack: true)` and when `artworkData == nil`. `MusicModel.startPlayback` rechecks `!closed && !Task.isCancelled` after awaiting artwork. `NewsStoryImageCache` keys cached thumbnails by `(url, maxPixel)`. `PostTags` (`SocialPost.swift`) precompiles `#tag` regexes as static constants.
- **Necessary** A16 blocker follow-up. `ContentKeyRing.hasSealedContent()` checks both `identify(_:)` and `identifyChunked(_:)` so missing root keys with only chunked encrypted blobs remaining still fail closed. `CalendarModel.inviteDuplicate()` also rechecks cancellation/close immediately after `connectionEntries(on:)`.

- **Necessary** A10. WritingEditor.swift:81,460 reads the same bundled editor on every open and WebKit restart. Load immutable assets once off the main actor. Keep the live theme and document-specific content out of this cache.
- **Necessary** A6. CalendarModel.swift:657–660 blocks the main actor during linked event lookups. Move the day query to a worker and discard results on cancellation, disconnect or visibility changes.
- **Necessary** A8. NowPlayingSheet.swift:116 creates a full image in the view body, and MusicHomeView.swift:1055 decodes on the UI task. Use one bounded decoder off the main actor and ignore stale results so playback updates don't repeat image work.

## Review limits and remaining work

- **Necessary** A6 remainder. CalendarModel.swift:1067–1083 refreshes the visible window synchronously from navigation, visibility and provider changes. Moving those calls needs stale-window and permission-revocation coverage. No phone EventKit timing available.
- **Necessary** A7 and shared rooms. MatrixTaskRooms.swift:389–443 requests 40 pages of 200 and checks redactions, role changes and event senders. MatrixMessagesService.swift:499 and VoiceCalls.swift:81 still use timelines. Measure with seeded rooms and calls before retaining decrypted data or changing call delivery. No live Matrix session authorized.
- **Unnecessary: disregard** A8 StoryComposer. StoryViews.swift:770 onward has no direct image decode or sort matching this finding. MusicAudioPlayer.swift:325–346 updates transport on ticks without republishing the lock-screen image.
- **Unnecessary: disregard** A10 repeated exercise parsing. Exercise.swift:77 uses a static constant. First use, EPUB and export latency still need profiling.
- **Necessary** A11. AppRefresh.swift:20,40–59 refreshes eligible modules every 60 seconds. Longer intervals need an owner freshness target for each module to avoid delaying updates.
- **Unnecessary: disregard** A12 blanket replacement of byte loops. SealedStore.swift:384 and NewsStoryArtwork.swift:41 enforce download limits during transfer. No measurement justifies removing those bounds. No literal state.json write found in TotalityCore.
- **Necessary** A13–14. mail.mjs:141,151,685,848 copies message buffers. 20261201000001_articles.sql:89 filters 30 days. Server burst and EXPLAIN evidence require an approved representative environment. No plaintext spool or speculative index.
- **Unnecessary: disregard** A17 persistent inference context pending isolation evidence. LlamaRunner.swift:199–202 frees each context, avoiding reuse of private prompts across users. No measured phone benefit that justifies retaining it.
- **Unnecessary: disregard** A20 blanket removal of 17 forced casts/tries in Sources. Examples are fixed expressions (SocialPost.swift:266) and typed system layers (SealedMoviePlayer.swift:140). No user-data crash demonstrated by this count.

Security review of A16 confirmed incoming moves still finish before lookup (ContentKeyRing.swift:75). Invalid bytes and keychain errors propagate. A missing key with an unreadable or nonempty store cannot generate a replacement. The editor cache holds bundled bytes only. Calendar work rechecks closure and visibility. Music content stays in memory and late completions check cancellation.

## Not checked

No phone/TestFlight signposts, Instruments scroll, launch, search, idle, memory or extension traces. No seeded Groups, activity inbox, hiking board, mail burst, server or authenticated website Lighthouse measurements. No latency or zero-warning claim. Owner to confirm 1 s launch, 0.5 s open, website timing scope and a before/after phone session. Reproduce the targets in optimization.md on identical seeded data before and after, with launch and per-module signposts, 30 s scroll traces, two minutes idle and 15 minutes of allocations.

Baseline `claude/speed` (`e7ac4cf1`) reported 3,263 Swift tests and a Release simulator build. On combined `claude/final-speed`, targeted unit suites (`531` tests across 8 targets plus Step 4 follow-up regressions) and the Release iOS simulator build passed after final edits. Physical device, Instruments, server, and website checks remain open above.
