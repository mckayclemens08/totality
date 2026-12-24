# Groups: handing over ownership

Status, 2026-12-23: built on `claude/handover`. **Not yet compiled, tested or tried on a phone.** The mockup is approved.

## Why it isn't a level change
Group rooms are Matrix room version 12. The owner is the room's **creator**, whose power can't be lowered or given away. So the new owner's phone makes a new room for each of the group's, invites the same people and copies what a room is read from.

## The steps
Each is an encrypted post in the old group room (`HandoverStep`). Where a handover stands comes from those posts alone (`GroupHandover`), so either phone can carry on after closing. The server's sender and date count, never what a post says about itself.

| Post | Counts only from |
|---|---|
| `offer {id, to, links}` | the old room's creator, to someone in the group. An ID works once. 7 days to answer |
| `accept`, `decline` | the person asked |
| `cancel` | the old owner, until `finished`. Without it, a new owner whose phone never comes back would leave the group stuck |
| `moved {old, new}` | the new owner, for a room the group lists. The first one stands |
| `left {old}` | either of them, for a listed room with nothing anyone could open. Never the group's own room |
| `copying` | the new owner. Changes to the forum, calendar, wiki and docs then wait, for 15 minutes at most |
| `finished` | the new owner, once every listed room is `moved` or `left` |

Until `finished`, the old owner owns the group and all of it works. Tombstones aren't used: one in a doc room makes today's apps void the doc.

## The move (`GroupsModel+Handover.swift`)
1. The old owner's phone makes the new owner an admin and lets them into every doc. Only it can, so the move waits for it.
2. The new owner's phone checks it can read every room. If not, it stops before making anything.
3. It makes each room with the old one's rules and levels, naming the old one as `predecessor`, invites people, then posts `moved`. A room made just before a crash is found again by its predecessor and creator. The group's own room is made first, because a doc counts only for people the group has had, but people are asked into it last.
4. It posts `copying` and copies. Nobody can read what was posted before they were invited, so copies come after invitations. It then looks at the old rooms again and repeats until nothing has changed. A copy that stopped halfway is removed first.
5. It posts `finished`.

Other phones hide the new rooms until `finished`. Then they accept the group's invitation from the new owner without asking, check who made the room, and show the new group in place of the old one. Order on Home, hidden and muted settings and calendar layers come along on each phone. Old links open the new rooms (`latestRoom`).

Someone who can't be invited is named to the new owner, who can try again, and holds nobody up. They keep the old rooms. After a cancel, the new owner's phone empties and leaves the rooms it made. Leaving or being removed from the new group leaves the old rooms too.

## What comes along
Name, settings, channels, custom roles and their exceptions, doc access, the forum, calendar and wiki with who wrote what, docs, lists, databases and editors' views. Doc IDs stay the same, so published pages and forms keep working.

- **Doc comments** are copies (`copiedComment`): the original writer and date, always shown with "Copied by @dana". They count only from the room's owner. Older apps leave them out.
- **Calendar answers** come as reported. Each person's own phone then says theirs again.

## What doesn't
- Chat messages, with their reactions and pins, stay in the old rooms. "Earlier messages" in a channel's settings opens them. Search in the new group doesn't find them.
- Earlier versions of docs stay in the old rooms.
- Invite links and open requests end. Each admin's phone revokes the links it made; the new owner's makes one new link if the old owner had any.
- Use Ask, standing free/busy sharing and availability are consent for one group, so each person gives them again. Open Ask requests stay behind.

## The invitation limit
`matrix-guard` allows 30 invitations an hour. An invitation doesn't count when the new room names a predecessor, the homeserver says both people are in that old room now, and the inviter is an admin there. Each old room and person gets this once a day. Blocks and "Who can message me" still apply. **Until the updated guard is deployed, a large group's move pauses at the limit and carries on every ten minutes.**

## Older apps
They skip the posts and keep working in the old rooms. People on them get an ordinary invitation to the new group, possibly before the move is finished, and see both groups. Something they change in the last seconds can stay in the old rooms. A new owner on an older app never sees the request, so it runs out after 7 days. Someone who joined after the offer can't read it, and may see both groups too.

## To prove on two real phones
- The server accepts the raw `createRoom` with `predecessor`, and phones follow in the background.
- Closing either app at each step.
- Old messages still open for everyone afterwards.
