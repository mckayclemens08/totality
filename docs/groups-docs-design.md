# Groups batch 11: Group Docs foundation

Companion to [Groups core](groups-core-design.md), [Groups step 5](groups-step5-design.md), and [Module contracts](module-contracts.md). Covers encrypted group document rooms, membership isolation, permissions, and `TotalityCore` contracts for Reader docs and Tasks lists inside Groups. No UI is built in batch 11.

## 1. Room model and group binding

- **One E2EE Matrix room per doc.** Each group Reader doc and Tasks list gets its own private, encrypted Matrix room with a fixed non-identifying `SharedRoomMarker` (`groupDoc`, e.g. `"Totality group doc"` / `app.totality.groups.doc.v1`), added to `SharedRoomMarker.all` so Messages and personal `SharedDocsModel` / `SharedListsModel` lists ignore it.
- **Only the owner allocates rooms.** Matrix room v12 gives the creator permanent unlimited power. Only the group owner's phone calls `createRoom` so an admin or member can never become un-removable from a doc room.
- **A ready pool, so docs don't wait on the owner.** Whenever the owner's phone is online it keeps two empty doc rooms per group. Each is created by the owner, encrypted, holds **only the owner and current admins** (never members), and is listed in the group room by an owner post marked `pool`, so removal, leave and role changes cover it like any channel. An admin claims one by posting the doc listing against a fresh `publicationHistory`; the first listing in timeline order wins and a losing phone takes the next room. Only after the claim lands does the claimer invite the doc's audience, verify fresh occupants, and write the title and content. With the pool empty, New doc says "New docs are ready again once the owner's phone is online."
- **Who creates docs.** The owner and admins in version one. Members edit and comment on docs they can open. Member-created docs need an owner-side request flow and wait for a later batch.
- **Two-way binding.**
  - Inside the doc room: the owner posts an encrypted `GroupPost.binding(to: groupRoom, kind: ...)` (first valid binding from owner/admin permanently binds the doc room to that group, reusing `Group.binding`).
  - Inside the group room: an owner/admin posts an encrypted `GroupPost` doc entry (`room`, `docKind: reader | list`, `restricted: Bool`, `order`).
  - A device displays a doc only when the group lists it, the doc room's first binding names that group, and the room `isEncrypted` (with `"Only encrypted events count"` enforced on wire history).
- **No doc titles in the group room.** Titles, bodies, tasks, and comments live exclusively inside each doc room's encrypted timeline. The group room holds only the opaque room ID, kind, and `restricted` flag—never a title.
- **Why restricted docs never inherit group-wide invites or role changes.** `GroupsModel.invite` and `GroupsModel.setRole` iterate eligible channels for new members and promotions. Including a restricted doc in those loops would leak private docs to new members, promotees, or guests, or overwrite a stricter per-doc level. Restricted docs are excluded from all automatic group invites and promotions.

## 2. Access levels mapped to Matrix

Maps the spec's four levels onto Matrix `m.room.power_levels` and client history replay (`SharedRoomHistory`):

| Level | Power level | Server enforcement | Client replay rule |
|---|---|---|---|
| **No access** | Not a member | Not in room; receives no Megolm keys | Ignored; hidden from Docs tab |
| **View only** | `0` (`SharedRole.viewer`) | Blocked from posting (`events_default = 25`) | Drops any post from `< 25` |
| **Can comment** | `25` | Allowed to send `m.room.encrypted` (`>= 25`) | Accepts only comment `msgtype`; drops edits/titles/tasks/snapshots |
| **Can edit** | `50` (`SharedRole.editor`) | Allowed to send `m.room.encrypted` (`>= 25`) | Accepts doc/task edits, comments, and snapshots (`>= 50`) |
| **Group Admin** | `75` (`GroupRole.admin`) | `invite`, `kick`, `ban`, `redact`, `state_default = 75` | Manages access on inherited docs and restricted docs they belong to at `>= 75` |
| **Group Owner** | Creator (`100`) | Room v12 creator; outranks everyone | Full access and management across all group doc rooms |

- **Distinct comment `msgtype`.** Matrix `power_levels` inspects the outer wire type (`m.room.encrypted`), not the encrypted inner `msgtype`. Setting `events_default = 25` (and `m.room.encrypted = 25`) lets the homeserver reject all sends from `View only` (`0`) users. Inside the encrypted payload, comments use a dedicated `msgtype` (e.g. `app.totality.groups.doc.comment`), while doc/list mutations reuse `SharedDocPost` / `SharedPost` payloads. Every device replays `SharedRoomHistory` and evaluates the sender's level **at that point in room history**, rejecting edits from `< 50` and comments from `< 25`.

## 3. Defaults vs. stricter docs

- **Group default.** Stored in the group room's encrypted `GroupPost.group` (`docDefault`, default `Can edit` (`50`) for Members, `Can edit` (`75`) for Admins, `No access` for Guests).
- **Inherits group (`restricted == false`).**
  - **Initial & new invites:** New non-guest members are invited to every inherited doc at the level mapped from their group role (`Admin -> 75`, `Member -> docDefault`).
  - **Role changes:** Promoting `Guest -> Member` invites to inherited docs; `Member <-> Admin` updates power level in every inherited doc; `Member -> Guest` kicks from inherited docs (unless an explicit override exists—converting the doc first isn't automatic, so demoting to Guest removes inherited access).
  - **Default changes:** Changing `docDefault` updates `power_levels` for Members in all inherited doc rooms, leaving restricted docs untouched.
- **Restricted (`restricted == true`).**
  - Holds explicit per-role and/or per-person grants (`View only`, `Can comment`, `Can edit`, `No access`).
  - **Stricter invariant:** A doc can only narrow access relative to group membership. Non-members can never hold access; a Member cannot be granted `75`; an Admin who is given `View only`, `Can comment`, or `No access` on a restricted doc is set to that level or kicked from that doc room (the Owner cannot be excluded in room v12).
- **Switching inherited -> restricted.** First kick/downgrade excluded users in the doc room, verify fresh `channelOccupants` / `members`, then post the updated `restricted: true` listing in the group room. Disclose literally: *"Earlier versions stay readable to people who could open this doc before."*
- **Restore inheritance (`restricted -> inherited`).** Read fresh group `members(of:)` from the server, compute expected levels from `docDefault`, update power levels, invite missing eligible Members/Admins, kick ineligible Guests, post `restricted: false` to the group room, and post a fresh `snapshot` + `binding` in the doc room for newly added members.

## 4. Governance, guests, removal, late joiners, server visibility

- **Who can change access:** The Owner (always) and Group Admins who hold `>= 75` in that doc room (`invite`, `kick`, `state_default = 75`). A non-admin doc author retains edit rights (`50`) and author credit, never Matrix room admin power.
- **Guests (`10`):** Never auto-invited to inherited docs. Guests enter a doc room only via explicit doc-level grants (`0`, `25`, or `50`), and `GroupsModel` only waits on doc rooms a guest is actually invited to or joined in.
- **Removal & key rotation:**
  - Removing someone from the group (or leaving) kicks/leaves **every** doc room (inherited, restricted, and retired) *before* removing them from the group room, verified via fresh `channelOccupants` (same fail-closed `unfinishedRemovals` pattern as `GroupsModel.remove`).
  - Removing someone from a single doc kicks them from that doc room and verifies departure.
  - Matrix rotates outbound Megolm keys after membership removal, so removed accounts cannot decrypt future edits or comments; past decrypted content remains on their devices.
- **Late joiners:** After inviting someone to a doc room, the inviter posts a fresh `binding` and encrypted `snapshot` (reusing `SharedDocPost.snapshot` / `SharedListState` snapshot) if they can read the full doc without gaps. If missing, the joiner posts `askForCopy` and any current editor/admin/owner responds.
- **What the server learns:** That encrypted doc rooms exist with a fixed generic marker, who is in each doc room with what power level, and event timing/rough sizes. Never titles, contents, comments, access labels, or group associations.

## 5. Registry contracts in `TotalityCore`

Modules never import each other (`TotalityGroups`, `TotalityReader`, `TotalityTasks`).

- **Reuse `DocumentEditing`.** Extend `DocumentEditing` (or pair with a read-only mode, e.g. `canEdit: Bool`) so Groups opens Reader's CodeMirror editor for Markdown doc bodies without importing `TotalityReader`.
- **Group doc bridge (`GroupDocHosting` in `TotalityCore`, wired via `ModuleRegistry`).**
  - `TotalityReader` and `TotalityTasks` register handlers keyed by `GroupDocKind` (`.readerDoc`, `.tasksList`) so `TotalityGroups` can:
    - Parse/build a doc preview (`title`, `excerpt`, `itemCount`, `ContentRef` with `ContentKind.doc` / `.taskList` and `KeyRef.room(roomID:eventID:)`) from `SharedRoomHistory` without knowing `SharedDocState` or `SharedListState`.
    - Render the embedded doc or task-list screen (`AnyView`) given `(room, accessLevel, history, commentPoster)`.
    - Produce encrypted `snapshot` chunks for late joiners and import/copy an attachable `ContentRef` (`ContentProvider`) into a new group doc room.
- **Cross-module links:** `SharedRoomLink` (`totality://room/doc/...`, `totality://room/list/...`) resolves through `ModuleRegistry` so Forum, Calendar, and Chat cards check live membership in the target doc room before showing a title.

## 6. Threats and mitigations

- **Forged access or content posts:** A viewer, guest, or modified server injects a plaintext event, fake `binding`, or edit post.
  - *Mitigation:* Drop any non-`m.room.encrypted` event. Replay `SharedRoomHistory` from start and check sender's verified Matrix ID and power level **at event time**: group/doc listings and bindings require `>= 75`; doc edits require `>= 50`; comments require `>= 25`. Server `events_default = 25` blocks viewers (`0`) on the wire.
- **Stale replay:** Offline/replayed events resurrect a removed doc, undo a kick, or apply edits after access loss.
  - *Mitigation:* Persist per-account doc room tombstones (`removedRooms`) and block/task tombstones (`SharedBlock.deleted`). Access checks and edits use `historyForAccessCheck` (`requireFresh: true`, bypassing offline cache) and verify live `channelOccupants` before mutations.
- **Inherited invite leaks:** Group invite, promotion, or default change leaks a restricted doc or elevates a restricted member.
  - *Mitigation:* Restricted docs are skipped by all group-wide invite/promotion/default loops. Switching inherited -> restricted kicks/downgrades excluded members and verifies `channelOccupants` *before* lowering any state or continuing.
- **Admin vs. owner:**
  - An admin creating a doc room in room v12 would gain un-removable creator power; or an admin invites an outsider or refuses to step down.
  - *Mitigation:* Only the owner creates doc rooms; `invite` / `setLevel` cap non-owners at `<= 75` and `GroupRole.canChange` blocks admins from touching admins or the owner. Before posting snapshots or edits into a restricted doc, `checkAudience` cross-checks doc members against the group roster and refuses unexpected occupants. (Operator/guard enforcement of admin-to-admin boundaries remains tracked in the security sweep.)
- **Offline devices:** A removed or downgraded user edits offline and syncs later.
  - *Mitigation:* Homeserver rejects the queued send (`events_default = 25` or non-member `403`); other phones reject any edit recorded after the sender's power-level drop; local caches wipe on departure (`forget`).
- **Restricted titles leaking in listings:** A user with `No access` sees a restricted doc's title via the group room's doc list or a shared link.
  - *Mitigation:* Titles **never** enter group-room posts or snapshots (`restricted` or `inherited`). Titles exist only inside each doc room's E2EE timeline. Unjoined `SharedRoomLink` cards show a neutral *"Restricted doc"* placeholder with no title.

## 7. Hooks needed by batches 12–14

- **Batch 12 (Creation & Docs tab):** Owner room allocation (`GroupRoomKind.doc`), two-way binding helpers, `GroupsModel` doc list/open state, `ContentProvider` import into a group doc room, and an owner-delegation / request hook if non-owners initiate doc creation (since only the owner creates v12 rooms).
- **Batch 13 (Uploads & comments):** Encrypted attachment metadata inside `SharedDocPost` / `SharedPost` (cipher key + `ContentRef` to sealed `server/blobs/` object, keyed per upload so removed members lose future keys) and the comment `msgtype` post/replay hook for level `25+`.
- **Batch 14 (Access UI, restricted links & requests):** Per-doc access matrix mutation methods (`restrict`, `restoreInheritance`, `setDocAccess`), group-wide `docDefault` setting in `GroupPost.group`, and an encrypted access-request hook when a member taps an unjoined restricted `SharedRoomLink`.

## 8. Tests and two-user test case

- **Unit tests (`TotalityGroupsTests`, `TotalityCoreTests`):**
  - Power-level mapping (`0`/`25`/`50`/`75`/`100`), server `events_default = 25`, and replay rejection of edits from `25` and any post from `0` or plaintext.
  - Two-way binding verification and rejection of cross-group or unencrypted rooms.
  - Isolation of `restricted` docs across group `invite`, `setRole` (promote/demote), and `docDefault` changes; fail-closed `restrict` and `restoreInheritance` checks.
  - Guest exclusion from inherited docs and explicit grant enforcement.
  - Group removal blocked until every doc room (inherited, restricted, retired) confirms kick.
  - Zero restricted titles in group-room posts/snapshots and neutral `SharedRoomLink` fallback.
  - `ModuleRegistry` / `GroupDocHosting` / `DocumentEditing` resolution with no module cross-imports.
- **Two-user test (`Tests/TotalityGroupsTests/TwoUserTests.swift`):**
  - Owner creates a group with an inherited Reader doc and a restricted Tasks list (Owner only).
  - User 2 joins as Member: opens inherited doc at group default, cannot see or open restricted list or read its title.
  - Owner grants User 2 `View only` (`0`) on restricted list -> reads snapshot, edits and comments rejected; promotes to `Can comment` (`25`) -> comments succeed, edits rejected; promotes to `Can edit` (`50`) -> edits succeed; removes User 2 -> loses access and cannot read new edits.
  - Include both a `FakeRooms` test and a `.disabled` live two-account case matching `ForumTwoUserTests`.

## 9. Revisions after review (2026-12-16, supersede anything above that conflicts)

An adversarial review found fourteen holes. Each is closed here.

1. **Pool claims.** Pool rooms hold only the owner and admins until claimed, and are listed (`pool`) in the group room. Claims are checked against fresh `publicationHistory`. After inviting the audience and verifying occupants, the claimer forces a new outbound Megolm session before the first write.
2. **Pool rooms and removal.** Because they're listed, `remove`, `leave`, `setRole` and `docDefault` changes reach pool rooms, with the same fail-closed occupant checks as channels.
3. **Doc-room state is pinned.** Every phone replays each doc room's `m.room.power_levels` against the group roster and the doc's grants. A change that gives anyone more than the roster and grants allow, or that touches `join_rules`, `history_visibility`, `m.room.name`, `m.room.topic` or `events_default`, voids that doc on every phone ("This doc's settings changed outside Totality") until the owner repairs it. The doc room's power levels pin those events to `100`, so only the owner can change them on the server.
4. **Cut-short history.** Without `reachedStart`, only creators hold authority before the first observed power event (as `Group.groupOpening` does). After any gap, content counts only from a verified `>= 75` snapshot.
5. **Restrict vs concurrent invites.** `invite`, `setRole` and `docDefault` re-read fresh group history and skip any doc whose latest listing is `restricted` before each doc invite. `restrict` re-verifies occupants after `restricted: true` lands, and forces Megolm rotation right after kicks.
6. **Admins vs admins.** Matrix won't let `75` kick or lower another `75`. Restricting a doc so an admin loses access is owner-only, and `restrict` / `setDocAccess` fail closed, before any listing or content, if an excluded admin remains.
7. **Restoring inheritance.** Guests are always kicked first and verified gone, then `restricted: false` and the snapshot are posted.
8. **State machines.** Group docs use group wrappers over `SharedDocState` / `SharedListState` that check exact numeric levels: `>= 75` to create, bind or close, `>= 50` to edit or snapshot, `>= 25` to comment, nothing at `0`. The doc ID binds from the `>= 75` listing. Lists gain `snapshot` and `askForCopy`.
9. **Viewers can't ask for copies.** An editor, admin or owner phone posts a checked snapshot when it sees a new member join, so `View only` people never need to send.
10. **Model changes.** `GroupPost` gains doc listings (`docKind`, `restricted`, `docDefault`, `pool`, no `name`). `Group.binding` handles doc rooms explicitly. The verification cache key includes `restricted`. Doc listings don't use the channel-name uniqueness rule.
11. **Removed members.** Sensitive edits check fresh occupants first. A failed membership check wipes local doc state. Attachments (batch 13) are encrypted per upload, so removed members never get keys for new ones. Ones they already saw stay readable to them, as the UI says.
12. **Fresh reads.** `GroupRooms` and `SharedRooms` get a network-only `historyForAccessCheck(of:)` that fails closed offline. All access checks, doc opens, link cards and writes use it.
13. **Tombstones.** `removedRooms` stays for owner-deleted docs only. Per-person revocation is membership plus fresh checks, so a re-grant works.
14. **Consistency with core.** Admins may post doc listings (unlike channels, which stay owner-only), because docs are admin-created through the pool. Only the owner deletes docs (`channelRemoved`). Inherited docs have no per-person overrides: demoting someone to Guest removes them unless the doc is made restricted first.

## 10. A database's editors' views (decision A16)

- A database's editors-only views live in a second doc room, kind `databaseviews`, always restricted. Its doc ID is worked out from the database's ID and its room (`GroupDocKind.editorViewsID`), so every phone looks for the same one and two databases claiming one ID never share it. Someone who can only view or comment is never in it, so their phone never receives those views.
- Everyone who can edit the database is in it, and nobody else. Who that is comes fresh from the database room's own members and levels, never from its access settings alone, and is checked again right before each invitation and each copy. People losing edit access are taken out, and the key changed, **before** their access changes. New editors are let in afterwards and sent a copy.
- Before reading from or sending to it, each phone checks that everyone inside can edit the database. If not, it does nothing with the room until an admin's phone opens the database and takes them out.
- While someone is being taken out, an encrypted `viewsHold` post names them, and no other admin's phone lets them back in. It ends with the change, or after 10 minutes if that phone never finishes; then the database room decides.
- A post counts only from someone who can edit the database now. Anyone else's is a gap, covered only by a later copy from an admin. An admin's phone sends that copy when it opens the database, and before someone's access goes, so what they saved as an editor stays.
- A room whose making stopped partway is finished by the next admin's phone: who may be in it is posted again and the key changed before anything is written.
- An older view's original is deleted from the database only after it was read back, unchanged, from the editors' room.
- The first room listed for a database counts; a second claim, or one listed as open to the group, is ignored.
- It's never listed, searched, exported, opened from a link or asked for.
- Views saved before this were sent to everyone in the database. They move to the room, but carry `wasForEveryone`, and the app never says those were encrypted for editors only.
- The website doesn't read this room yet.
