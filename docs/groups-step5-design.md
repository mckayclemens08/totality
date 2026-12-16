# Groups step 5: forum, calendar, wiki, voice

This is queue step 5. It builds the approved step 5 mockup (artifact FWP5a3xqwNEwrez8dJkBZq; owner, 2026-12-16: "Yep looks good"). It sits on top of Groups core (`docs/groups-core-design.md`), and everything there still holds: only the owner makes rooms, posts count only at the sender's level at that point in the room's history, late joiners get a snapshot, and the server sees rooms, members, power levels and timing, never a name or a word.

Owner answers to the mockup's seven questions (2026-12-16, "all proposed"):
1. Forum replies thread one level under a reply.
2. The topic's author and admins mark the answer.
3. Anyone but guests adds events. Only the event's maker and admins edit or cancel them.
4. Everyone in the group sees RSVPs.
5. Voice is phone to phone only. There is no TURN relay, so it costs $0.
6. People who are removed see a one-time "You're no longer in …" card.
7. Owner hand-over is built later, together with Delete group.

## Rooms

Each new surface is its own encrypted room, made by the owner's phone. It gets the channel marker, plus a `binding` post naming the group, so the core binding check applies unchanged. The group room lists each one with a `channel` post, which gains an optional `channelKind` (also in snapshot entries and `GroupChannel`; a missing value decodes as `text`). `kind` stays the post's own type:

| channelKind | rooms per group | events_default | who is in it |
|---|---|---|---|
| `text` (missing = text) | many | 0 | as today |
| `forum` | one | 0 | members and up |
| `calendar` | one | 0 | members and up |
| `wiki` | one, plus one per page with custom access | 0 | members and up, or that page's list |
| `voice` | many | 0 | members and up |

- A group made before this change has no forum, calendar or wiki room. The tab says "Set up the forum" to the owner, and "The owner hasn't set up the forum yet" to everyone else. The owner's tap makes the room, invites everyone at their level, and posts the `channel` post. New groups get all three when they're made.
- Older app versions ignore `channelKind` and would list these rooms as text channels. So the app version that ships this checks `channelKind`, and the Chat tab lists only `text` and `voice` channels. Anyone on an older build sees "#forum" as a text channel until they update. That's accepted: it's a TestFlight-only app.
- Guests are still not grantable (core design). Tab rooms therefore take members and up. When guests arrive, they'll be added per surface the way they're added per channel.

Posts in tab rooms are `app.totality.groups` posts (JSON in an encrypted `m.room.message`, like group posts), with `v: 1` and one of the kinds below. Every device checks each post against the sender's level and authorship **at the time it was sent**. Anything else is ignored. Bodies are capped (title 120, tag 24, body 20 000 characters, 64 KB per post).

Rules every reader applies (Codex review, 2026-12-16):
- **Only encrypted events count.** A post must arrive as an `m.room.encrypted` event that decrypted on this device. A plaintext event in an encrypted room, which only a misbehaving server could add, is dropped. This applies to group, channel and tab rooms alike (a fix to the shared reader, which Tasks and docs use too).
- **Identity is the first creation.** An item's id is a random UUID, and the first creation post with that id fixes its author and kind. A later creation with the same id is ignored. Removals leave a tombstone, so a replayed creation can't bring an item back.
- **Late joiners.** Someone who joins can't open what was posted before. After each invite, the inviter (an admin) posts a `contentSnapshot` for each tab room: chunked posts holding every live item with its original author, creation time and current state. A device counts it with the admin's authority, filling in only items it doesn't already know. That's no new power: an admin can already edit or remove any item. An author named by a snapshot gets the author's rights only over that item.

## Forum (screens 1–4)

Posts:
- `topic {id, title, tags[≤3], body}`: from any member.
- `reply {id, topic, parent?, body}`: `parent` is a top-level reply's id. A reply to a reply that has a parent is shown under the top-level one, so threading stays one level deep. A reply whose topic doesn't exist or was removed, whose parent was removed earlier in the history, or whose parent belongs to another topic is dropped. A reply whose parent this device never saw (for example, a parent removed and then redacted) is shown at the top level, the same as when a parent is removed after its replies. A member's removal of an item this device hasn't seen yet counts only once the item turns out to be theirs. An admin's counts at once, as a tombstone. `answer` must name a live reply in that topic.
- `answer {topic, reply?}`: counts only from the topic's author or an admin. A `reply` of nil clears the answer.
- `lock {topic, locked}`: from the topic's author or an admin. Every device drops a `reply`, `edit` or `answer` sent while the topic was locked, so the lock holds even against a hand-made client.
- `edit {id, title?, tags?, body?}`: from the author only. "Edited" is shown.
- `remove {id}`: from the author or an admin, for a topic or a reply. A removed topic takes its replies with it. The admin's phone also redacts the Matrix events, which `redact = 75` allows. An author's own redaction is allowed by Matrix anyway.
- `tags {adminOnly}` in the group room's `group` post: "Only admins make tags". When it's on, a topic's tag counts only if an admin used it first, or if the topic is from an admin.

Screens: the topic list (Popular, which is reply count over the last 14 days; New; Unanswered; plus tag chips that combine), the topic page, New topic (Post stays grey until there's a title), Lock and Delete under ⋯ with the confirmation from screen 4. A locked topic shows "Locked by Ana" and no reply box. An empty filtered list says why and offers Clear filters.

## Calendar (screens 5–7)

Posts:
- `event {id, title, start, end, allDay, place?, link?, remindMinutes?, askAnswers}`: from any member. A later `event` with the same id is an edit, and it counts only from the event's maker or an admin.
- `cancel {id}`: from the maker or an admin.
- `rsvp {event, answer: going|maybe|no}`: anyone's latest one counts.

- **Your own Calendar.** Groups registers a `GroupEventSource` in `ModuleRegistry` (a new protocol in TotalityCore: groups with name and room, plus events in a date range). Calendar shows a chip per group, off until turned on. The chips are stored per device. Calendar never imports Groups.
- **Going** adds nothing to your calendar by itself. It turns that group's layer on for that event, so it shows in your own Calendar marked with the group's name. "Show in my Calendar" sits on the group's Calendar tab.
- **Google never sees group events.** They aren't written to Google Calendar or to EventKit.
- **Reminders** are local notifications on each phone, scheduled from the decrypted event, and updated or removed on edit or cancel. They show the group's name and the event's title, like Tasks titles on the lock screen. Every pending group reminder is cancelled, and the cached layer is cleared, when you leave or are removed, sign out, or switch accounts. Each person can turn group reminders off on the group's Calendar tab.
- **Linked doc or channel:** a `ContentRef` string. Opening it goes through `ModuleRegistry`.

## Wiki (screens 8–9)

- **Pages** live in a wiki room: `page {id, parent?, title, body, order}`. A later `page` with the same id is an edit from anyone with Edit there. `movePage {id, parent?, order}` and `removePage {id}` come from admins or the page's maker.
- **Access, for now: everyone in the group, or admins only.** An "Admins only" page lives in the group's one admins wiki room, which has only admins and the owner in it. Members-edit and members-view stay the same: every member edits. Per-person lists and view-only access need rooms whose membership the group's invites never touch, so they come later with their own design (Codex review: a page room would otherwise inherit group-wide invites and role changes).
- **Making a page Admins only** posts its latest content into the admins room and removes it from the wiki room with a `removePage`. The sheet says what's literally true: "Earlier versions stay readable to people who could open the page before." Going back to everyone moves the content the other way.
- **Editing** is Reader's editor, through a new editing contract in TotalityCore (`DocumentEditing`, registered by the app with Reader's editor), so Groups never imports Reader and a page is never saved as a separate Reader document. Bodies are Markdown, the same as Reader notes, with @mentions.

## Voice rooms (screen 10)

- A `voice` channel is a room. Joining posts an encrypted `voice.join {session}` and leaving posts `voice.leave`. The people inside are whoever joined in the last 30 s of heartbeats (`voice.here` every 15 s).
- **Audio** is WebRTC, phone to phone in a full mesh, at most 8 people (the D5 default), with Opus and DTLS-SRTP from the WebRTC library `VoiceCalls.swift` already uses. That file handles one peer over room messages, so the mesh, per-peer signalling and CallKit are new work. They get their own short design before PR 4, which Codex reviews.
- Signalling (offers, answers, ICE) goes only to people who have joined, from their verified devices, tagged with a fresh session id. A removed member's connections close at once. The ninth person can't join.
- There's no TURN server. When two phones can't connect directly, that person's tile says "Can't reach Jordan from this network". Before you first join, the room says: "People in the room can see your network address, because audio goes straight between phones." That's true, since no relay hides it.
- "Calls go phone to phone, end-to-end encrypted" is literally true: DTLS-SRTP keys are negotiated phone to phone, and each fingerprint travels in the encrypted signalling.
- Nothing connects until you tap Join. Leaving the screen keeps you in the room with a bar on Home and CallKit audio, like a call. Mute and speaker are on the bar. Leave is red.

## Core states (screens 11–14)

- **Removed:** `GroupRooms` gains a membership change with who made it (kick, ban or your own leave). When a group you were in disappears because someone else removed you, Home shows "You're no longer in Studio North" once. Dismissed is remembered per account on the device.
- **Owner can't leave:** the screen 14 sheet, with Choose a new owner shown greyed and the label "Coming with Delete group". Delete group is in the same later PR.

## PRs, in order

1. `kind` on channels, tab rooms made with new groups and on first use, and the Forum tab.
2. The Calendar tab, `GroupEventSource`, the Calendar layer and reminders.
3. Wiki, with page rooms for custom access.
4. Voice rooms.
5. The removed card and the screen 14 wording.

Each PR gets Codex review, tests (post parsing, authorship and level checks, threading, filters, RSVP tallies, page access), a simulator check of its empty, loading and error states, and a security review, since it touches user data. A `TwoUserTests` case is added with each PR, and the module isn't called done until it passes on two real accounts, which waits for the second account.

## Codex review of this design (2026-12-16)

Fixed above: forged plaintext posts, lock bypass, the `kind` collision, wiki access leaks (narrowed to everyone or admins only), voice signalling and IP disclosure, ID collisions, late-join provenance, removal detection, reminder cleanup, the editor contract and the two-user gate.

Already true of Groups core before this change, and moved to the security sweep (`.claude/security-sweep-notes.md`): Matrix lets an admin grant Admin or invite an outsider straight into a channel with a hand-made client, and a history that doesn't reach a room's start reads earlier posts against current levels. Each needs the group's devices to validate power-level changes themselves, which is a change to the shared reader with its own review.
