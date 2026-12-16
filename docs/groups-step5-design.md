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

Each new surface is its own encrypted room, made by the owner's phone. It gets the channel marker, plus a `binding` post naming the group, so the core binding check applies unchanged. The group room lists each one with a `channel` post, which gains an optional `kind`:

| kind | rooms per group | events_default | who is in it |
|---|---|---|---|
| `text` (missing = text) | many | 0 | as today |
| `forum` | one | 0 | members and up |
| `calendar` | one | 0 | members and up |
| `wiki` | one, plus one per page with custom access | 0 | members and up, or that page's list |
| `voice` | many | 0 | members and up |

- A group made before this change has no forum, calendar or wiki room. The tab says "Set up the forum" to the owner, and "The owner hasn't set up the forum yet" to everyone else. The owner's tap makes the room, invites everyone at their level, and posts the `channel` post. New groups get all three when they're made.
- Older app versions ignore `kind` and would list these rooms as text channels. So the app version that ships this checks `kind`, and the Chat tab lists only `text` and `voice` channels. Anyone on an older build sees "#forum" as a text channel until they update. That's accepted: it's a TestFlight-only app.
- Guests are still not grantable (core design). Tab rooms therefore take members and up. When guests arrive, they'll be added per surface the way they're added per channel.

Posts in tab rooms are `app.totality.groups` posts (JSON in an encrypted `m.room.message`, like group posts), with `v: 1` and one of the kinds below. Every device checks each post against the sender's level and authorship **at the time it was sent**. Anything else is ignored. Bodies are capped (title 120, tag 24, body 20 000 characters, 64 KB per post). IDs are random UUIDs made by the sender.

## Forum (screens 1–4)

Posts:
- `topic {id, title, tags[≤3], body}`: from any member.
- `reply {id, topic, parent?, body}`: `parent` is a top-level reply's id. A reply to a reply that has a parent is shown under the top-level one, so threading stays one level deep.
- `answer {topic, reply?}`: counts only from the topic's author or an admin. A `reply` of nil clears the answer.
- `lock {topic, locked}`: from the topic's author or an admin.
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
- **Reminders** are local notifications on each phone, scheduled from the decrypted event, and updated or removed on edit or cancel.
- **Linked doc or channel:** a `ContentRef` string. Opening it goes through `ModuleRegistry`.

## Wiki (screens 8–9)

- **Pages** live in a wiki room: `page {id, parent?, title, body, order}`. A later `page` with the same id is an edit from anyone with Edit there. `movePage {id, parent?, order}` and `removePage {id}` come from admins or the page's maker.
- **Custom access** moves a page, and the pages under it, to its own room. Only the owner can make that room, so on anyone else's phone Change for this page says "Ask the owner", and an admin's request becomes a card on the owner's phone. The page's list is the room's membership: Edit is level 50, and View is level 10 with events_default 50. The main wiki room keeps a `pageMoved {id, room}` stub, so the tree still shows the page to people who can open it. To everyone else it doesn't show at all (screen 8). "Admins only" is a page room with only admins in it.
- **Going back to inherited** moves the page's latest content back into the parent's room and retires the page room.
- **Editing** is Reader's editor through `ModuleRegistry` (the same path shared docs use), with @mentions. Bodies are Markdown, the same as Reader notes.
- **Removing someone** from a page room means they get no new keys, so "Removing someone stops them reading new edits" is literally true.

## Voice rooms (screen 10)

- A `voice` channel is a room. Joining posts an encrypted `voice.join {session}` and leaving posts `voice.leave`. The people inside are whoever joined in the last 30 s of heartbeats (`voice.here` every 15 s).
- **Audio** is WebRTC, phone to phone in a full mesh, at most 8 people (the D5 default). It reuses the existing `VoiceCalls.swift` WebRTC stack: its STUN servers, Opus, and DTLS-SRTP. Offers, answers and ICE are encrypted to-device messages, the same way 1:1 calls signal today. There's no TURN server. When two phones can't connect directly, that person's tile says "Can't reach Jordan from this network".
- "Calls go phone to phone, end-to-end encrypted" is literally true: DTLS-SRTP keys are negotiated phone to phone, and each fingerprint travels in the encrypted signalling.
- Nothing connects until you tap Join. Leaving the screen keeps you in the room with a bar on Home and CallKit audio, like a call. Mute and speaker are on the bar. Leave is red.

## Core states (screens 11–14)

- **Removed:** when a group you were in disappears because you were removed (the server says your membership is `leave` and it was by someone else), Home shows "You're no longer in Studio North" once. Dismissed is remembered per device.
- **Owner can't leave:** the screen 14 sheet, with Choose a new owner shown greyed and the label "Coming with Delete group". Delete group is in the same later PR.

## PRs, in order

1. `kind` on channels, tab rooms made with new groups and on first use, and the Forum tab.
2. The Calendar tab, `GroupEventSource`, the Calendar layer and reminders.
3. Wiki, with page rooms for custom access.
4. Voice rooms.
5. The removed card and the screen 14 wording.

Each PR gets Codex review, tests (post parsing, authorship and level checks, threading, filters, RSVP tallies, page access), a simulator check of its empty, loading and error states, and a security review, since it touches user data. The two-user test waits for the second account.
