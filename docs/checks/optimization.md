# Check 1: speed and code quality

**Goal (owner, 2026-12-07):** "make sure everything loads quickly and efficiently, and the code is as good as it can be."

## What "fast enough" means (pass targets)

Measured on **your iPhone, from a TestFlight (Release) build**, with signposts (`OSSignposter`, added in PR 326). The simulator is only used for a first look.

| Moment | Target | How it's measured |
|---|---|---|
| Cold launch → Home showing cached content | ≤ 1.0 s | signpost `launch` → `home.ready` |
| Open any module from Home → cached content on screen | ≤ 0.5 s | signpost `module.load` start → ready, per module |
| Fresh data after opening (network) | spinner never shows for < 300 ms (no flash), cached content stays visible | screen recording |
| Scrolling Mail, Messages, Social, Photos, Reader, group channels | no dropped frames on a 60 Hz phone in a 30 s fast scroll | Instruments *Hitches* |
| Typing in any search box | results update without a visible pause (≤ 100 ms per keystroke) | signpost per search |
| Memory after 15 minutes of normal use | under 400 MB, no steady climb | Instruments *Allocations* |
| Idle in front, nothing happening | no repeating work more often than the 60 s refresh | Instruments *Time Profiler*, 2 min idle |
| Server (Oracle box) | each service under its memory limit at 25 MB mail and a burst of 50 messages | `docker stats` during a test burst |

A module that misses a target is a finding. A module that meets every target is left alone, even if its code could be "nicer".

## In scope

- **Every iPhone module:** Home, Mail, Messages (1:1 and group channels), Groups (Forum, Calendar, Wiki, Docs, search), Calendar, Tasks, Reader (library, book, PDF, Listen), Photos, Social (For You, profiles), Music, Weather, Clock, Contacts and Calls, Hiking, News, Web, Health, Ask Totality, Account.
- **Background work:** the 60 s refresh, background refresh, the notification extension, sync, and caches.
- **The server:** mail, push, blobs, guard, social media and the Postgres queries behind For You and groups.
- **The website:** first load and module switch at app.usetotality.com, measured in Chrome (Lighthouse and the Performance panel), target first content ≤ 2 s on a normal connection.
- **Code quality:** compiler warnings, dead code, crash-prone patterns (`try!`, force unwraps on data from disk or network), leaks (observers, players), unbounded caches, and work on the main thread.

## Out of scope (not touched)

- App size from the bundled 205 MB voice pack. You chose bundled for offline Listen.
- The glass blur and shadows, unless Hitches proves they drop frames.
- Rewrites or file splits that change nothing a person feels (for example splitting `RootView.swift`). Those happen only when that code is next changed for another reason.
- Anything that changes how a screen looks.

## Already done (2026-12-12 onward)

O1, O2, O4, O5, O6, A1, A2, A3, A4 and part of A6 (Tasks and Contacts minute refresh). PRs 325–327, 332, 333.

## Still on the approved list

O3 (Photos counts), A5 (Reader triple decrypt), A6 rest (Calendar EventKit off the main thread), A7 (Matrix room summaries and per-chat call timelines), A8 (image decode and sorts in view bodies: Music cover, StoryComposer), A9 (bounded caches), A10 (file work on the main thread: editor.js, EPUB, exports, exercises.json), A11 (longer poll intervals per module), A12 (sync writes, byte loops), A13 (mail server buffering), A14 (Postgres indexes, checked with `EXPLAIN` first), A16 (key ring launch scan, needs a security review), A17 (llama KV cache), A20 (dead code only), A21 (leaked observers and players).

## New since 2026-12-10, to be measured

- **Shared rooms:** reading `/messages` plus decrypting each event, up to 8,000 fetches per refresh on big rooms (Groups, Tasks, Docs). Cache decrypted posts by event ID.
- **Groups:** opening a group, switching channels, on-device group search indexing, Docs tab with uploads.
- **Notification extension:** time from push to alert on screen, and its memory (iOS kills extensions over 24 MB).
- **Activity inbox** (Home bell, Social heart), Hiking "Fastest up" boards, the website command bar.

## Method, step by step

1. Archive one TestFlight build from `main` with signposts on. Record every target above on your phone (I need you for this part: about 15 minutes with a script I give you, or I read the signposts from a log you send).
2. For each target that misses, profile that path with Instruments and find the cause in code.
3. Re-check every "Still on the approved list" item against today's code; drop items that no longer apply.
4. Write `.claude/optimization-check.md`: measured table, findings marked Necessary/Unnecessary, and PR batches.
5. **You approve the list.** Then build in small PRs, each re-measured against the same target.

## Done when

- every target in the table is met on your phone, or the miss is listed with its cause and why it can't be fixed for $0;
- every approved item is merged or listed as blocked;
- zero compiler warnings in a Release build;
- the "not checked" list is empty.

## Questions for you before it starts

1. Are the targets above right? In particular: cold launch 1.0 s and module open 0.5 s.
2. Do you want the website included in this check, or only the iPhone app?
3. Can you run the 15-minute measuring script on your phone once at the start and once at the end?
