# Groups core: how it's built

Queue step 4. This builds screens 1, 2, 10 and 13 of the approved mockup (artifact 1H8qsiH6bfeUAjMYKkXmeJ): group pills on Home, a group opened from its pill, members and roles, and making a group. The spec is `docs/groups-and-app-wide-spec.md` §1; owner decisions D1–D8 are in issue 350.

## What the server sees

The same as for shared lists and docs, nothing more:
- that rooms exist, each with a fixed name and topic that are the same for every group (`Totality group` / `app.totality.groups.v1`, and `Totality group channel` / `app.totality.groups.channel.v1`);
- who is in each room, with which power level;
- when each encrypted event was sent.

Group names, channel names, templates and settings travel only inside end-to-end encrypted `m.room.message` events. Supabase isn't used: a private, invite-only group needs no directory. Invite links do need one (a keyed hash of the code), so they come in their own PR with its own security review. Public groups (D1) come later, and say "Public" wherever they are.

## Rooms

- **The group room** is an encrypted room with the group marker. Its timeline holds the group's encrypted posts (`app.totality.groups`):
  - `group`: name, template, `showStatus`. The latest one from an admin or the owner wins.
  - `channel`: a channel's room ID, name, kind (text only in this step) and order. A channel exists only while the latest post about it comes from an admin or the owner. `channelRemoved` ends it.
- **Only the owner makes rooms.** In room version 12 a room's creator outranks everyone in it forever, so an admin who made a channel could never be removed from it. The owner's phone makes the group room and every channel.
- **Late joiners.** Someone who joins can't read posts from before they were invited. So after every invite, the inviter posts the group's current `group` post and its channel list again, and each channel's binding, the way shared docs post a snapshot.
- **Each channel** is an encrypted room with the channel marker. Its first post names its group room, and a device shows a channel only when the group room lists it *and* the channel names that group. Channel messages are ordinary encrypted Matrix messages, so they open in the Messages chat screen. Messages' own list leaves both markers out, as it does for shared lists and docs.

## Roles

Power levels, set in the group room and in every channel. The server enforces membership and power, and every device checks posts again before it applies them, the same as shared lists:

| Role | Level | Can |
|---|---|---|
| Owner | creator (room v12) | everything; there is one |
| Admin | 75 | invite, remove anyone below Admin, change roles below Admin, add, rename and remove channels, change settings |
| Member | 50 | read and post in every channel; invite if `membersCanInvite` |
| Guest | 10 | read and post only in the channels they're added to |

- Room settings: `invite`, `kick`, `ban`, `redact` and `state_default` = 75 in every room; `events_default` = 0 in channels (everyone in a channel can post), and posts to the group room count only from 75 and up.
- **Only admins and the owner invite**, to the group and to channels, so nobody can bring an outsider into a channel past the group. "Members can invite" (screen 13) comes with invite links, where a member's invite can wait for an admin.
- **Joining.** An invite by @username goes to the group room and to every channel a Member belongs in, at that role's level in the first power levels. Accepting the group accepts those channel invites too. A Guest is added to channels one at a time.
- **Leaving and removal.** Leaving or being removed leaves the group room and every channel. Removing someone is done room by room and checked: if any channel didn't take, the screen says which and offers Try again, and the person shows as "Still in #launch" until it does. Removing someone keeps what they wrote. The person can't read anything new, because Matrix stops sharing new room keys with anyone who isn't in the room.
- **Owner.** The owner can't leave while they're the owner. Handing over needs every room moved to a new one made by the new owner, so it comes later, with deleting the group.

## On the phone

- `TotalityGroups` is a new module with `GroupsModel`, and the screens. It doesn't import other modules. It talks to a `GroupRooms` protocol, which the app implements over Matrix (`App/Totality/MatrixGroupRooms.swift`), as Tasks does with `SharedRooms`.
- **Home** gets the pill row under the date: Home, then each group, then +. Tapping a group shows that group where the tiles were, and Home goes back. Long-press for reorder and hide is in step 5.
- **A group** shows its name, ⋯ (Members, Settings) and its Chat tab: the channel list with unread counts, and + Channel for the owner. Forum, Docs, Calendar and Wiki are step 5. Their tabs appear only when they're built, so nothing on screen goes nowhere. Voice rooms are step 5 too.
- **Opening a channel** opens the Messages chat screen for that room, with the channel's own name. The app passes it in, so Groups never imports Messages.
- **Members** lists everyone with their role and status, plus Invite @username. Admins can change roles and remove people. Anyone can leave, except the owner.
- **New group:** name, a template (Workplace: #general and #random; Family: #chat; Club: #chat and #events; Empty: #general) and nothing else for now: "Show status" waits for presence, since a toggle for something not built would promise what isn't true. It says "The group's name, its channels' names and every message are end-to-end encrypted. The server sees who's in it and when things are sent." That is literally true; the mockup's "everything inside" wasn't, since membership and timing aren't hidden.
- Empty, loading and error states follow the app's existing ones. They're listed in the PR for the owner to look at.

## Checks

- Every group post is checked on the device: the sender's level at that point in the room's history must allow it. This reuses `SharedRoomHistory`.
- A channel claimed by a group but not naming it, or naming another group, is ignored.
- Tests cover post parsing, role checks, channel membership agreement, template contents and the model's states. The two-user test waits for the second account.
