# Groups: handing over ownership

Status, 2026-12-23: **not usable.** The mockup is approved. Only the rules exist: `GroupHandover.swift`, with `GroupHandoverTests`. Nothing posts, reads or shows them, and there is no button.

## Why it isn't a level change
Group rooms are Matrix room version 12. The owner is the room's **creator**, whose power can't be lowered or given away, so the new owner's phone has to make every room again.

## Decided
- Members see the move as it happens ("Moving 4 of 7 chats").
- At the end the old owner is offered Stay or Leave group.

## The rules (built, unconnected)
Every step is an encrypted post in the old group room. Where a handover stands comes from those posts alone, so either phone can carry on after closing.

1. `offer {id, to}` counts only from the old room's creator, to someone in the group. An ID works once. It can be answered for 7 days, and cancelled until it is accepted.
2. `accept` or `decline` counts only from the person asked. After accepting, it can't be cancelled or offered to someone else.
3. `moved {old, new}` counts only from the new owner, for a room the group listed. The first one stands, so nobody is sent to two rooms. Phones follow it only if the server says the new owner made the new room.
4. `finished` counts only from the new owner, once every room has a successor. Until then the old owner is the owner. The group's own room moves last.

Matrix tombstones aren't used. The posts above already say who may name a successor, and `m.room.tombstone` in a doc room makes today's apps void the doc ("settings changed outside Totality"). A forged tombstone therefore does nothing.

## Left to build
1. **Posting and reading the steps** in `GroupsModel`, and a rollout check like custom roles' (`supports`) for the new owner and every admin. Members on older versions would stay in the old rooms.
2. **Making the rooms.** Create each one empty, post `moved`, then invite. A crash before the post leaves only an empty room nobody was invited to. Carry channel names, order, kind, topics, guests' channels and custom roles (`GroupRoles` is keyed by room, so its exceptions need the new room IDs).
3. **Joining** the new rooms without asking again, and showing the old room's messages above the new ones in Messages.
4. **Closing the old rooms** from the old owner's phone (`events_default` up), only after `finished`.
5. **The screens** in the mockup.

## What stops it today
- **Invitations.** `matrix-guard` allows 30 an hour for each account, counting each person in each room. Six people, seven chats and the group's own room is 40 invitations, before docs. The move would stop part way for an hour or more. Raising the limit for this weakens a protection against spam, so it needs the owner's decision.
- **Docs.** A copy (`snapshotPayloads`) carries a doc's title and text, not its comments. A new owner who can't open a restricted doc can't copy it at all. Without the docs, the old owner still controls them, which isn't a handover.
- **Invite links** are tied to the old group room and its creator on the server (`private.group_invite_links`). They would have to be turned off and made again.

## To prove on two real phones first
- Members' phones follow while in the background, and join once.
- Old messages still decrypt for everyone after the move.
- Closing the app on either phone at each step.

## Decisions for the owner
1. May the invitation limit be higher during a handover, or may a move take hours?
2. May a handover leave out doc comments, or must those be carried first?
