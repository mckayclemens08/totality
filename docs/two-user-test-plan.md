# Two-user test plan

Every module must pass the two-user test before it counts as done. The rule is in `docs/standing-rules.md`, "Definition of done":

> User 2 cannot see User 1's private content, can accept an invite, can receive a message, can open something User 1 shared.

The test runs in three layers. All three must pass. The first two run on every PR. The third needs two real people and two iPhones.

| Layer | What it proves | Where it lives | Who runs it |
|---|---|---|---|
| **A. Server** | Row-level security, storage, invites, blocks and shares hold, whoever asks | `backend-tests/*.test.js` (CI job `two-user-tests`) | CI, on every PR |
| **B. Device code** | One account's keys never open another's data, and switching accounts on one phone leaves nothing behind | `Tests/Totality<Module>Tests/<Module>TwoUserTests.swift` | `swift test` / Xcode, on every PR |
| **C. Live** | The real thing works end to end: real accounts, Matrix, push, the real server | This document, sections 3–7 | Owner (User 1) and the friend (User 2), each on their own iPhone |

---

## 1. Where coverage stands (2026-12-16)

**Layer A (server).** Cross-account cases exist for the core (`two-user.test.js`), account, pairing, Tasks, Reader, Photos, Mail, Web bookmarks, message requests, and every Social table. None exist yet for Calendar, Health, Hiking, Music or Groups server state, if those modules have server tables.

**Layer B (device).** Only six modules have a `TwoUserTests` file: Social, Groups, Contacts, Health, Hiking and Weather. These modules have **none**:

| Module | Needs a Layer B case? | What it should prove |
|---|---|---|
| Messages | **Yes, top priority** | B's device can't open A's room keys; switching accounts on one phone clears the room list, drafts, "Once" photos and push words |
| Tasks | Yes | Shared list: an Editor can edit and a Viewer can't; a removed member stops getting updates; a private list never opens under another root key |
| Reader | Yes | The same for shared docs, plus sealed reading places and synced items under another key |
| Calendar | Yes | An event shared to chat is a card for the recipient and a placeholder for anyone else; the local cache is cleared when accounts switch |
| Photos | Yes | A photo shared to a username opens for that user only; the album name stays sealed |
| Mail | Yes | The mailbox cache and Gmail/iCloud tokens don't survive an account switch |
| Music | Yes | A track share is a card; a private library never crosses accounts |
| Web | Yes | Bookmarks and history are sealed per account |
| Clock, News | Yes (small) | Same-phone account switch leaves nothing |
| AI (Ask) | Yes | A new account has no grants; a grant one account made never applies to another; send, post, pay and delete still stop for approval |
| Account | Covered by Layer A | Add one Swift case: signing out wipes the keychain items for that account |

**Naming.** The standing rule says each module's case goes in "`TotalityTests/TwoUserTests`". In practice each case is its own `<Module>TwoUserTests.swift` file in that module's test target. This plan follows the practice. If you want one shared folder instead, say so and the rule or the files can change.

**Layer C (live)** has never been run. Groups has a placeholder test (`Tests/TotalityGroupsTests/TwoUserTests.swift`, `live()`) marked "Waits for the second account on another iPhone."

---

## 2. Writing a Layer B case (template)

Each module gets one file: `Tests/Totality<Module>Tests/<Module>TwoUserTests.swift`. Follow `WeatherTwoUserTests.swift` (the smallest) and `SocialTwoUserTests.swift` (the fullest).

Every file covers these five cases, or says in a comment why one doesn't apply:

1. **A key can't open B's data.** Make two `ContentRootKey`s. A seals an object. B is handed the sealed bytes "as a server could" and must fail to open them, ending up with nothing.
2. **No forged swap.** B seals its own object and relabels it with A's ID. A's device refuses it, and A's data is unchanged.
3. **Same phone, new account.** Use one shared `MemoryBlobStore` or cache, and write it as A. A new model under B's key reads nothing. If the module has an in-memory model, call its close/reset path and check that names, cards and drafts are gone (see `closeClearsNamesAndCardsBeforeSwitchingAccounts` in Groups).
4. **Sharing honours the audience.** Use the fakes (`FakeRooms` or the module's own). A shares with B as Viewer or Editor. B opens it. A third user C gets a placeholder, never the content. A Viewer's edit is refused. Removing B stops new updates.
5. **Block / remove.** After A blocks or removes B, B gets nothing new, and nothing in B's UI tells B why.

Header comment: one line saying it is the module's two-user case, and where the matching server case lives, if there is one.

Add a matching server case to `backend-tests/` for every new user-data table. Use `trio()` and `share()` from `two-user.test.js`, and run `scripts/check-schema-invariants.sql` first.

---

## 3. Before the live session

### People and accounts
- **User 1:** the owner, on the owner's iPhone.
- **User 2:** the friend, on their own iPhone. They make their own account and sign in themselves. Nobody else ever types, sees or stores their password, Claude included. Claude only needs their username.
- **User 3 (strongly recommended):** a throwaway account for the "a stranger sees nothing" and "delete account" checks. It can live on either phone (sign out, sign in) or on the website. Don't run the delete-account step on User 2's real account.

### Devices and build
- Both phones run the **same TestFlight build**. Write down the build number in the results sheet.
- Both phones are on iOS with notifications allowed for Totality. Push is part of the test.
- Each person writes down their own recovery key somewhere safe before starting. Several steps sign out and back in.
- One computer has the website open (`app.usetotality.com`) for section 5.
- Run the session over a call or in the same room. Many steps are "User 1 does X, User 2 says what they see."

### Starting state
- User 1 and User 2 are **not** yet contacts, don't follow each other, and share no groups. If they already are, unfollow, remove the contact and leave the groups first. The invite steps need a clean start.
- Each user makes one obviously private item in every module before the session, so there is something to *not* see. Use a word that is easy to recognise: User 1 uses **"Marigold"** and User 2 uses **"Juniper"**. Examples: a Reader note titled "Marigold notes", a task "Marigold errand", a calendar event "Marigold dentist", a photo, a bookmark, a Health entry, a hike.

### Recording
Copy the sheet in section 8 into the module's issue, or into a new issue called "Live two-user test, build N". Mark each step **Pass**, **Fail** or **N/A (not built)**. For every Fail, write what each phone showed and take a screenshot from both phones.

Allow about **2½–3 hours** for a full run. It can be split by module across sessions. Start with section 4.1 (Account and contacts), because every later step needs it.

---

## 4. Live scripts, by module

Each block lists the **four required checks** (Private, Invite, Message, Shared) first, then that module's extra checks. "U1" is User 1 and "U2" is User 2.

### 4.1 Account, contacts and profile (run first)
1. **Private:** U2 searches for U1's username. U2 sees only U1's public profile (name, photo, bio, public posts) and nothing marked private.
2. **Invite:** U1 makes an invite (a link or by username). U2 accepts it, and both now show each other as contacts.
3. **Invite, a second time:** U2 tries the same invite again and is refused. U1 tries to redeem their own invite and is refused.
4. **Contact request:** U1 sends a request to U3. It stays pending until U3 accepts, and U1 can't accept it for U3.
5. **Key check:** U1 opens U2's contact and compares the safety words or code shown on each phone. They match. Marking U2 verified changes only U1's view.
6. **Home layout:** U1 rearranges Home tiles. U2's Home doesn't change.
7. **Contacts card:** U1 shares their contact card link. U2 opens it and sees only the username/handle, nothing else.

### 4.2 Messages
1. **Message:** U1 sends U2 a text. It arrives within seconds, and U2 gets a push alert that shows the sender and preview, as the push extension intends. U2 replies.
2. **Private:** U3 can't see that the conversation exists.
3. **Request gate:** With U2's "who can message me" set to *Friends*, U3 (not a friend) messages U2. It becomes a request with no message body showing until U2 accepts. Decline it: U3 still sees "waiting", and can't send a second request.
4. **Attachments:** U1 sends a photo, a video and a file. Each opens on U2's phone. Upload progress shows on U1's phone.
5. **"Once" photo (Snap-style):** U1 sends a once-only photo. U2 views it for 10 s, gets one replay, and then it's gone. U2 takes a screenshot during viewing, and U1 sees a screenshot notice. If U2 saves it in chat, check that it behaves as agreed.
6. **Edit and delete:** U1 edits a sent message, and U2 sees the edit. U1 deletes one, and it disappears for U2.
7. **Read receipts and typing:** U2 sees "typing" while U1 types, and U1 sees "read" after U2 opens the chat. Turn read receipts off on U2's phone, and U1 stops seeing them.
8. **Share into chat:** U1 shares a Social post, a calendar event, a Reader doc and a hike into the chat. Each shows as a card for U2. Forward the same cards to U3 without the underlying access: U3 sees a placeholder, not the content.
9. **Block:** U1 blocks U2. U2's next message doesn't arrive, U2 isn't told, and U2 can't start a new chat. Unblock and confirm messages flow again.
10. **Offline:** U2 turns on airplane mode, and U1 sends three messages. U2 turns airplane mode off, and all three arrive in order.
11. **Calls (if built):** U1 calls U2. It rings, including on the lock screen, connects with audio both ways, and hangs up cleanly on both phones.

### 4.3 Groups
1. **Invite:** U1 creates a group and invites U2 as Member. U2 accepts and sees the group pill on Home.
2. **Private:** U3 can't find the group, unless the public toggle is on. Turn it on, and U3 can now find it but can't read channels until joining.
3. **Message:** U1 posts in a channel. U2 gets it and can reply in a thread. The thread sheet shows on both phones.
4. **Shared:** U1 pins a message, and U2 sees the pin bar. U1 writes a Wiki page and a Group Doc. U2 opens both. As Member, U2 can edit only what the roles allow.
5. **Forum:** U2 posts a topic, U1 (admin) marks an answer, and U2 sees it marked. This is the disabled `live()` case, so un-disable it once it passes.
6. **Events:** U1 creates a group event. U2 sees it and can RSVP.
7. **Search:** U2 searches the group for a word U1 posted and finds it. U3 searching finds nothing.
8. **Roles:** U1 promotes U2 to admin, then demotes them. U2's powers change each time.
9. **Kick and leave:** U1 removes U2. The group leaves U2's Home, and U2 gets nothing new. Re-invite. U2 leaves on their own. The owner can't leave without handing over ownership (the sheet appears).
10. **Account switch:** U2 signs out, and U3 signs in on the same phone. No group names, cards or messages from U2 remain.
11. **Voice rooms and invite links:** N/A until PRs 365 and 366 are answered and built.

### 4.4 Social
1. **Follow:** U2 follows U1. If U1 is a private account, it's a request until U1 approves it.
2. **Public post:** U1 posts publicly. U2 and U3 both see it. Only U1 can delete it.
3. **Friends post:** U1 and U2 follow each other, so they are friends. U1 posts to Friends. U2 sees it, and U3 doesn't. Photos in it open on U2's phone.
4. **Close friends:** U1 adds U2 to Close friends and posts there. U2 sees it. U1 removes U2 and posts again. U2 doesn't see the new one.
5. **Unfollow:** U2 unfollows U1. New Friends posts stop reaching U2.
6. **Stories:** U1 posts two stories, one for Everyone and one for Close friends. U2 (close friend) sees both in order. U3 sees only the Everyone one.
7. **Repost:** U2 reposts U1's public post. U2's followers see "reposted by U2". Undo it, and the repost goes. U2 can't repost U1's Friends post.
8. **Profile:** U2 opens U1's profile. It uses the same glass card and grid as U2's own, shows only posts U2 is allowed to read, and shows the right counts.
9. **Follow lists:** with U1's lists set to private, U2 can't see who U1 follows.
10. **Mute:** U2 mutes U1. U1's posts leave U2's feed, and U1 isn't told.
11. **Block:** U1 blocks U2. U2 can no longer see U1's profile or public posts, and isn't told.
12. **Bluesky in For You:** U2's feed shows labelled Bluesky items. Hiding them affects only U2.

### 4.5 Mail
1. **Message:** U1 emails `U2@usetotality.com` from Totality Mail. It arrives in U2's inbox. U2 replies, and the reply arrives in U1's inbox.
2. **Private:** U2 can't see U1's mailbox, folders or connected Gmail/iCloud accounts in any way.
3. **Invite by mail:** U1 sends a calendar invite by email to U2. U2 sees the review-invite card and can accept it.
4. **Block sender:** U2 blocks U1's address. U1's next email doesn't reach U2's inbox.
5. **Gmail push (if set up):** mail to U1's Gmail shows up on U1's phone at once, and nothing shows up on U2's phone.

### 4.6 Calendar
1. **Private:** U2 never sees "Marigold dentist".
2. **Share:** U1 shares an event into chat with U2. U2 sees a card with the time and place and can add it to their own calendar.
3. **Invite:** U1 invites U2 to an event. U2 accepts, and U1 sees the RSVP.
4. **Edit after share:** U1 moves the event. Check U2's copy matches whatever the spec says should happen: it updates, or it stays as a separate copy.
5. **Google:** U1's Google Calendar events never appear for U2.

### 4.7 Tasks
1. **Private:** U2 never sees "Marigold errand".
2. **Shared list, Editor:** U1 shares a list with U2 as Editor. U2 accepts, adds a task and ticks one off. U1 sees both changes quickly, and pull-to-refresh works.
3. **Shared list, Viewer:** U1 changes U2 to Viewer. U2 can still see the list but can't edit it.
4. **Remove:** U1 removes U2. The list leaves U2's phone, and U2 gets no new changes.
5. **Reminders:** a task assigned or shared with a due time notifies only the person it should.

### 4.8 Reader (and Listen)
1. **Private:** U2 never sees "Marigold notes", the reading places or highlights.
2. **Shared doc:** U1 shares a doc with U2 as Editor. Both edit at once, and the changes merge. Switch U2 to Viewer: U2 can't edit.
3. **Share an item:** U1 shares a saved article/book into chat with U2. U2 opens it. U3 gets a placeholder.
4. **Copy:** U2 makes their own copy of the shared doc. U1's original doesn't change when U2 edits the copy.
5. **Drive:** U1's linked Drive folders never appear for U2.

### 4.9 Photos
1. **Private:** U2 never sees U1's photos or album names.
2. **Share:** U1 shares 3 photos with an album name to U2's username. U2 opens all three at full quality.
3. **Stranger:** the same share link or card sent to U3 opens nothing.
4. **Delete:** U1 deletes a shared photo. Check U2's copy matches what the spec says.

### 4.10 Hiking
1. **Private:** U2 never sees U1's hikes, imported trails or hiking groups.
2. **Share:** U1 shares a hike with a map image into chat. U2 sees the route card.
3. **Hiking group (if built):** U1 invites U2. U2 sees the shared hikes in that group only.

### 4.11 Health
1. **Private:** U2 never sees any of U1's Health data (book or vault).
2. **Share workout:** U1 shares a workout to Messages, and U2 sees the card. U1 shares one to Social (Friends), and U2 sees it while U3 doesn't.
3. **Apple Health:** nothing U2 does writes into U1's Apple Health.

### 4.12 Music
1. **Private:** U2 never sees U1's library or listening.
2. **Share:** U1 shares an Apple Music track and a YouTube track. U2 sees a playable preview card for each.

### 4.13 Web
1. **Private:** U2 never sees U1's bookmarks or history.
2. **Share:** U1 shares a page into chat, and U2 opens it.
3. **Blocking:** U1's content-blocking settings don't change U2's.

### 4.14 Weather, Clock, News
Isolation only. U1 adds a place, an alarm or world clock, and a news source. None of them appear for U2, including after U2 signs in on U1's phone (section 6).

### 4.15 Ask Totality (AI)
1. **No access to start:** on U2's new account, Ask can't read any module until U2 grants it.
2. **Grants are per account:** U1's grants don't apply to U2. U2 asks "what's on my calendar" with no grant, and Ask declines or asks for access.
3. **Approval:** U1 asks Ask to message U2. It stops for U1's approval before sending. Do the same for delete and post.
4. **Group tools:** in a shared group, Ask on U1's phone can't read channels U1 isn't in.

---

## 5. Website (app.usetotality.com)
1. U2 signs in on the website. They see only their own content, nothing of U1's.
2. U1 edits a shared Tasks list and a shared Reader doc on the website. U2 sees the change on their iPhone.
3. U1 sends a message from the website (if the web Messages spec is built). It arrives on U2's iPhone.
4. U2 signs out. Pressing back in the browser shows nothing cached.

---

## 6. Same phone, new account (run on both phones)
1. U1 signs out on U1's phone. U3 signs in on the same phone.
2. Visit every module. Nothing of U1's shows anywhere: Home tiles, the Home layout, caches, drafts, search, recent items, notifications, widgets, Ask history.
3. A push meant for U1 arriving now doesn't show U1's content on U3's session.
4. U3 signs out, and U1 signs back in with their recovery key. All of U1's content returns.

## 7. Account lifecycle (on U3, the throwaway)
1. U1 shares something with U3, and U3 opens it.
2. U3 exports their data. The export holds all of U3's content and nothing of U1's or U2's, apart from requests U3 was sent.
3. U3 deletes the account. U1's share to U3 disappears from U1's sharing list. U3's username can never be registered again (try it).

---

## 8. Results sheet (copy per run)

```
Live two-user test — build ____  date ____  U1: ____  U2: ____  U3: ____

| §    | Step                          | Result (Pass/Fail/N/A) | Notes / screenshot |
|------|-------------------------------|------------------------|--------------------|
| 4.1  | 1 Private profile             |                        |                    |
| 4.1  | 2 Invite accepted             |                        |                    |
| ...  | ...                           |                        |                    |
| 6    | Same-phone switch, U1 phone   |                        |                    |
| 6    | Same-phone switch, U2 phone   |                        |                    |
| 7    | Export / delete (U3)          |                        |                    |
```

For each Fail, open a bug with the build number, the step, what U1's phone showed, what U2's phone showed, and both screenshots. Leave out message contents and passwords.

## 9. After a pass
- The module's issue gets a "two-user test passed (build N)" comment, with the filled-in sheet.
- Any disabled live placeholder test, such as the Groups `live()` case, is turned on or replaced with a note saying when it passed.
- A module is done only when Layers A, B and C have all passed, along with the rest of the definition of done.
