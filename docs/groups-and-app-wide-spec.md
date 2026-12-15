# Groups, the Notion gaps, mentions and app-wide ideas (spec draft)

Status: draft for the owner, 2026-12-15. Asked for 2026-12-13 and 2026-12-14. Mockup: https://claude.ai/artifact/1H8qsiH6bfeUAjMYKkXmeJ. Nothing here is built until the owner has agreed to the spec and seen the mockup. Open decisions are at the end and on the issue.

## 0. Where the MVP stands

This comes from the code and the last walkthrough (TestFlight 33, plus PR 349). It isn't a device check. "Must" means needed before an MVP goes to people outside the friends group. "Later" means it can follow.

| Module | Works today | Missing or unverified | MVP |
|---|---|---|---|
| Home | Tiles S/M/L, pill bar, greeting, pull to refresh | Sparse tiles look empty. No in-app activity list (§3). | Must: the activity bell |
| Messages | E2EE chats, groups, photos, video, open-once photos, calls, channels, share cards | Two-user test needs the friend's account. A black open-once bubble was seen on the friend's phone (PR 349 hardens this). The NSE is not built, so push shows no preview. | Must: the two-user pass |
| Social | Native For You and Following, posts, stories, follow lists, profiles, Bluesky stopgap | No in-app likes/follows list (§3, the heart). | Must: the heart |
| Mail | username@usetotality.com, Gmail and iCloud, Gmail push | Real sends from outside accounts not confirmed on device | Must: a send check |
| Calendar | Day/Week/Month, Google Calendar, invites, Ask reading | The thin strip above the home indicator | Later |
| Tasks | Lists, rules, snooze, nag, shared lists | No board view (§4.1) | Later |
| Reader | Docs, PDFs, Drive, Listen, articles, shared docs and co-editing | Shared-doc key sync across devices is parked | Must: key sync |
| Photos | Encrypted library, albums, share to people | — | — |
| Music | Spotify and Apple Music, player | Spotify inside Totality still needs a device check | Later |
| News, Weather, Clock, Contacts, Web | Working | Week start (Sunday or Monday) is an open call | Later |
| Health | Apple Health, food diary, lifting log | USDA key (owner only), cardio UI, **no goal reminders** (§6) | Must: goal reminders |
| Hiking | Trails, recording, offline, share | — | — |
| Ask Totality | On-device agent, per-module grants, approvals | Model size choice | Later |
| Account and Notifications | Settings, appearance, notification switches, quiet hours | No in-app list | Must: §3 |
| Money | Hidden for now (2026-12-14) | — | Later |
| Website | app.usetotality.com, public site | Editing parity for the rest of the modules | Later |

The short list before an MVP: the two-user pass with the friend, the activity bell and heart, Health goal reminders, shared-doc key sync, an outside-mail send check, and a security audit (already planned after Social).

## 1. Groups

A group is a place several people share: a workplace, a family, a club. It has tabs along the top, "kinda like Slack". Inside a group are its chat channels (Discord-like), a forum, shared docs with permissions, a shared calendar, a wiki, and agents.

### 1.1 Shape on the phone
- **Group switcher.** A row of group pills at the top of Groups. Swipe sideways, or long-press for the list. Your groups and an add button live there. Groups is a new module with its own Home tile (unread count, next group event).
- **Inside a group**, tabs: Chat, Forum, Docs, Calendar, Wiki. One more tab, Agents, appears only when someone has turned an agent on.
- **Chat.** Channels in sections (Text, Voice). Unread dots, @mention counts and muted channels. Inside a channel: threads (replies in a side sheet, with a count on the message), pins (a bar at the top) and reactions. The composer is the Messages composer with `@` and `/`.
- **Voice rooms** use the calls we already have. Join and leave without ringing anyone. People inside are shown on the channel row.
- **Forum.** Topics with a title, tags and a body. Replies are threaded under the topic. A topic can be marked Answered, and Popular/New sorting is on a chip. It suits questions that shouldn't scroll away in chat.
- **Docs.** The group's Reader docs and Tasks lists, using the shared-room docs that already exist. Each doc has **access by role or person**: Can edit, Can comment, View only, No access. The default comes from the group, and a doc can be stricter.
- **Calendar.** One shared calendar per group. Your own Calendar can show it as a layer you turn on or off. Events can link a doc or a channel.
- **Wiki.** Nested pages in a tree. Each page is a Reader doc, with breadcrumbs and per-page access (inherits from the parent unless changed).
- **Search inside a group** covers channels, threads, forum, docs and wiki. It runs on the device over decrypted content, because the server can't read any of it.
- **Members and roles.** Owner, Admin, Member, Guest.
  - Guests see only the channels and docs they're added to.
  - Admins manage channels, roles and invites.
  - Only the owner can delete the group or hand it over.
- **Joining.** An invite link that can expire or be single-use. Or an invite to a username. Or (open decision D3) "anyone with an @company address", which needs a way to prove the address.
- **Leaving and removal.** Removing someone keeps what they wrote. Their access to new keys ends (Matrix key rotation on member removal).
- **Status and presence.** "In a meeting" comes from Calendar, "Focus" comes from Clock focus, and you can also set it by hand. You can switch presence off.
- **Export.** An owner or admin can export the group's docs and chat to a file on their device. It is decrypted on that device only.

### 1.2 How it's built (the non-negotiables)
- **A group is a Matrix space**, and every channel, forum, calendar and wiki is an E2EE room inside it. Messages, docs, events and pages are encrypted on the device. The server sees room IDs, member user IDs and timing. It doesn't see names, titles or text. Group and channel names live in encrypted state.
  - *Open decision D1:* public groups would need a readable name and description in Supabase, like public posts.
- **Supabase holds only the directory:** `groups`, `group_members` and `group_invites`.
  - Each table gets `owner_id`, `visibility`, RLS on and a mutation policy. `scripts/check-schema-invariants.sql` runs before the migration.
  - Invite links store a keyed hash of the code, never the code itself.
- **Modules never import each other.** Groups shows a doc through `ContentRef` + `ModuleRegistry`, and Reader renders it. The same goes for Tasks lists and Calendar events.
- **Labels are literal.** "Encrypted" appears only on things that are. Public forum topics (if D1 allows public groups) say "Public".

### 1.3 Agents that talk to each other
- **Each member's Ask Totality runs on their own phone** and starts with access to nothing, as today.
- **A group agent is a member's Ask, given a job in the group.** Examples: "find a time for the launch review", "collect everyone's status on Friday".
- **Agents talk through encrypted request/answer events in a group room.** Ana's Ask can ask Jordan's Ask "When are you free Thursday afternoon?".
  - Jordan's phone answers only from grants Jordan gave (for example, "free/busy only, this group").
  - Otherwise it shows Jordan a card: Allow once, Always for this group, Deny.
- **Outward actions stop for approval.** Sending, posting, paying and deleting always stop for the person whose account would do it, even when an agent asked.
- **Agents can't grant each other more.** Answers carry no more than what was granted, and everything an agent did is in each person's Ask activity log.
- **It costs nothing extra.** No server model is involved, because every agent runs on-device.

### 1.4 Cost and load (flagged, not decided)
- Matrix storage and bandwidth on the Oracle free server grow with groups.
- Voice rooms with many people may need a TURN relay. Calls today are one-to-one.
- **Not planned in:** SSO and audit logs. They need paid identity tooling or real server load. They're flagged for a workplace tier later.

## 2. @mentions everywhere
- **`@username` is the Totality username**, the same handle as Social.
  - It works in every text field: Reader docs, Tasks, Calendar notes, Messages, Mail, Groups chat, forum, wiki and comments.
  - `@` opens a picker with people first (contacts and group members), then docs, then dates ("@Friday" makes a reminder).
- **A mention is stored as a `ContentRef`** (person, doc or date), not as plain text, so renames don't break it.
- **A person you mention gets an activity item** (§3) and, if they allow it, a notification. In encrypted places, the mention goes inside the encrypted event. The server only learns that a push should be sent.
- **In Mail to outside addresses**, `@name` becomes the person's plain name. Nothing about Totality leaks to outside mail.

## 3. Activity: the Social heart and the Home bell
- **Today there is no in-app list.** NotificationHub only sends lock-screen alerts.
- **The Social heart** (top right of Social) lists likes, comments, follows, follow requests and mentions in posts. Items are grouped ("Ana and 3 others liked your post") with Today / This week sections.
- **The Home bell** (top right of Home) covers every module, not just Groups (owner, 2026-12-15).
  - Mentions, calendar invites, due and assigned tasks, comments on docs, mail you marked important, Health goals, Hiking challenges and group activity.
  - Filters: All, Mentions, then one per module.
- **Both are fed by NotificationHub sources.** The list is built on the device, read state syncs encrypted, and alerts and the list always agree.

## 4. The Notion gaps

### 4.1 Databases with views
- **A database is a Reader table.** Typed properties: text, number, select, date, person, checkbox, link.
- **It has saved views:** Table, Board, Gallery, Calendar, Timeline. Each view has filters, sort and group-by.
- **Tasks lists get a Board view** using the same view engine.
- **Groups use databases** for trackers: hiring, launches, inventory.
- *Deliberately left out:* formulas and rollups. They fight the calm design.

### 4.2 The rest
- **Team wiki:** see §1.1. The example is a "File naming" page in How we work. Leave HR pages like time off out of the examples (owner, 2026-12-15).
- **Workspace Q&A.** Ask answers from the group's docs that you can open. Every claim links to its source passage, and it says "I couldn't find this" rather than guessing.
- **Web clipper.** A share extension (new app target): Save to Reader as a clean article, or send to Tasks or a group channel.
- **Forms.** A form made from a database's properties. Responses become rows. Group members fill it in-app. A public form link (D6) would be a page on the website that writes to a Supabase table, so it can't be end-to-end encrypted and would say so.
- **Buttons and simple automations.** Examples: "When Status becomes Done, post in #launch", "Every Friday 4 pm, ask for status". Anything outward shows the approval card to the person whose account acts. They run on the device of whoever owns the automation.
- **Synced blocks.** A block that appears in several docs and edits everywhere at once. It's stored once and referenced by `ContentRef`.
- **Publish a doc as a web page.** The same path as Articles, but for any doc. It shows a "Public on the web" label and can be unpublished.

## 5. App-wide ideas
- **Command bar.** Pull down on Home, or use the keyboard shortcut on the website. It jumps to anything, makes a task/event/note, or asks Ask. Ranking runs on the device.
- **Daily brief.** A morning summary with today's events, tasks due, unread mentions, weather and the Health goal. You open it from a Home tile or an optional 7 am notification. It never replaces Home (owner asked 2026-12-15).
- **Snooze or remind on any item.** Mail, posts, docs, messages. A ContentRef plus a time comes back in the bell and as a notification.
- **Linked items on every item.** A "Linked" section (backlinks across modules via ContentRef). Reader already has backlinks; this extends them everywhere.
- **Widgets, Lock Screen and Live Activities.**
  - A Home Screen widget for every module, in small and medium, plus large where it helps (owner, 2026-12-15). Tapping one opens that item, and widgets never hold text fields.
  - Each widget has a "Show content" switch, so it can show only a count, and can hide its content while the phone is locked.
  - A Live Activity for a running workout, a hike, a timer or a voice room.
  - Widgets read a small encrypted snapshot the app writes to the app group.
- **Siri and Shortcuts.** App Intents: add a task, log food, start a workout, send to a chat (stops for approval), open a group.
- **Share sheet into Totality.** The same extension as the web clipper.
- **Templates beyond Reader.** Workout templates (Health) and trip templates (Hiking plus Calendar plus a packing list in Tasks).
- **Places.** A saved place (home, gym, office, trailhead) used by Weather, Calendar travel time, Hiking and Tasks reminders.
- **Privacy dashboard.** In Account. What each module stores and where (device, encrypted cloud, public). What Ask has access to. Which outside accounts are linked. Each line has an off switch.
- **Offline mode.** Sends, posts and edits made offline go into a visible queue ("3 waiting to send") and go out when you're back online. Nothing is lost, and nothing is sent twice.

## 6. Health goal reminders
- **None exist today.** Health has no NotificationHub source.
- **An evening reminder** at a chosen time (default 8 pm) only when a goal isn't met. Examples: "450 kcal left today", "No workout yet, 3 of 4 this week".
  - It's planned on the device.
  - It's refreshed when you log food or a workout, and by HealthKit background delivery.
  - It's cancelled the moment the goal is met.
- **The Notifications page** gets a Health section: Calorie goal, Protein goal, Workout goal, Steps goal, with a time and an on/off switch for each.

## 6b. Hiking, made a game (owner asked 2026-12-15: "ranked, competitions, trail leaderboards")
- **Ranked seasons.** Opt-in, off by default. Tiers from Trailhead to Switchback, Ridge, Summit and Peak, three steps each.
  - Points come from distance, elevation and new trails, weighted by difficulty.
  - Repeating the same loop earns less each time.
  - A season lasts about three months and resets you one tier lower.
- **Trail leaderboards** on popular trails.
  - Fastest up a timed climb, this season. No "most visits" or "trail regular": they show who goes where and how often, which is too close to doxxing (owner, 2026-12-15).
  - Boards show times without dates, and update a day later, so nobody can tell when someone was on a trail.
  - Filter to everyone, people you follow, or a group.
- **Challenges.** Monthly ones anyone can join (for example 10,000 ft in December). Group vs group (uses Groups), trail lists ("Five Flatirons") and streaks. Anyone can start one for friends or a group.
- **Friends board.** Elevation, distance, hikes or streak for the people you follow.
- **Badges.** Firsts, streaks and trail lists, drawn as quiet ink icons. Unearned ones show progress.
- **Finish screen.** Personal bests, points and challenge progress. Posting to Social stays your choice.
- **Privacy.**
  - A board stores only the result (time, distance, trail ID, date) in a Supabase table with `owner_id`, `visibility` and RLS. The route stays encrypted.
  - Start and end are trimmed (0.25 mi by default) so a home area never shows.
  - Who sees your times: Everyone, Following or Only me.
- **Fair play.**
  - Only hikes recorded in Totality count, not imported GPX.
  - Impossible walking speeds and gaps in the GPS track keep a time off the boards.
  - Anyone can flag a time for review. Speed checks run on the device before upload, and again on the server.
- **Cost.** Boards are small rows. No paid service is needed.
- **Open:** keep "Fastest up" (it invites rushing on steep trails), or only distance and elevation? Ranked open to everyone, or only following and groups at first?

## 8. Review fixes and what still needs a mockup (Codex + Antigravity, 2026-12-15)

Already fixed in the mockup:
- One bell only, on Home. Groups has a ⋯ menu for Members, Settings, Automations and Ask.
- A list of all groups, and + Channel.
- Voice rooms need an explicit Join, and show mute state.
- Threads have Close and Send.
- Doc access chips always say who has access, a person's setting wins over their role, and admin-only docs are hidden from members.
- The agent permission card says whose phone it's on and exactly what "always" shares.
- Publish shows Private until you publish, with a preview of what goes public, synced blocks included.
- The share sheet never posts on Save, and a channel post is previewed first.
- The command bar opens from a search button, because pull-down already refreshes.
- The offline banner opens an app-wide outbox, and items can be cancelled.
- The privacy dashboard separates outside services (Gmail, Drive, Spotify) from encrypted data, and lists group grants.
- Hiking: Don't post replaces Keep private, a hike can be left off boards, the board can be All-time or This season, and times can be flagged.
- Health reminder copy matches the settings.

Still to mock up before each feature is built (empty, loading and error states included):

**Groups: switcher and creating**
- No groups yet: create or join
- Full group list (reorder, mute, leave)
- Groups Home tile
- Template preview before Create, then “Invite people now”
- Creating… / failed, retry
- Removed from a group, or group deleted
- Website: group rail

**Groups: channels and threads**
- Empty group and empty channel
- New channel and channel settings (mute, guests, delete)
- Message menu: reply in thread, react, pin, edit, delete
- Composer with @, /, attachments
- All pins, and all threads
- Sending, failed, retry; waiting for keys
- Website: channel list + message pane

**Groups: forum**
- Topic page with replies and Mark answered
- New topic (title, tags, body)
- Tag filter and empty results
- Delete or lock topic
- Website: list + topic side by side

**Groups: docs, calendar, wiki**
- + New (doc, table, list, upload)
- Add a person, role default, restore inherited access
- No access / request access
- Event detail with RSVP, new event form
- Group layer in your own Calendar
- Wiki tree with add/move page, page access
- Website versions of each

**Groups: agents**
- Turning agents on; where the Agents tab appears
- Starting a job (what to do, who, when)
- Requester's view and Priya's view as two phones
- Ana approving the invite before it sends
- Standing grants list with revoke
- No free time found, someone offline, declined

**Groups: members, voice, search**
- Invite link options (expiry, single use, role), revoke
- Invite received: accept or decline; expired link
- Member detail: role, guest allowlist, remove
- Leave, hand over, delete group confirmations
- Export: progress and the decrypted-file warning
- Voice: mic permission, reconnecting, room full, mini-bar while browsing
- Search: recent searches, no results, indexing progress

**@mentions**
- Picker in Messages, Tasks, Calendar, Mail, comments
- Tapping a mention (profile, doc, reminder)
- Mentioning someone who can't open the doc
- Outside mail: @name becomes a plain name
- No matches
- Website: popover

**Home bell and Social heart**
- Home and Social top bars with the badge
- All caught up, loading, empty filter
- Item whose source was deleted or access lost
- Follow requests list (approve, decline)
- Website: bell popover

**Databases, forms, automations**
- Gallery, Calendar and Timeline views
- Row editor for every property type
- Filter, sort, group, manage properties, save view
- Form builder and form share (group vs public)
- Form sent, errors, closed form
- Rule builder, run history, failed runs
- Website: wide table and board

**Synced blocks and publish**
- Making a synced block, inserting one
- “Also in 3 docs” list, unlink, delete everywhere
- Preview of the public page, published state with copy link and unpublish
- The public web page itself

**Ask with sources**
- First run with no sources, choosing what it may read
- Tapping a source opens the passage
- Thinking, model loading, model unavailable
- Website: how Ask works there

**Share sheet, command bar, brief**
- iOS share sheet with Totality, channel picker and post preview
- Couldn't read this page: save the link instead
- Command bar: recent items, no results, quick-create details
- Daily brief tile and its settings
- Website: ⌘K overlay

**Snooze, linked items, offline**
- Where Remind me lives in Mail, Messages, posts, docs
- Pick a time, snoozed list, reminder arriving
- Linked: empty, add link, item gone
- App-wide outbox from the offline banner: cancel, retry, conflicts

**Widgets, Live Activities, Siri**
- Count-only and hidden-while-locked versions
- Large widgets; widget settings (which list, which group)
- Signed out / open Totality to unlock
- Hike and timer Live Activities, Dynamic Island
- Siri confirmation for Send to a chat, errors

**Templates, places, privacy**
- Trip template review before it creates things
- Make and edit templates
- Add a place: map, radius, location permission
- Privacy drill-downs, disconnect an account, key backup status

**Ranked Hiking**
- Turning ranked on: what's shared, the trim, the delay
- Trails and Record tabs in the new layout
- Challenge detail, join, start one, group vs group
- Flag a time, and “not counted” explanations
- Season end summary; empty boards

**Health reminders**
- Editing time and threshold per goal
- HealthKit and notification permission
- Where a reminder opens (log dinner, start workout)
- No goals set yet

## 7. Suggested order (after the MVP list in §0)
1. Activity bell and heart, and Health reminders. These are small and on the MVP list.
2. @mentions (the picker, ContentRef storage, and activity items).
3. Groups core: space, channels, threads, pins, roles, invites, Docs tab.
4. Forum, Calendar tab, Wiki, voice rooms.
5. Databases and views (Tasks Board first), then forms and automations.
6. Agents in groups.
7. App-wide items, each as its own small PR.

## Open decisions (also on the issue)
- **D1:** Can a group be public (readable name, open forum), or are groups always private and invite-only?
- **D2:** Groups as a new module with its own tile, or a tab inside Messages?
- **D3:** Joining by email domain. Totality sends no sign-in email, so proving an @company address needs a rule change, or we drop domain join and use links only.
- **D4:** A size limit for groups? Matrix E2EE rooms get slow past a few hundred people.
- **D5:** Voice rooms with more than a few people may need a TURN relay, which may cost money. Cap them at 8 for now?
- **D6:** Public form links mean unencrypted responses in Supabase. Allow, labelled "Not encrypted", or members-only forms?
- **D7:** Should agents in a group answer one another automatically from standing grants, or always ask the person each time?
- **D8:** Presence on or off by default.
