# Groups: handing over ownership (design, not built)

Status: proposed 2026-12-17. Delete group shipped first, on its own; this waits for the owner's review and two-device proofs.

## Why it isn't a level change
Group rooms are Matrix room version 12. The owner is the room's **creator**, and a creator's power can't be lowered or
given to anyone else: the `m.room.create` event fixes it for the life of the room. So the mockup is literally true:
"Jordan's phone must recreate every room."

## Proposed protocol
1. **Offer.** The owner picks an Admin and confirms. Their phone posts an encrypted `handover {to, nonce}` to the group
   room. Only the creator's post counts.
2. **Accept.** The new owner's phone, on seeing it addressed to them, asks them to accept. It then creates a fresh room for
   the group and for each channel and doc (same kinds, names and encryption; that phone is the creator). Each new room
   carries a `successor {group, from, nonce}` binding.
3. **Link.** The old owner's phone checks each new room (creator = the named Admin, binding and nonce match), then sends an
   `m.room.tombstone` with `replacement_room` in every old room. Members' phones follow a tombstone only when it's sent
   by the old room's creator, *and* the replacement's binding names the same group and nonce. Anything else is ignored.
4. **Move.** The new owner invites everyone at their current role (doc grants and overrides copied from the replay),
   and posts a snapshot of the group, including the old rooms, so history stays readable where keys allow.
5. **Finish.** When every room has a successor, the old owner drops to Admin in the new rooms. They stay creator of the
   old rooms, but those rooms are read-only behind their tombstones. Until then the old owner stays owner ("You stay owner
   until the move finishes"), and a stopped move is resumable from either phone ("Resume handoff").

## What needs proving on two real devices first
- Members' phones follow the tombstones on their own, including while backgrounded, without double-joining.
- Doc rooms: the pinned-power checks in the replay (`docRoomState`) accept the new rooms and reject a hand-made successor.
- Old history still decrypts for members after the move, given key backup and the existing session-sharing rules.

## Open questions for the owner
1. Should members see the move as it happens ("Moving rooms to Jordan's account"), or only once it's finished?
2. Should the old owner be offered "Leave after hand-over" at the end, or stay in as an Admin?
