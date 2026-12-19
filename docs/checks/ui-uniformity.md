# Check 4: look and consistency

**Goal (owner):** "I literally don't want to miss anything: consistency, uniformity, intuitivity, and nice animations." Also "including but not limited to style, keyboard, web search, etc" (2026-12-06). Uniformity includes **function**: one shared implementation per capability (web, photos, search, editors), not just matching looks. **No major redesign** ("we just barely redesigned and I finally got a look I liked").

The full checklist (sections A–I) is in `.claude/ui-sweep-brief.md`. This spec fixes its scope, its pass rules and how it runs.

> "A totality is a well structured organic unity, not just an assembly of parts." (owner, 2026-12-17)

That is the test for this whole check. A person should never be able to tell which module they're in from how a common thing behaves. Opening a link, a photo, sharing, attaching, picking a date, deleting and undoing work the same way everywhere, because underneath it is the **same code**.

## Part 1: one function per capability (done first)

Web links and the photo chooser already work this way. Every module asks for "open this link" or "choose photos". The app answers with the one implementation (`RootView`'s `openURL` routing; `PhotoChoosing` in Core, provided by Photos). No module ever touches Safari, WebKit or the photo picker itself. **Every other shared capability gets the same treatment.**

### The rule (pass or fail, per capability)

1. **One provider.** One implementation, in TotalityCore (the contract) plus TotalityUI or the app (the screen). It's handed to modules through the environment or `ModuleRegistry`, like `PhotoChoosing`. Modules never import each other (rule 7).
2. **No side doors.** No module calls the underlying Apple API for that capability directly (for example `ShareLink`, `fileImporter`, `AVPlayer`, `DatePicker`, `UNNotificationRequest`). Only the provider does.
3. **Same entry, same words, same place.** The same icon, label and position in menus and headers everywhere it appears.
4. **Same behaviour.** The same options, the same result, the same feedback ("Copied", progress, undo), the same errors and retry, and the same Ask Totality reach.
5. **Same on the website** wherever the website has that capability: one function there too, behaving like the phone's.
6. **Locked in by a test.** A `CapabilityBoundaryTests` suite (like `NoSunkenLookTests`) fails the build if a side-door API shows up outside its provider. After this check, divergence can't creep back in.

### The capabilities to unify

Counts are from a first grep (2026-12-17) of the files that call the API directly, so they're a starting point, not findings. The audit confirms each one.

| # | Capability | Today | One function means |
|---|---|---|---|
| F1 | Open a link | Routed through `openURL` already. Mail, Music and UI still make their own web views. | Every link, in every module and every message, goes through the one router and the one in-app browser. |
| F2 | Choose photos and videos | `PhotoChoosing` shared. Camera is separate in Account and Messages. | One chooser, with the camera inside it. |
| F3 | View a photo or video full screen | Separate viewers in Messages, Photos and Social. | One viewer: zoom, swipe between, save, share, caption, open-once rules. |
| F4 | Play video and audio | `AVPlayer` in Messages, Music, Photos and Social. `AudioTransport` exists in Core. | One player (and one now-playing bar, shared with Listen and Music). |
| F5 | Share out | `ShareLink` or the share sheet called directly in 10 modules. `ChatShare` exists. | One share menu everywhere: Send in a chat, Share to…, Copy link, in that order. |
| F6 | Attach or import a file | `fileImporter` in 8 modules. | One attach sheet: Photos, Files, Reader docs, Drive, Scan. |
| F7 | Export or save a file | `fileExporter` in 4 modules. | One "Save to Files / Export" flow with the same formats and the same plaintext warning. |
| F8 | Pick a date and time | `DatePicker` in 7 modules (the group event editor uses grey system fills). | One date-and-time picker and one event editor, shared by Calendar, Groups, Tasks, Clock and Reader. |
| F9 | Search | `SearchBox` looks the same everywhere. Behaviour not yet compared. | One search behaviour: debounce, recents, clear, empty and error results, open the result. |
| F10 | @mentions | `MentionPicker` in Mail, Messages and Reader. | The same picker and the same result in every text field that takes mentions. |
| F11 | Remind me, snooze, add to Tasks | `AddToTasks` in 4 modules. Each module schedules its own alerts (`UNNotificationRequest` in 6). | One "Remind me / Add to Tasks" action on any item. All alerts are scheduled through `NotificationHub`'s budget. |
| F12 | Open any item from anywhere | `ContentRef`/`ContentLink`, widely used. | Every cross-module jump goes through it, with no hand-built routes. |
| F13 | People | Several person rows and avatars. | Tapping any name or face opens one person card, wherever it is. |
| F14 | Delete and undo | Confirmation dialogs in 16 modules. An undo bar only in Hiking and Tasks. | One delete rule: undo bar for things you can get back, confirmation for things you can't, with the same words. |
| F15 | Copy | `UIPasteboard` called in 6 modules. | One copy action with the same "Copied" feedback, and secrets cleared after a time. |
| F16 | Places and maps | `MapKit` in Hiking, Tasks and Weather. `Places` exists in Core. | One place picker and one map card. |
| F17 | Images from the network | `AsyncImage` in Account and Music. `DownsampledImage` elsewhere. | One image loader with caching and downsampling. |
| F18 | Writing text | The Reader editor, plus plain `TextEditor` in Ask and Mail. | One editor behaviour (mentions, links, paste, undo), with plain and rich modes. |
| F19 | Haptics, refresh, empty/loading/error and offline states, retry | Partly shared. | One helper each, with no local copies. |
| F20 | Ask Totality entry | `AskTotalityButton` exists. | The same button, in the same place, with the same reach, in every module where it's agreed. |

The audit adds any capability found in two or more modules that isn't listed. Adding a capability to a module that doesn't have it today (for example Listen outside Reader) is a new feature: it goes on the "seen in passing" list for you, not into this check.

### How Part 1 runs

1. **Capability map:** for each capability, every place it's used (file:line), how each copy behaves, and where they differ. Written to `.claude/capability-map.md`.
2. **Pick the one version:** for each, which existing version becomes the shared one, and what the others lose or gain. If one version already matches an approved mockup, it wins. Where they really differ, it goes onto one decision page for you.
3. **You approve.** If a unified flow changes how a screen looks, it goes on the mockup page first.
4. **Build, one capability per PR:** provider first, then every caller moved to it, then its boundary test. Each PR lists every screen it touched, with screenshots, and passes the two-user test where the capability touches other people (share, mentions, people).

### Part 1 is done when

Every capability in the table has one provider, zero side doors (enforced by `CapabilityBoundaryTests`), and the same entry, words and behaviour in every module. The website matches wherever it has that capability.

## Part 2: how it looks (the screen pass)

Everything below runs after Part 1, so screens are checked once, on the unified functions.

## The reference (what "right" looks like)

In order of authority:
1. CLAUDE.md design rules and `docs/standing-rules.md`: mono glass, Geist, no sunken look, accent = text colour, AA contrast, tokens only, Light/Dark only.
2. The glass canvas: https://claude.ai/artifact/5J4jfuzhCraxnzM8feQc7E.
3. Approved mockups for each module, including the Reader redesign (PZZomtLERLRmBkzjcGFJ7f), the Social redesign v2, the Groups mockups and the 2026-12-12 waiting mockups.
4. **Home**, for anything the above doesn't cover (owner, 2026-12-16: mismatches with Home go to this sweep).

Where two references disagree, it goes to you as a question, not a guess.

## Pass rules (per screen)

A screen passes only when every line holds, in **light and dark**, at **default and the largest accessibility text size**, on **SE and Pro Max widths**:

- **Tokens:** no hard-coded size, spacing, radius, font, colour, opacity, duration or curve (grep, on every file).
- **Shared parts:** headers, buttons, pills, fields, search, empty/loading/error states, undo bar, sheets and lists use the TotalityUI component, never a hand-made copy.
- **Type:** Geist; Geist Serif only for large headings; Geist Light for big numbers; tabular digits where digits change.
- **No sunken look;** fields are raised; glass edge only in light mode; one shadow.
- **Contrast:** all text AA (checked by `TokenTests` plus a screenshot spot-check on glass and photos).
- **Every state exists and was seen:** empty, loading, loaded, error, offline, no permission, first run, very long content.
- **Touch:** targets ≥ 44 pt; every tap gives press feedback; destructive actions confirm or offer undo; send, post, pay and delete stop for approval.
- **Keyboard:** right keyboard type, return key does what it says, nothing hidden behind it, typed work is never lost on swipe-down without asking.
- **Motion:** only `Motion` springs; the same change animates the same way in every module; nothing jolts, pops, double-animates or shifts after load; Reduce Motion gives fades only.
- **Wording:** one verb per action across the app (Delete, Done, Add); sentence case; no explanatory captions or hint lines (only privacy and consequence text); encryption labels literally true.
- **VoiceOver:** every control has a label; decorative images hidden.

## In scope

Every iPhone screen, sheet, menu, alert and Home tile (S/M/L, every state) in every module, including Groups and everything built since 2026-12-10. The Reader redesign gets built here. The website is checked against its canvas for the same rules where they apply.

## Out of scope

- A new visual style, new themes or new screens.
- Changing anything that matches its approved mockup, even if I'd draw it differently.
- Speed problems (check 1), unless felt as a stutter on a screen.

## Already done

PR 331 (fixes needing no mockup: U1–U5, U8 and most of the second-pass items), PR 337 (U-20, U-21, U-26, U-64, U-67, U-71).

## What's still owed

- **The screen-by-screen pass.** It has never been done: both earlier passes were code-only. It is most of this check.
- The Reader redesign build, after your 3 answers below.
- The group event editor uses the system date picker's grey fills; it should share Calendar's editor.
- Every screen built since 2026-12-10 (Groups, invite flow, activity inbox, Hiking boards, website command bar) has never been through any pass.

## Method, step by step

1. **Inventory:** every screen and state per module, with its file, written first so nothing can be skipped. Each line gets a checkbox.
2. **Code pass** (Codex, reviewed by me): grep rules over every file; a shared-component map showing who uses a hand-made copy.
3. **Screen pass** (me, in the simulator with a **test account and seeded test data**, never your real account): screenshot every line of the inventory in the 8 combinations (light/dark × default/largest text × SE/Pro Max), plus Reduce Motion for anything that animates. Screenshots go in a folder you can flip through.
4. Write `.claude/ui-check.md`: the inventory with a pass/fail per screen, findings marked Necessary/Unnecessary, items that need a mockup grouped onto **one** mockup page for you, and PR batches (shared components first, then module by module).
5. **You approve the list and the mockup page.** Then build. Each PR comes with before/after screenshots of every screen it touches.

## Done when

- Part 1 is done (above);
- every inventory line is checked in all 8 combinations and passes, or has an approved finding that's merged;
- `NoSunkenLookTests`, `TokenTests` and the grep rules pass on the whole app;
- the "not checked" list is empty.

## Questions for you

The Reader redesign's three questions were settled on 2026-12-18. You left them to my judgement ("user intuitive, good experience, and the goal of a well-integrated whole"):
1. Drive is a filter pill, alongside All, Books, Docs, Articles and Shared.
2. Folders have no list/grid switch. They use the Library's layout: one shelf row, then one glass list.
3. While reading, Listen is only the play button in the bottom bar, which opens the shared player. The header is the same on every screen.

Settled for the check itself (owner, 2026-12-18):

4. The website is included in this check. The app is the source of truth: wherever the website differs from the app in look, wording or behaviour, the website changes to match the app, never the other way round.
5. Screenshots use a seeded test account, never the owner's real one.
