# Step 2: Ask Totality fixes

## SPEC

**Goal.** Let people ask about their own content and review actions from Ask or the module they are using. Finish the tool set before retraining the planner. This follows the crosscheck and precedes the two-user check (docs/checks/README.md:5–9, H:45–66, R:7–11).

### What "working" means (pass targets)

| Check | Target |
|---|---|
| Access | A fresh account reads zero items. Off blocks even a selected item. Allow once reads that item for one answer and grants no action. Keep eligible answers sealed. Check Journal, Apple Health and each outside mailbox separately (F:7–9,176,197). |
| Intent | A hostile instruction in any read source adds zero actions, destinations or recipients. A question alone produces no proposal. Ask resolves ambiguous targets with the person. Show why each step exists (F:87,175,184, H:129–135). |
| Approval | Each send, post, payment, deletion, share, invite or visible shared edit stops for its own review every time. Show the actual audience, content and consequences. Money stays read-only. Only reversible inward steps can share approval. Undo restores them for five seconds. Roll back partial failure (F:7,90,179, H:126). |
| Groups | Start with no sources. Check current access for every answer and citation. Only a standing grant for this group permits automatic free/busy replies. Send only busy intervals inside the requested window. Individual revocation and Turn everything off both work (docs/standing-rules.md:48–54, G:107–114,121–130). |
| Everyday use | Check every agreed read and action below in main and in-module Ask. Reopen at the latest message. Match the preview to the saved result, activity and receipt. Keep missed reviews reachable. Dictation stays local and editable. Review the exact web query and provider before transmission (F:91–98,177–184). |
| Planner | Compare names and argument order with v1. Score valid JSON, exact plans, intent, clarification and hostile cases separately. Record iPhone time and memory. No benchmark executes an action (F:88,196,279–287). |

### In scope

The 16 modules, eight additions, B15 and B27 (H:51–66). Include guided plans, the app bridge, Groups jobs and cited answers, and the plan adapter. Recheck X23–24, X47–60 and X75–76 against this checkout (X:45–46,90–103,128–129,167–175).

### Out of scope

New product ideas, hosted inference, website inference, live deployments and the full two-user sweep. Keep private answers and approvals on the phone (F:9,175, G:132–133). This pass records evidence only.

### Method, step by step

1. Compare decisions and approved frames with current reads, planning, resolution, approval, execution and Undo. Count a manual module control separately from an Ask tool.
2. Compare every v1 split with the prompt and generated grammar. Separate missing data from missing actions.
3. The owner approves the marked list before work starts. Resolve owner tags first. Review any new screen in a mockup (docs/checks/README.md:24–30).
4. After approval, test Off, once, Read, Act and revocation. Repeat with conflicting names, stale items, hostile text, denied permissions, failure and cancellation. Use two accounts for sharing. Check empty, loading, error and recovery states. Run security review and local tests for each batch (H:143–149).
5. Freeze the implemented schema, retrain and rerun the local evaluation. Repeat the failed scenarios on device (R:7–11, F:196).

### Done when

Every approved item is merged or blocked with a reason. Record pass results, remaining misses and the evaluated schema. List anything untested and why. A build tag still needs list approval (docs/checks/README.md:24–30).

## FINDINGS

Evidence is from the local checkout. **Necessary** identifies a gap or required check. **Unnecessary: disregard** rules out duplicate or excluded work.

**Citation key.** Numbers after each key are file lines.

- Under `~/Development/totality/.claude/`, F = `ask-totality-features.md`, H = `handoff-ask-totality.md`, V = `mock/ask-totality-v2.html` (approval H:119–121), G = `mockups/step6/all/agents.html`.
- Under `~/.claude/projects/-Users-mckayclemens-Development-totality/memory/`, M = `ask-totality-agent.md`, R = `ask-retrain-after-group-tools.md`, D = `groups-decisions.md`, S = `groups-spec-next.md`.
- X = `docs/checks/crosscheck-findings.md`. B = `App/Totality/AppAIToolBridge.swift`. K = `Sources/TotalityAI/Model/AIModels.swift`. P = `Sources/TotalityAI/Model/AIPlanner.swift`.
- Swift basenames below are in `Sources/TotalityAI/Model` or `Views`. Group files are in `Sources/TotalityGroups/Model` or `Views`. GA = `Model/GroupsModel+Agents.swift`, GV = `Views/GroupAgentsView.swift`, QA = `Model/GroupsModel+Ask.swift`, QV = `Views/GroupAskView.swift` under TotalityGroups.

### Access, intent and review

| ID | Agreed | Current evidence | Decision and user benefit |
|---|---|---|---|
| A1 | Reopen at the newest message (M:12,16, H:73, F:98). | AIHomeView.swift:60–62,96–139 has a bottom anchor and scrolls again as history loads. The report predates this code. | **Necessary** [build] Verify cold and warm opens with long history and streaming so readers resume in place. No current reproduction. |
| A2 | Only the person's instruction can initiate each step (CLAUDE.md:11, F:87,184). | P:124–150 accepts substrings such as “email” for drafting and “add” for events. AIEngine.swift:264–276 passes context to planning and falls back even on an empty plan. AIStepResolver.swift:22–29 checks the whole request for each step. AIModel.swift:578–599,769–786 checks validity and destination grants. | **Necessary** [build] Require independent intent for each step so “add a task from this email” cannot authorize a source-requested draft. This is a guard gap, not evidence of an automatic send. |
| A3 | Explain ignored instructions and each proposed change (V:647–650, F:184). | AIHomeView.swift:332–340,425–426,489–490 shows sources, a card reason and the first plan reason. AIStepResolver.swift:22–27 skips disallowed steps without reporting them. | **Necessary** [build] Show what was ignored and why each remaining step appeared. |
| A4 | Ask which matching item the person meant (V:401–405, H:129–130). | AIStepResolver.swift:302–321 returns a plausible model ID before collecting other matches. A clarification adds a note and processing continues at lines 22–28. | **Necessary** [build] Resolve ties before offering a change to the wrong meeting or task. |
| A5 | Single and grouped inward approvals get five-second Undo (H:70, V:415–418,430). | AIModel.swift:499–505 creates a plan only for multiple steps. Lines 598–605 keep only the single result text. Lines 783–789 retain plan reversal data. AIHomeView.swift:514–530 offers plan Undo. | **Necessary** [build] Let someone reverse one accidental change too. |
| A6 | Bound calls, pending proposals and sends. Suppress duplicates (F:100). | P:64–72 caps parsed steps at six. AIModel.swift:579–597,769–782 guards concurrent approvals by ID. These checks do not set aggregate limits. | **Necessary** [owner: question] Set the missing limits so repeated prompts cannot flood review. |
| A7 | Off and revoked access must hold throughout a plan (F:7,176). | AIModel.swift:492–498,773–787 checks proposal permissions before the loop. Each awaited step can yield. There is no fresh grant check inside the loop. | **Necessary** [build] Stop remaining steps when permission is withdrawn mid-plan. |
| A8 | Preserve the actual selected item and support in-module work (F:13,91,96,177, V:474–484). | AIModel.swift:543–575 sends one item and empty context. K:222–224 allows cross-module creation only for tasks, events and notes. AIHomeView.swift:253–254 offers schedule and other-task questions on this path. | **Necessary** [owner: question] Define when to request wider context so a single item never stands in for a whole schedule or list. Keep once read-only. |
| A9 | Show source failure and retry (F:97, V:656–658). | AIModel.swift:460–475 turns listing errors into empty arrays. Its selected-item path distinguishes errors at lines 545–558. | **Necessary** [build] Distinguish a failed read from an empty inbox or calendar. |
| A10 | Show accessible sources and outcomes in Activity (F:95,183, V:567–575). | AIActivityView.swift:215–216 requires a source link. B:343–351 supplies one for Mail. B:362–369,397–405,412–419 omit it for general Tasks, Messages and People. | **Necessary** [build] Let people inspect the underlying item with current access checks. |

### Module reads and actions

| ID | Agreed | Current evidence | Decision and user benefit |
|---|---|---|---|
| A11 · X47 | Brief from five granted sources (F:82, X:90). | AIBrief.swift:18–33 caps Calendar, Tasks and Weather at eight rows. AIEngine.swift:307–316 can add a model-generated Mail/Messages note when context exists. | **Necessary** [owner: question] Decide which messages earn a row so commitments remain visible without the optional note. |
| A12 · X48 | Search mail, unread threads and attachments by sender, date or topic (F:17–18,24, V:459–463). | B:108–128 reads exact mail or up to eight thread excerpts. B:332–353 gives the latest 280 characters without unread state or attachment fields. | **Necessary** [build] Find a permit or catch up on unread mail within opted-in accounts. |
| A13 | Review the sender account and reply in the right thread (F:19–20, V:439–440). | AIStepResolver.swift:363–383 sets address and subject. B:482–487 builds a fresh draft for both paths without passing the reply ID or sending account. | **Necessary** [build] Bind approval to the displayed mailbox and conversation. |
| A14 · X48 | Read recent conversations and unread messages. Exclude unopened once media (F:25–26). | B:167–173 excludes once notices from selected text. B:396–406 returns one last message per chat. | **Necessary** [build] Summarize the actual unread exchange while preserving the exclusion. |
| A15 | Draft new and in-thread direct or group messages (F:27, V:437–438,466–471). | AIStepResolver.swift:56–78 requires a named existing chat. B:171–173 puts the chat ID in the reference and the message ID in the selection. The resolver uses the item ID. B:488–492 sends to a chat ID. | **Necessary** [owner: mockup] Review the real chat or a new recipient before sending from a selection. |
| A16 | Extract distinct commitments from mail or chat into tasks and events (F:23,28,34,62). | P:50–54 passes titles and details without item bodies. AIStepResolver.swift:79–94,118–130 can replace extracted titles with the source title or request. | **Necessary** [build] Preserve separate commitments and relevant details without copying instructions from the source. |
| A17 | Read events by range and find reliable free time (F:29,181). | B:292–308 scans 14 days and skips linked entries. AIModel.swift:463 limits results to 25. AIFindTime.swift:35–60 checks only supplied events. | **Necessary** [build] Check the requested window completely before calling a slot free. |
| A18 | Add reminders and review attendee changes separately (F:30–32, V:445–446). | B:517–539 creates by title and start, moves or deletes. K:214–219 treats all creates and moves as inward. P:35–39 has no reminder or attendee argument. | **Necessary** [owner: mockup] Preview reminder timing and any guest notification before it goes out. |
| A19 | Use explicitly shared availability and approve an invitation separately (F:85,181, V:616–629). | AIFindTime.swift:4–6 and AIEngine.swift:356–380 use personal events and an optional chat request. GA:212–233 handles a separate group job. | **Necessary** [build] Turn a confirmed overlap into a reviewed invitation without asking again for known availability. |
| A20 · X49 | Read completed, active, Today and overdue tasks by list. Split work into a chosen list, move and snooze tasks (F:33–35, V:481–484). | B:354–369 filters completed items and omits lists. B:493–516 creates in Inbox, completes or reschedules. P:130 recognizes snooze as rescheduling. | **Necessary** [owner: mockup] Show the destination for a batch or move and distinguish finished work. |
| A21 | Search Reader documents, excerpts, highlights and progress. Summarize the selected chapter or article (F:37–38, V:487–490). | B:141–157,371–391 lists files and notes with empty ordinary bodies. Sources/TotalityReader/Views/ReaderModel.swift:514–528 returns a listening passage, PDF excerpt or text prefix capped at 1,400 characters. | **Necessary** [build] Ground answers in the requested passage and reading position. |
| A22 | Draft and save a document as well as a note (M:8, F:40). | P:38 and B:540–544 offer only a new note. | **Necessary** [owner: mockup] Let the person check document type and destination before saving. |
| A23 · X50 | Share a Reader document in Messages and propose shared edits (F:42,90, V:447–454). | B:488–492,540–544 sends text or saves a note. K:176–196 has neither action. | **Necessary** [owner: mockup] Confirm file, access, audience and exact edits. V covers example reviews. The selection and permission flow remains open (X:93). |
| A24 · X51 | Search photo date, place, album and type. Read the selected item's metadata and find candidates (F:43–44,91, V:499–503). | B:191–196,454–460 has no exact photo case and returns counts. | **Necessary** [build] Find the right pictures before drafting a share. |
| A25 · X51 | Share chosen photos to chat or Social (F:46, X:94). | B:488–492,571–578 sends text without attachments. | **Necessary** [owner: mockup] Check each image and the final audience together. |
| A26 | Summarize For You, Following, own posts and reply threads (F:48, V:493–496). | B:284–287,427–428 maps individual posts. Sources/TotalitySocial/SocialModel.swift:797–802 filters general results to public posts. | **Necessary** [build] Answer about the requested feed and visible replies under existing audience restrictions. |
| A27 · X52 | Draft a reply as well as a new post (F:49). | AIStepResolver.swift:203–218 and B:571–578 set audience and body without a parent. | **Necessary** [owner: mockup] Show which post will receive the reply. |
| A28 · X53 | Read tracks, albums, podcasts, playlists and playback state. Play now or queue (F:50–51). | B:273–278,423–424,566–570 exposes catalog tracks and Play Next. P:110 maps play to queue. | **Necessary** [owner: mockup] Confirm immediate playback separately from adding to the queue. |
| A29 · X54 | Read hourly and ten-day forecasts, alerts and selected days for saved or current places (F:53–54,91). | B:161–166,255–265,394–395 uses current conditions by place. | **Necessary** [build] Match the forecast to a planned event or hike. |
| A30 · X55 | Read individual clocks, alarms, timers and sleep schedules. Toggle alarms and start presets (F:55–56,91). | B:434–453 lists cities, alarms and a timer count. B:545–565 creates alarms and starts durations. No exact Clock case at B:181–196. | **Necessary** [owner: mockup] Review an existing alarm or preset before changing it. |
| A31 · X56 | Read contact addresses, numbers, handle, birthday and last contact (F:57–58, V:421). | B:174–177,407–420 takes first contact values. B:461–466 gives aggregate call counts. | **Necessary** [build] Identify the right person and when they last spoke using only granted sources. |
| A32 · X56 | Propose starting a voice call (F:60). | K:97–114,176–196 lists Calls as read-only and has no call action. | **Necessary** [owner: mockup] Verify the number and require a call tap. |
| A33 · X57 | Read nearby and saved trails, route, stats and selected trail (F:61–62,91, V:420). | B:178–180,268–272,421–422 reads recorded hikes. | **Necessary** [build] Plan a new trail with weather, time and gear. |
| A34 | Read subscribed topics, saved stories and selected articles. Save an article to Reader or make a task (F:64–65, V:426). | Sources/TotalityNews/NewsModel.swift:325–328 returns today's stories. B:279–282,425–426 reads summaries. B:493–500,540–544 creates generic tasks and notes. | **Necessary** [owner: mockup] Find saved reporting and preview a Reader copy with its source. |
| A35 · X58 | Save a bookmark with approval and Undo (F:68). | B:429–433 reads bookmarks. K:176–196 and B:604–644 omit creation and reversal. | **Necessary** [build] Keep the approved page directly from Ask. |
| A36 · X59 | Read Totality workouts, routines, food, goals, progress and eligible selections independently of Apple Health (F:69–70,91,176, V:505–508). | B:158–160,234–252,392–393 returns only the separately enabled Apple Health summary. | **Necessary** [build] Review a routine without granting Apple Health access. |
| A37 · X60 | Log workouts or food and adjust goals with Undo (F:71, V:431–436). | K:176–196 and B:604–644 have no Health write or reversal. V shows one workout set. | **Necessary** [owner: mockup] Review quantities, units and goal changes beyond that example. |
| A38 | Money becomes a read-only source when ready (F:73–74, V:425,443–444). | K:97–114 omits Money. B:454–470 ends without a Money source. | **Necessary** [owner: question] Confirm data readiness before offering balance, transaction and spending answers. Keep payments unavailable. |

### Schedules, follow-ups and guided plans

| ID | Agreed | Current evidence | Decision and user benefit |
|---|---|---|---|
| A39 | Schedule a one-time Mail reply or repeating message for review (F:83,180, V:599–609). | AIEngine.swift:556–560 scopes scheduling to Messages. AIStepResolver.swift:219–242 interprets “every” as weekly. AIModel.swift:617–629 always builds a message template. | **Necessary** [build] Keep Mail replies in Mail and ask for clarification on unsupported intervals. |
| A40 | Keep missed reviews with original times and approve each occurrence (F:180). | AISchedule.swift:17–38 returns only the latest week and advances in fixed seven-day seconds. AIModel.swift:666–677 marks it handled before checking permission or validity. | **Necessary** [build] Preserve missed reviews across gaps and clock changes without sending or reviving revoked access. |
| A41 | Needs review and a notification link to the exact occurrence (V:586–598). | AIUpcomingView.swift:19–29 lists schedules and watches. AIModel.swift:681–682,708 puts due cards in chat and drops finished schedules. Sources/TotalityAI/Services/SystemAIReminders.swift:27 supplies an ID. App/Totality/NotificationsSetup.swift:87–88 ignores it. | **Necessary** [build] Let a tap reach the intended draft when several are due. |
| A42 | Watch the correct Mail thread and report the condition accurately (F:84,180, V:610–615). | B:112–118 returns a message reference. AIStepResolver.swift:254–266 copies its ID. B:596–601 requires a conversation UUID. AIModel.swift:695–705 stores noReply even when the check returns nil. | **Necessary** [build] Resolve the thread and keep an unknown result distinct from a confirmed missing reply. |
| A43 | Keep all requested steps through clarification (H:129–133, V:401–414). | AIStepResolver.swift:22–24 stops at a choice. AIModel.swift:503–506 hides choices when another proposal exists. Lines 890–904 promote just the chosen action. | **Necessary** [build] Resume the whole request after a choice so earlier or later steps are not lost. |
| A44 | Review the exact deletion and its effects (F:7,32, V:445–446,659–661). | AIStepResolver.swift:390–404 captures the old time for moves only. B:524–539 checks an expected time on moves and deletes by ID alone. | **Necessary** [build] Refuse a stale deletion and show the changed occurrence before fresh approval. |
| A45 | In-module sheets open halfway with Expand and swipe-up (F:177, V:662–666). | App/Totality/RootView.swift:1339–1354 sets medium and large detents for context. AIHomeView.swift:196–207 lists Upcoming, Activity and Model controls without Expand. | **Necessary** [build] Provide the approved tap target alongside dragging. |
| A46 | Only offer actions the selected module can propose (F:92,97). | K:97–114 enables Act for Photos, Health, People, Hiking, News and Web. K:198–209 maps no action to those modules. | **Necessary** [owner: question] Decide which source-only modules need Act after the tools land so the switch has a clear effect. |

### Groups and Ask with sources

The mockup covers two jobs and local cited answers (G:101–130, S:18,26,73). The group UI already starts both jobs (GV:52–59). These findings distinguish its controls from requests made through the main planner.

| ID | Agreed | Current evidence | Decision and user benefit |
|---|---|---|---|
| A47 | Ask agents to find a time with chosen people and optionally include personal availability (G:103–108, R:7–11). | GA:72–102,178–235,244–261 handles request, once/always/deny, status, skip, cancel, overlap and invite. P:23–39 has no group job step. | **Necessary** [build] Run decision (Claude, 2026-12-19, under the owner's instruction to add the missing Groups Ask tools): planner tool `find_group_time(group, people, when)` opens the group's find-a-time job pre-filled for review. Nothing is sent until the person taps Send there. The audience question stays with X2/A51. |
| A48 | Request a written update and review a one-time reply (G:113–114, R:7–11). | GA:112–166 supports request, cancel, reply and decline. P:23–39 offers none as group tools. | **Necessary** [build] Run decision: planner tool `request_group_update(group, person, text)` opens the update request pre-filled for review. The delivery question stays with X1/A50. |
| A49 | Ask about chosen workspace sources with citations (S:26, G:121–124). | QA:53–106 opens docs, Wiki and chat. AIModel+Sources.swift:7–43 ranks and cites passages independently of P:23–39. | **Necessary** [build] Run decision: planner tool `ask_group_sources(group, question)` opens the group's Ask-with-sources chooser with the question filled in. A group name grants no read access; the person still picks the sources. |
| A50 · X1 | Only the requester receives a written update (G:113–114, X:13). | UpdateJobViews.swift:34 warns that members can read it. GA:140–153,311–316 posts to the calendar room. | **Necessary** [owner: question] Choose private delivery so one person's update stays with its intended reader. |
| A51 · X2 | Invite the chosen participants (G:108, X:14). | GV:536–549 names counted guests but discloses a group-wide event. GA:223–235 writes to the group calendar and records the original recipient list. | **Necessary** [owner: question] Set the invitation audience and match the receipt to it, including skipped guests. |
| A52 · X73 | Distinguish offline, declined and failed recipients. Review a retry and keep other replies (G:116–119). | GV:496–529,558–569 offers waiting, skip, participant edits and cancellation. GroupAgents.swift:136–149 tracks replies and declines without a delivery failure state. | **Necessary** [owner: question] Define evidence of failure before offering a targeted retry. Silence alone proves nothing. |
| A53 · X74 | Edit a proposed invite before sending (G:108). | GV:538–553 offers send or decline. Lines 598–602 edit the search. | **Necessary** [owner: mockup] Show what can change without polling the group again. |
| A54 · X23 | Default to This chat and offer Just once (G:122,133, X:45,167). | QA:25–32 clears one-time picks on use. QV:223,311–317 uses the duration picker. | **Unnecessary: disregard** [build] The requested choice already exists. |
| A55 · X24 | Report lost sources and rerun with remaining sources (G:130, X:46,167). | QA:35–44 checks the set. QV:206–214,245–246,332–343,403–416 offers a rerun and checks access before opening a citation. | **Unnecessary: disregard** [build] The missing-source recovery is present. |
| A56 · X25 | Offer documents the person can open (G:121–122, docs/groups-docs-design.md:25). | QA:57,87 requires a level above zero. View only is zero. | **Necessary** [owner: question] Resolve eligibility before extending Ask to view-only readers. |
| A57 · X75 | Preserve the question and offer Open model settings (G:128, X:128,172). | QV:128–140,215–220,249–250 keeps the question and offers retry only. AIHomeView.swift:207 has the model route in Ask. | **Necessary** [build] Open settings through the app and return to the question without retyping. |
| A58 · X76 | Offer more sources or a follow-up when evidence is missing (G:129, X:129,167). | QV:119–127,188–201,251–252 has a distinct empty result, source chooser and follow-up field. | **Unnecessary: disregard** [build] A second empty-result flow would duplicate the fix. |
| A59 | Revoke group sharing individually or with Turn everything off (D:15, docs/standing-rules.md:48–54). | AIModel.swift:255–281 revokes group grants after initial success. Successful retry only restores module grants. GA:275–294 awaits calendar data without rechecking the standing grant before posting. | **Necessary** [build] Make revocation stick after a save retry and stop in-flight automatic replies after revocation. |
| A60 | Find a time when all counted participants are free (G:108,116). | GA:305–308 truncates merged intervals to 200 (GroupAgents.swift:34). GroupAgents.swift:245–260 computes openings from supplied intervals. | **Necessary** [owner: question] Decide how to handle overflow so omitted busy periods never look free. |
| A61 | Review a time window with its zone (G:103–108). | GV:217–225,418–425,540 formats local dates and times without a zone. | **Necessary** [build] Show the zone so remote participants can check the actual meeting time. |
| A62 | Keep private answers and approvals on iPhone (G:132–133). | web/site/src/messages/view.ts:1037–1051 links to the phone and explains both routes. | **Unnecessary: disregard** [build] The agreed website handoff exists. |

### Exclusions and existing safeguards

For disregarded rows, [build] means the agreed scope settles the decision. No implementation is requested.

| ID | Agreed | Current evidence | Decision and reason |
|---|---|---|---|
| A63 | Leave Mail archive, read flags and deletion, task deletion, reading-list additions, photo albums and deletion, playlist edits and contact edits to their modules (F:21–22,36,41,45,47,52,59). | P:23–39 and K:176–196 omit these operations. | **Unnecessary: disregard** [build] Existing manual controls cover these edits. |
| A64 | No dedicated hike recap or workout milestone action, automated Social activity, Weather writes or Money transfers (F:63,72,74–76). | P:23–39 has a generic post. K:97–114,176–196 has no specialized or financial action. | **Unnecessary: disregard** [build] Keep user-directed drafts and the read-only boundaries. Never export Apple Health metrics. |
| A65 | Separate optional Journal, Apple Health and mailbox access. No expiry menu (F:176,197–198). | K:46–64 starts Off. B:111–113,151–157,234–249 applies sensitive checks. AIModel.swift:393–397,563–575 limits once to an answer. | **Unnecessary: disregard** [build] The earlier missing-switch report is superseded. A second temporary grant control adds no agreed use. |
| A66 | Keep the on-demand brief. Drop the extra Home daily brief tile (F:82, X:71). | AIEngine.swift:307–320 answers on request. App/Totality/RootView.swift:1472–1474 opens the regular Ask tile. | **Unnecessary: disregard** [build] The owner withdrew the separate tile. |

## Tools the plan LoRA must learn

**Exact delta from PR 363 in this checkout — four added tools (`find_group_time`, `request_group_update`, `ask_group_sources`, `save_bookmark`), 21 tools total.** All 21 names live in `AIPlanner.tools` and drive `PlanGrammar.toolRule` dynamically (`PlanGrammar.swift`).

The baseline is `~/Development/totality-lora/data/train.jsonl:1–6000`, `valid.jsonl:1–250` and `test.jsonl:1–250`. The updated 21-tool split adds `200 / 8 / 8` examples per new tool in `~/Development/totality-lora/data-groups/`:

```text
reply_email(text)
draft_email(person, subject, text)
draft_message(person, text)
add_task(title)
complete_task(task)
reschedule_task(task, when)
create_event(title, when)
move_event(event, when)
delete_event(event)
save_note(title, body)
schedule_review(person, text, when)
watch_reply(email, when)
set_alarm(label, when)
start_timer(minutes, label)
queue_track(track)
draft_post(text)
find_group_time(group, people, when)
request_group_update(group, person, text)
ask_group_sources(group, question)
save_bookmark(url, title)
clarify(question)
```

Keep permission decisions in the review UI (G:107–114, GV:275–279). Group event kinds such as `fbRequest` and `upReply` are transport values (GroupAgents.swift:9–24). Brief, find-time and web-search paths also bypass the tool list (AIEngine.swift:301–320, AIModel.swift:439–445).

| ID | Agreed | Current evidence | Decision and user benefit |
|---|---|---|---|
| A67 | Retrain after the Groups additions using v1's recipe. Rerun llama.cpp evaluation (R:7–11). | P:23–39 still matches v1. LlamaRunner.swift:62–72,158–160,206 targets the pinned 1.5B adapter. K:534–538 selects the device model. | **Necessary** [build] Retrain the 1.5B plan LoRA from v1's recipe once A47–A49 and `save_bookmark(url, title)` (A35) are in the schema. Re-run the llama.cpp eval before shipping the adapter. |

After implementation, compare both the names and signatures again. Include changed existing targets where the resolver contract changes, especially task lists, scheduled Mail, media, replies and sharing. Keep read-only questions, hostile sources, ambiguity and refusal cases in evaluation. Use the v1 recipe. R:9 records v2 overfitting at checkpoint 750. F:279–282 reports earlier grammar tests, not a v1 adapter score.

## Seen in passing

- Group activity keeps 200 entries in account-scoped defaults (GroupAgents.swift:326–351). F:198 covers the separate Ask history. Group retention is undecided (X:154).
- The earlier Groups gap audit covers the first 20 screens (~/Development/totality/.claude/groups-rest-plan.md:1–30). The later Agents screens supply the job and citation details (G:99–133).

## Not checked

- No Git, builds, tests, simulator, phone, network, production or account operations. This is a source and local-data review. It cannot establish runtime safety, delivery, scroll behavior, tap routing, dictation quality, actual two-account isolation or model performance.
- No live issue or PR history. The comparison uses the supplied local decisions and v1 data. Changes to resolver semantics since PR 363 cannot be dated from the prompt alone. Future names remain unavailable until the schema changes.
- No exhaustive device walkthrough of Home search, every module launcher, file format, permission state or activity export. No adapter execution, retraining, latency or memory measurement. Those require the later validation pass.

## Local verification · December 19

All 3,278 Swift tests passed, including unread-window, grant and routing regressions. Release simulator exited 0 and produced the executable despite ten SwiftCompile diagnostics reporting exit code zero. Live accounts, phone and on-device latency remain unchecked.

A67 **Necessary**. Rebuilt the four new tools with 200 training, eight validation and eight test additions each. Offline MLX completed all 1,200 iterations with the v1 recipe in totality-lora/lora15groups.yaml. Validation loss at 200-step intervals was 0.123, 0.169, 0.005, 0.048, 0.023 and 0.014 on ten batches per check. Selected step 600 (`peft-600/groups.gguf`, 264/282 tool sequences and 247/282 exact on full holdout). Head-to-head `llama-server` Q4_K_M + 21-tool grammar comparison against v1 on `data-groups/test.jsonl` showed `peft-600` winning on both old30 (26/30 right tools, 24/30 exact vs v1's 24/30, 16/30) and new32 (32/32 right tools, 30/32 exact vs v1's 32/32, 0/32), so `peft-600/groups.gguf` shipped as `Sources/TotalityAI/Resources/ask-plan-1.5b-lora.gguf` (`e1faa79d0a458de4bc39d5fa5a4a4c3918387f0cc4e5949f550fadcb9ebc4c69`).

Security review checked account and thread binding, stale calendar revisions, journal and once-only exclusion, revoked access between steps and explicit outward approval. A50 and A51 remain owner decisions. No live actions exercised.
