# Groups: handing over ownership

Status, 2026-12-24: built on `claude/handover` and changed after three reviews. **Not yet compiled, tested or tried on a phone.** The mockup is approved.

## Why it isn't a level change
Group rooms are Matrix room version 12. The owner is the room's **creator**, whose power can't be lowered or given away. So the new owner's phone makes a new room for each of the group's, invites the same people and copies what a room is read from.

## The steps
Each is an encrypted post in the old group room (`HandoverStep`). Where a handover stands comes from those posts alone (`GroupHandover`), so either phone can carry on after closing. The server's sender and date count, never what a post says about itself.

Before the offer, the owner's phone sets the group's own room so only the owner can delete other people's posts, checks that the server took it, and keeps it until the handover comes to nothing. Admins could otherwise delete the post that calls it off. What it took before is posted first, so that exactly that comes back after a cancel, a decline, 7 days without an answer or an offer that never went, even if the app closed in between: the owner's phone looks at each load. The new group gets the earlier setting, never one below Admin. If a post by the owner or the person asked is deleted or can't be read from the offer on, nothing can be accepted or finished: the owner cancels and asks again.

| Post | Counts only from |
|---|---|
| `offer {id, to, links}` | the old room's creator, to someone in the group. An ID works once. 7 days to answer |
| `accept`, `decline` | the person asked |
| `cancel` | the old owner, until `finished`. Without it, a new owner whose phone never comes back would leave the group stuck |
| `lent {level, role}`, `lent {old, access}` | the old owner, while it moves: what the new owner had in the group, and in each doc whose list changed. The first one stands |
| `returned` | the old owner, after a cancel, once all of that is back and has been read from the rooms again. No new offer counts before it |
| `locked {id, level}`, `unlocked {id}` | the old owner: what deleting other people's posts took before, and that it's back. The first `locked` stands until its `unlocked` |
| `lease {device, seconds}` | the new owner's device, when no other holds one that hasn't run out. Ten minutes at most, by the server's dates |
| `moved {old, new, device}` | the new owner's device with the lease, for a room the group lists. The first one stands |
| `left {old}` | either of them, for a listed room with nothing anyone could open. Never the group's own room |
| `copying {device}` | the same device. Changes to the forum, calendar, wiki and docs then wait, for 15 minutes at most |
| `finished {device}` | the same device, once every listed room is `moved` or `left` |

Until `finished`, the old owner owns the group and all of it works. Tombstones aren't used: one in a doc room makes today's apps void the doc.

## The move (`GroupsModel+Handover.swift`)
1. The old owner's phone writes down what the new owner has, then makes them an admin and lets them into every doc. Only it can, so the move waits for it. This early access can't be avoided: the new owner's phone makes the copies, so it has to read everything. The confirm sheet says so. It asks the room whether the move is still on before and after each thing it gives, since another of the owner's phones may have cancelled. What they had is also written down on that phone before it gives anything, and kept until it's done. If another phone cancelled and posted `returned` while a change was still on its way, this one takes that change back when Totality is next open on it. After a cancel the old owner's phone puts back the role and each doc's access, whether or not they're still in the group. A doc's list can't give anything to someone outside the group, so if they've left, their entry is removed (a refusal stays) and so is the level each room remembers.
2. The new owner's phone checks it can read every room, that only the owner can delete posts, and that every other admin's app has said it understands handovers. If not, it stops before making anything. An older app would take someone with a custom role for a Member in the new rooms, so the banner names whose app it waits for.
3. It takes the lease, and checks and renews it before every change. Before it removes anyone or changes a level it also asks the room again whether this same offer is on and still this device's, and looks at its own clock last, because the phone may have slept while it waited. Then it makes each room with the old one's rules and levels, naming the old one as `predecessor` and the handover's ID, invites people, then posts `moved`. A room made just before a crash is found again by its predecessor and creator. The group's own room is made first, because a doc counts only for people the group has had, but people are asked into it last.
4. It posts `copying` and copies. Nobody can read what was posted before they were invited, so copies come after invitations. It then looks at the old rooms again and repeats until nothing has changed, comparing which posts there are and not how many, everyone's levels, each doc's list and which posts count under them. It writes down a digest of each copy before posting it, and before copying a room again removes only those. If it finds a copy it didn't write down, it removes nothing and stops: **a second device can't take over once the first has begun copying.** The owner can still cancel.
5. It posts `finished`, then reads the room again. Only if that says this very move finished does it tidy the old rooms.

A doc whose binding can't be read stops the move. It never counts as gone. Editors' views get exactly the people `editorViewsAudience` allows, and the move waits while that isn't certain.

Other phones hide the new rooms until `finished`. Then a phone accepts the new group's invitation without asking only if the invitation itself shows that the new owner made the room, that it follows this old one for this handover, that it's encrypted and that it's a group. It checks again once in, and leaves if that fails. An invitation that doesn't show all of it is an ordinary card. Then the new group takes the old one's place. Order on Home, hidden and muted settings and calendar layers come along on each phone. Old links open the new rooms (`latestRoom`).

Someone who can't be invited is named to the new owner, who can try again, and holds nobody up. They keep the old rooms. After a cancel, the new owner's phone empties and leaves the rooms it made: only those it created, that carry that offer's ID, and that follow a room it has checked is this group's. Leaving or being removed from the new group leaves the old rooms too, but only the old group's own room and those this phone has seen bound to it. An admin could have listed any room, so one that can't be checked is never left.

## What comes along
Name, settings, channels, custom roles and their exceptions, doc access, the forum, calendar and wiki with who wrote what, docs, lists, databases and editors' views. Doc IDs stay the same, so published pages and forms keep working. The page the group's articles go out under moves too: see `group-articles-design.md`.

- **Doc comments** are copies (`copiedComment`) that name the comment they came from. A phone that finds that very comment in the old room shows its writer and date, with "Copied by @dana". Any other phone, such as that of someone who joined later, shows it as Dana's. They count only from the room's owner. Older apps leave them out.
- **Calendar answers** come as reported. Each person's own phone then says theirs again.

## What doesn't
- Chat messages, with their reactions and pins, stay in the old rooms. "Earlier messages" in a channel's settings opens them. Search in the new group doesn't find them.
- Earlier versions of docs stay in the old rooms.
- Open requests end. An invite link works until the phone that made it revokes it, on its next load after the move; the new owner's makes one new link if the old owner had any.
- Use Ask, standing free/busy sharing and availability are consent for one group, so each person gives them again. Open Ask requests stay behind.

## The invitation limit
`matrix-guard` allows 30 invitations an hour. An invitation doesn't count when the new room names a predecessor and a handover, the homeserver says both people are in that old room now, and the old room's maker has written there (`app.totality.handover`, not encrypted) that the inviter accepted this handover. That note runs out after 7 days, the old owner's phone renews it at each start while the group moves, and clears it once the move is finished or called off, in every old room it can check is the group's. One it can't check yet is looked at again at each load. It doesn't name the new room: the new owner's phone makes that room and invites people in one go, while the old owner's may be closed. The new room names the handover instead. Each old room and person gets this once a day, 5,000 a day for one inviter, and 50,000 are remembered in all. The server therefore learns who accepted. The old owner's phone writes it, so if the new owner was an admin already and starts first, theirs count until then. Blocks and "Who can message me" still apply. **Until the updated guard is deployed, a large group's move pauses at the limit and carries on every ten minutes.**

## Looked at and left as they are
- The new owner can delete their own `finished`. They own the new group by then and could close it anyway.
- A genuine post identical to a copy matches its digest. Copies hold their own IDs and dates, so that doesn't happen by chance.
- Two guards wouldn't share their counters. We run one, and a restart only gives a larger allowance to someone the old owner already named.

## Older apps
They skip the posts and keep working in the old rooms. People on them get an ordinary invitation to the new group, possibly before the move is finished, and see both groups. Something they change in the last seconds can stay in the old rooms. A new owner on an older app never sees the request, so it runs out after 7 days. Someone who joined after the offer can't read it, and may see both groups too.

## To prove on two real phones
- The server accepts the raw `createRoom` with `predecessor`, and phones follow in the background.
- What the server shows with an invitation. If it leaves out how the room was made or its encryption, everyone gets a card to accept.
- Closing either app at each step.
- Old messages still open for everyone afterwards.
