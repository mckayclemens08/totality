# Custom group roles

Approved mockup: `docs/checks/mockups-2026-12-23-roles/`. A group can have up to 20 roles of its own besides Owner, Admin, Member and Guest. A custom role never holds more than an Admin does: roles, group settings, who can open a doc and the admin wiki stay with admins and the owner.

## Data

All of it is encrypted posts in the group's own room (`GroupPost`), replayed on each phone (`GroupRoles`). The server never sees a role's name or what it allows; it sees each person's power level in each room. There are no new server tables.

| Post | Says | Counts from |
|---|---|---|
| `role`, `roleRemoved` | what a role allows; it's gone | owner, admins |
| `roleAssigned` | who has it, or nobody | owner, admins, and only about people below them, so never themselves |
| `supports` | this person's phone understands roles | anyone, about themselves |
| `channelRequest`, `channelRequestDone` | a channel for the owner's phone to make | admins, roles that add channels; done: the owner or who asked |
| `memberInvited`, `memberRemoved` | someone with a role invited or removed a person | roles that may; from an admin it means "finished" |

A role holds: all channels (No access, Read, Post) and the ones that differ; all docs (No access, View, Comment, Edit) and the ones that differ; people (neither, invite, invite and remove); what invited people join as (never Admin, never a role that can invite); and adding and renaming channels. `roleRemoved` counts for nothing while someone still has the role. A role ends when the server's level for that person becomes Admin or Guest. Group snapshots carry all of it for people who join later. A phone that can't read all of it changes nothing.

A doc with its own access list keeps custom roles under `customRoles` in that list. A role that isn't there has no access, whatever its default.

## Levels

| Where | Level |
|---|---|
| Group room | 50; 55 with invite; 60 with invite and remove. The room's invite and kick levels drop to 55 and 60 only while a role needs them |
| Channel, forum, calendar, wiki | No access: not in the room. Read: 0. Post: 50, or 60 with remove. `events_default` is 10 (a Guest's level) while the group has custom roles, so readers can't post |
| Doc | not in the room, 0, 25 or 50 |

`events_default` stays far under 50, where Messages and the server's guard take a room for a broadcast channel. An app from before roles reads 55 and 60 as Member.

## What enforces each permission

| Permission | Enforced by |
|---|---|
| Opening a channel or doc | Server (membership) |
| Read only in a channel | Server (`events_default`) |
| View, comment, edit in a doc | Server stops a viewer posting; comment or edit is checked by every phone's replay, as before |
| Inviting, removing | Server (the room's invite and kick levels). A remover could take someone out of a single channel with another Matrix app |
| Adding and renaming channels | App only: phones accept the posts from that role. Only the owner's phone makes a room |
| What invited people join as | App only: an invitation from a role gives no level. An admin's phone gives the role and channels |
| Channel names | Visible to everyone in the group |

A room remembers the level of someone who left, and an invitation from a role can't reset it. Before a role may invite, those levels are set to 0. If one of them was an admin's, only the owner's phone can, and inviting waits for it.

## Changing the rooms

The post goes out first, then `GroupsModel.settle` compares every room with the posts and changes what differs: people out first, then one power-level event per room, then invitations. It reads each room again and says what's left on the Roles page. Nothing depends on remembering steps, so any admin's phone finishes what another started; the check runs after each load (`settlesRoles`).

Doc rooms let only their creator, the owner, change levels. An admin's phone can take someone out of a doc but not lower, raise or add them, so the page says it waits for the owner's phone. Until then a doc accepts an old level no higher than the group once gave (`docCeiling`) instead of treating it as tampering. An admin's level held by anyone else still voids the doc.

## Rollout check

Roles can be made or changed only once the owner and every admin, invited ones included, have posted `supports`. While a group has roles, nobody becomes an admin until they have. It counts people, not devices: someone who updated one phone and still uses an older one on another isn't caught. Members and Guests on older versions keep working, see "Member" for custom roles, and may see a doc as changed outside Totality when a role gives more in docs than Members get.

## Limits

The server allows 30 invitations per account an hour, counting each room. Giving many people access to many channels at once can stop part way; it says so and finishes later.
