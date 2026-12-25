# Custom group roles

Approved mockup: `docs/checks/mockups-2026-12-23-roles/`. A group can have up to 20 roles of its own besides Owner, Admin, Member and Guest. A custom role never holds more than an Admin does: roles, group settings, who can open a doc and the admin wiki stay with admins and the owner.

## Data

All of it is encrypted posts in the group's own room (`GroupPost`), replayed on each phone (`GroupRoles`). The server never sees a role's name or what it allows; it sees each person's power level in each room. There are no new server tables.

| Post | Says | Counts from |
|---|---|---|
| `role`, `roleRemoved` | what a role allows; it's gone | owner, admins. An edit names the version it was made from, and an older one counts for nothing. A deleted role's ID never comes back |
| `roleException` | one role's access to one channel | owner, admins |
| `roleAssigned` | who has it, or nobody | owner, admins, and only about people below them, so never themselves |
| `memberLowered` | someone is on their way from a custom role to Guest | owner, admins |
| `rolesAsked`, `supports` | an admin opened the roles page and asks which phones understand roles; this one does | owner, admins; anyone, about themselves |
| `rolesSettled` | rooms found just as the roles say, and as of which revision | owner, admins |
| `channelRequest`, `channelRequestDone` | a channel for the owner's phone to make | admins, roles that add channels; done: the owner or who asked |
| `memberInvited`, `memberRemoved` | someone with a role asks for a person to be invited, or removed one | roles that may; from an admin it means "finished" |
| `memberAdded` | an admin's phone is about to send that invitation, with the role it gives | owner, admins |

A role holds: all channels (No access, Read, Post) and the ones that differ; docs that follow group access (No access, View, Comment, Edit) and the ones that differ; people (neither, invite, invite and remove); what invited people join as (never Admin, never a role that can invite); and adding and renaming channels. `roleRemoved` counts for nothing while someone still has the role. A role ends when the server's level for that person becomes Admin or Guest. Group snapshots carry all of it for people who join later. A phone that can't read all of it, because posts are missing or the history is too long to read to its start, changes nothing and invites nobody until a snapshot brings it up to date; a snapshot says when its sender didn't know either. The role that comes with an invitation is the person's only once the server has taken the invitation.

A doc with its own access list keeps custom roles under `customRoles` in that list. A role that isn't there has no access, whatever its default.

## Levels

| Where | Level |
|---|---|
| Group room | 50, or 60 with invite and remove. The room's kick level drops to 60 only while a role needs it. Its invite level is always 75 |
| Channel, forum, calendar, wiki | No access: not in the room. Read: 0. Post: 50, or 60 with remove. `events_default` is 10 (a Guest's level) while the group has custom roles, so readers can't post |
| Doc | not in the room, 0, 25 or 50 |

`events_default` stays far under 50, where Messages and the server's guard take a room for a broadcast channel. An app from before roles reads 60 as Member.

## What enforces each permission

| Permission | Enforced by |
|---|---|
| Opening a channel or doc | Server (membership) |
| Read only in a channel | Server (`events_default`) |
| View, comment, edit in a doc | Server stops a viewer posting; comment or edit is checked by every phone's replay, as before |
| Inviting | Server: only admins and the owner can. A role's invitation is a request that an admin's phone carries out |
| Removing | Server (the room's kick level). A remover could take someone out of a single channel with another Matrix app |
| Adding and renaming channels | App only: phones accept the posts from that role. Only the owner's phone makes a room |
| What invited people join as | App only: the admin's phone that invites them gives the role and channels |
| Channel names | Visible to everyone in the group |

## Inviting

A room remembers the level of someone who left, so an admin who left would come back as one if anybody else could invite them. The request waits ("Waiting for an admin") for an admin's phone, which:

1. drops it if the person is already here, or the one who asked no longer may;
2. posts `memberAdded` with the person's last membership event;
3. sets their level to a Member's, or a Guest's when they're to have a custom role, then invites them. If their old level was an Admin's, only the owner's phone can;
4. gives them the custom role with `roleAssigned` once the server has taken the invitation. Only then does their level follow the role.

If the phone stops after 2, the next one compares the membership event. The same one means the invitation never went, so it's sent. Another means it was used: they joined and left, or said no, and it's never sent again. Being in the group proves nothing, since someone else may have let them in. The phone that sent the invitation writes down its event, and only that phone, seeing that same event, still gives the role. If the role was changed meanwhile to let people invite or remove, it isn't given, and every phone ignores a post that says it was. Any other ends the request, and they stay what the room says until someone gives them the role. Naming someone who's already in the group does nothing. One role can have 20 requests waiting.

## Changing the rooms

The post goes out first, then `GroupsModel.settle` compares every room with the posts and changes what differs: people out first, then one power-level event per room, then invitations. It reads each room again and says what's left on the Roles page. Any admin's phone finishes what another started; the check runs after each load (`settlesRoles`).

- Every room the group lists is accounted for. One this phone can't open counts only once another phone's `rolesSettled` covers it, and until then the page says it's waiting.
- Before anyone gets more than they have, and at the end, the group is read again. If its revision, people, channels or docs changed, the check starts over, up to three times.
- Changing the encryption key after a removal, and sending someone new the binding and a copy, leave nothing in the room to compare. They're written down on the phone first (`owedRoleSteps`) and crossed off when they go through. A room with one owed isn't confirmed.
- Someone going from a custom role to Guest keeps the role until they're out of every room; the server's new level is what ends it.
- "Read only" and "No access" show only once a `rolesSettled` covers the change. Before that it says "Changing to…".

## Docs

Decided: admins decide what a custom role gets in docs that follow the group, so an admin's role change reaches those docs, through the owner's phone (`ownerRaises`).

Doc rooms let only their creator, the owner, change levels. For a role, an admin's phone changes nothing in a doc: it neither lowers, raises or adds anyone nor takes anyone out, and it leaves a database's editors' views alone. The change waits for the owner's phone and the page says so. Taking someone out of the whole group is different: any admin's phone takes them out of every doc at once. The owner's phone also raises anyone below what their role gives (`raiseDocLevels`).

Until then the room still has the person's old level. `GroupRoles.earlier` keeps what that person could do in docs before each change, and when it ended. A level counts as a leftover only if this same person really had it in this doc, and even then every phone holds them to what they may do now: what they post after the change is refused, by the server's dates. Any other level that's too high voids the doc, as in a group without roles. A doc with its own list still needs its list to be readable.

## Rollout check

A group where nobody has opened the roles page sends and does nothing new. When the owner or an admin opens it and someone who manages the group hasn't said their phone understands roles, their phone asks once per launch; the owner's and admins' phones answer, and the owner's posts a snapshot for admins who joined later. Roles can be made or changed only once all of them have answered. Someone only invited as an admin can't answer: before the group's first role the owner's phone turns that invitation into a Member's. Once the group has a role, everyone's phone says so once, and nobody becomes an admin until theirs has. Channel requests exist only in a group with roles.

It counts people, not devices: someone who updated one phone and still uses an older one on another isn't caught. Members and Guests on older versions keep working, see "Member" for custom roles, and may see a doc as changed outside Totality when a role gives more in docs than Members get, or while a lowered role waits for the owner's phone.

## Limits

The server allows 30 invitations per account an hour, counting each room. Giving many people access to many channels at once can stop part way; it says so and finishes later.
