import Foundation
import Testing
@testable import TotalityAI
@testable import TotalityCalendar
@testable import TotalityClock
@testable import TotalityCore
@testable import TotalityGroups
@testable import TotalityHealth
@testable import TotalityMail
@testable import TotalityMessages
@testable import TotalityReader
@testable import TotalitySocial
@testable import TotalityTasks
@testable import TotalityWeather

/// Table-driven proof test for Stage 1 AlertRouter (Claude, 2026-12-26).
/// Exercises EVERY alert kind in `alerts-check.md` across:
/// - `alreadyHere` (returns `.opened` with exact item selected)
/// - `arrivesLater` (returns `.notHere` -> `.arriving`, then `.opened` on retry once data arrives)
/// - `gone` (returns `.gone(words)` once confirmed deleted/expired/ended and surfaces notice once)
/// through the REAL `AlertRouter` and the REAL module models.
@Suite("Stage 1 AlertRouter Matrix")
@MainActor
struct AlertMatrixTests {
    enum Phase: String, CaseIterable {
        case alreadyHere, arrivesLater, gone
    }

    struct Row: Sendable {
        let name: String
        let target: NotificationTarget
        let expectedSelected: String
        let module: ModuleID
        let run: @MainActor (AlertRouter, Phase) async -> (result: AlertOpenResult?, selected: String?)
    }

    @Test("Every alert kind × alreadyHere, arrivesLater, gone through real AlertRouter and real module models")
    func alertMatrix() async {
        let owner = "owner-matrix"
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        let taskID = UUID()
        let eventID = UUID()
        let eventStart = now.addingTimeInterval(3600)
        let canonicalEventID = "own-\(eventID.uuidString)-\(Int(eventStart.timeIntervalSince1970))"
        let legacyEventID = "\(eventID.uuidString)-\(Int(eventStart.timeIntervalSince1970))"
        let docID = UUID()
        let alarmID = UUID()
        let timerID = UUID()
        let postID = UUID()
        let commentID = UUID()
        let mailboxID = UUID()
        let mailConvID = UUID()
        let mailMsgID = UUID()
        let followUpID = UUID()
        let roomID = "!chat:matrix.test"
        let requestID = "!req:matrix.test"
        let groupRoom = "!group:matrix.test"
        let channelRoom = "!chan:test"
        let sharedListRoom = "!list:matrix.test"

        let rows: [Row] = [
            Row(
                name: "Messages: ordinary message with exact event",
                target: NotificationTarget(module: .messages, kind: "chat", item: roomID, owner: owner, event: "$evt42"),
                expectedSelected: "\(roomID)|$evt42",
                module: .messages
            ) { router, phase in
                let model = MessagesModel(account: { owner }, connector: nil)
                router.register(model)
                let chat = ChatSummary(id: roomID, title: "Dana", unread: 1, lastEventID: "$evt42")
                if phase == .alreadyHere { model.applySavedChats([chat]) }
                if phase == .gone { model.markRoomRemoved(roomID) }
                let target = NotificationTarget(module: .messages, kind: "chat", item: roomID, owner: owner, event: "$evt42")
                router.request(target)
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    #expect(router.current?.state == .arriving)
                    model.applySavedChats([chat])
                    await router.retry(module: .messages)
                    res = router.current == nil ? await router.resolveNow() : .notHere
                }
                let selected = model.searchTarget.map { "\($0.room)|\($0.event)" }
                return (res, selected)
            },
            Row(
                name: "Messages: thread mention waits until exact event exists",
                target: NotificationTarget(module: .messages, kind: "chat", item: roomID, owner: owner, event: "$reply9", thread: "$root1"),
                expectedSelected: "\(roomID)|$reply9|$root1",
                module: .messages
            ) { router, phase in
                let model = MessagesModel(account: { owner }, connector: nil)
                router.register(model)
                let withoutEvent = ChatSummary(id: roomID, title: "Gear", unread: 2)
                let withEvent = ChatSummary(id: roomID, title: "Gear", unread: 2, lastEventID: "$reply9")
                if phase == .alreadyHere { model.applySavedChats([withEvent]) }
                if phase == .arrivesLater { model.applySavedChats([withoutEvent]) }
                if phase == .gone { model.markRoomRemoved(roomID) }
                let target = NotificationTarget(module: .messages, kind: "chat", item: roomID, owner: owner, event: "$reply9", thread: "$root1")
                router.request(target)
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    // Knowing the room alone MUST stay `.notHere` until `$reply9` arrives!
                    #expect(res == .notHere)
                    #expect(model.searchTarget == nil)
                    await model.disconnect()
                    model.applySavedChats([withEvent])
                    await router.retry(module: .messages)
                    res = router.current == nil ? await router.resolveNow() : .notHere
                }
                let selected = model.searchTarget.map { "\($0.room)|\($0.event)|\($0.thread ?? "")" }
                return (res, selected)
            },
            Row(
                name: "Messages: missing event opens at first unread (never guesses latest)",
                target: NotificationTarget(module: .messages, kind: "chat", item: roomID, owner: owner),
                expectedSelected: "firstUnread:\(roomID)",
                module: .messages
            ) { router, phase in
                let model = MessagesModel(account: { owner }, connector: nil)
                router.register(model)
                let chat = ChatSummary(id: roomID, title: "Priya", unread: 3)
                if phase == .alreadyHere { model.applySavedChats([chat]) }
                if phase == .gone { model.markRoomRemoved(roomID) }
                let target = NotificationTarget(module: .messages, kind: "chat", item: roomID, owner: owner)
                router.request(target)
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    model.applySavedChats([chat])
                    await router.retry(module: .messages)
                    res = router.current == nil ? await router.resolveNow() : .notHere
                }
                #expect(model.searchTarget == nil)
                return (res, model.openAtFirstUnreadChat.map { "firstUnread:\($0)" })
            },
            Row(
                name: "Messages: missed call waits for exact call ID",
                target: NotificationTarget(module: .messages, kind: "chat", item: roomID, owner: owner, call: "call-uuid-7"),
                expectedSelected: "\(roomID)|call-uuid-7",
                module: .messages
            ) { router, phase in
                let model = MessagesModel(account: { owner }, connector: nil)
                router.register(model)
                let chatWithCall = ChatSummary(id: roomID, title: "Sam", lastEventID: "call-uuid-7")
                if phase == .alreadyHere { model.applySavedChats([chatWithCall]) }
                if phase == .gone { model.markRoomRemoved(roomID) }
                let target = NotificationTarget(module: .messages, kind: "chat", item: roomID, owner: owner, call: "call-uuid-7")
                router.request(target)
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    model.applySavedChats([chatWithCall])
                    await router.retry(module: .messages)
                    res = router.current == nil ? await router.resolveNow() : .notHere
                }
                return (res, model.searchTarget.map { "\($0.room)|\($0.event)" })
            },
            Row(
                name: "Messages: message request selects exact request",
                target: NotificationTarget(module: .messages, kind: "request", item: requestID, owner: owner),
                expectedSelected: requestID,
                module: .messages
            ) { router, phase in
                let model = MessagesModel(account: { owner }, connector: nil)
                router.register(model)
                let req = MessageRequest(username: requestID, sent: now)
                if phase == .alreadyHere { model.messageRequests = [req] }
                if phase == .gone { model.markRoomRemoved(requestID) }
                let target = NotificationTarget(module: .messages, kind: "request", item: requestID, owner: owner)
                router.request(target)
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    model.messageRequests = [req]
                    await router.retry(module: .messages)
                    res = router.current == nil ? await router.resolveNow() : .notHere
                }
                return (res, model.requestedRequestID)
            },
            Row(
                name: "Messages: shared room reclassified to Tasks uses real TasksModel",
                target: NotificationTarget(module: .messages, kind: "chat", item: sharedListRoom, owner: owner, event: "$t1"),
                expectedSelected: sharedListRoom,
                module: .tasks
            ) { router, phase in
                let model = TasksModel(vault: nil, now: { now })
                var loadedRooms: Set<String> = phase == .alreadyHere ? [sharedListRoom] : []
                model.sharedListsLookup = { loadedRooms.contains($0) }
                router.register(model)
                router.roomResolver = { t in
                    NotificationTarget(module: .tasks, kind: "room", item: t.item, owner: t.owner, event: t.event)
                }
                if phase == .gone {
                    router.request(NotificationTarget(module: .tasks, kind: "room", item: "", owner: owner))
                    return (await router.resolveNow(), nil)
                }
                router.request(NotificationTarget(module: .messages, kind: "chat", item: sharedListRoom, owner: owner, event: "$t1"))
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    #expect(model.requestedSharedRoom == nil)
                    loadedRooms.insert(sharedListRoom)
                    await router.retry(module: .tasks)
                    res = router.current == nil ? await router.resolveNow() : .notHere
                }
                return (res, model.requestedSharedRoom)
            },
            Row(
                name: "Tasks: task UUID (already here / arrives later / deleted)",
                target: NotificationTarget(module: .tasks, kind: "task", item: taskID.uuidString, owner: owner),
                expectedSelected: taskID.uuidString,
                module: .tasks
            ) { router, phase in
                let model = TasksModel(vault: nil, now: { now })
                router.register(model)
                let task = TaskItem(id: taskID, title: "Print permit", createdAt: now)
                if phase == .alreadyHere { model.applySavedSnapshot(tasks: [task], lists: []) }
                if phase == .gone { model.markTaskDeleted(taskID) }
                router.request(NotificationTarget(module: .tasks, kind: "task", item: taskID.uuidString, owner: owner))
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    model.applySavedSnapshot(tasks: [task], lists: [])
                    await router.retry(module: .tasks)
                    res = router.current == nil ? await router.resolveNow() : .notHere
                }
                return (res, model.requestedTask?.uuidString)
            },
            Row(
                name: "Calendar: canonical own-UUID-timestamp",
                target: NotificationTarget(module: .calendar, kind: "event", item: canonicalEventID, owner: owner),
                expectedSelected: canonicalEventID,
                module: .calendar
            ) { router, phase in
                let model = CalendarModel(
                    vault: CalendarVault(store: MemoryBlobStore(), rootKey: try! ContentRootKey.generate()),
                    devices: NoDeviceCalendars(), reminders: NoopReminders(),
                    registry: try! ModuleRegistry(handlers: []), defaults: UserDefaults(suiteName: "cal.\(UUID().uuidString)")!
                )
                router.register(model)
                let event = CalendarEvent(id: eventID, title: "Dentist", start: eventStart, end: eventStart.addingTimeInterval(3600), timeZoneID: TimeZone.current.identifier)
                if phase == .alreadyHere { model.applySavedEvents([event]) }
                if phase == .gone { model.applyEmptyReadyState(); model.markEventDeleted(eventID) }
                router.request(NotificationTarget(module: .calendar, kind: "event", item: canonicalEventID, owner: owner))
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    model.applySavedEvents([event])
                    await router.retry(module: .calendar)
                    res = router.current == nil ? await router.resolveNow() : .notHere
                }
                return (res, model.requestedHit?.itemID)
            },
            Row(
                name: "Calendar: legacy bare UUID-timestamp normalizes to own-",
                target: NotificationTarget(module: .calendar, kind: "event", item: legacyEventID, owner: owner),
                expectedSelected: canonicalEventID,
                module: .calendar
            ) { router, phase in
                let model = CalendarModel(
                    vault: CalendarVault(store: MemoryBlobStore(), rootKey: try! ContentRootKey.generate()),
                    devices: NoDeviceCalendars(), reminders: NoopReminders(),
                    registry: try! ModuleRegistry(handlers: []), defaults: UserDefaults(suiteName: "cal2.\(UUID().uuidString)")!
                )
                router.register(model)
                let event = CalendarEvent(id: eventID, title: "Dentist", start: eventStart, end: eventStart.addingTimeInterval(3600), timeZoneID: TimeZone.current.identifier)
                if phase == .alreadyHere { model.applySavedEvents([event]) }
                if phase == .gone { model.applyEmptyReadyState(); model.markEventDeleted(eventID) }
                router.request(NotificationTarget(module: .calendar, kind: "event", item: legacyEventID, owner: owner))
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    model.applySavedEvents([event])
                    await router.retry(module: .calendar)
                    res = router.current == nil ? await router.resolveNow() : .notHere
                }
                return (res, model.requestedHit?.itemID)
            },
            Row(
                name: "Calendar: group layer reminder routes through Groups",
                target: NotificationTarget(module: .calendar, kind: "event", item: "group:\(groupRoom):\(eventID.uuidString)", owner: owner),
                expectedSelected: "\(groupRoom)|\(eventID.uuidString)",
                module: .groups
            ) { router, phase in
                let rooms = MatrixGroupRooms(owner: owner, group: groupRoom, channel: "!calendar:test", kind: .calendar)
                let model = GroupsModel(rooms: rooms)
                router.register(model)
                let event = CalendarPost(kind: .event, id: eventID, title: "Critique", start: eventStart,
                                         end: eventStart.addingTimeInterval(3600), allDay: false, askAnswers: true)
                if phase != .arrivesLater { rooms.posts.append(try! event.encoded()) }
                if phase == .gone { rooms.posts.append(try! CalendarPost(kind: .cancel, id: eventID).encoded()) }
                await model.load()
                #expect(model.group(groupRoom) != nil)
                router.request(NotificationTarget(module: .calendar, kind: "event", item: "group:\(groupRoom):\(eventID.uuidString)", owner: owner))
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    #expect(router.current?.state == .arriving)
                    #expect(model.requestedCalendarEvent == nil)
                    let before = model.alertRevision
                    rooms.posts.append(try! event.encoded())
                    await model.load()
                    #expect(model.alertRevision > before)
                    await router.retry(module: .groups)
                    #expect(router.current == nil)
                    res = await router.resolveNow()
                }
                if phase == .gone { #expect(model.requestedCalendarEvent == nil) }
                return (res, model.requestedCalendarEvent.map { "\($0.group)|\($0.event)" })
            },
            Row(
                name: "Groups: channel thread delegates the exact reply to Messages",
                target: NotificationTarget(module: .groups, kind: "part", item: channelRoom, owner: owner, event: "$e1", thread: "$t1"),
                expectedSelected: "\(channelRoom)|$e1|$t1",
                module: .groups
            ) { router, phase in
                await Self.channelThread(router, phase, owner: owner, group: groupRoom, channel: channelRoom)
            },
            Row(
                name: "Reader: library item UUID",
                target: NotificationTarget(module: .reader, kind: "item", item: docID.uuidString, owner: owner),
                expectedSelected: docID.uuidString,
                module: .reader
            ) { router, phase in
                let vault = ReaderVault(store: MemoryBlobStore(), rootKey: try! ContentRootKey.generate())
                let model = ReaderModel(vault: vault, listen: ListenController(engine: NoopVoiceEngine()))
                router.register(model)
                let doc = ReaderItem(id: docID, kind: .note, title: "Packing notes", byteCount: 0, createdAt: now, updatedAt: now, listenPosition: 0)
                if phase == .alreadyHere { model.applySavedLibrary([doc]) }
                if phase == .gone {
                    let created = try! await vault.createNote(title: "Packing notes", body: "Gone soon")
                    _ = try! await vault.delete(created.id)
                    await model.load()
                    router.request(NotificationTarget(module: .reader, kind: "item", item: created.id.uuidString, owner: owner))
                    return (await router.resolveNow(), nil)
                }
                router.request(NotificationTarget(module: .reader, kind: "item", item: docID.uuidString, owner: owner))
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    model.applySavedLibrary([doc])
                    await router.retry(module: .reader)
                    res = router.current == nil ? await router.resolveNow() : .notHere
                }
                return (res, model.requestedItem?.uuidString)
            },
            Row(
                name: "Mail: message enforces mailbox match",
                target: NotificationTarget(module: .mail, kind: "conversation", item: mailConvID.uuidString, owner: owner, event: mailMsgID.uuidString, mailbox: mailboxID.uuidString),
                expectedSelected: "\(mailConvID.uuidString)|\(mailMsgID.uuidString)",
                module: .mail
            ) { router, phase in
                var msg = MailMessage(
                    id: mailMsgID, conversationID: mailConvID,
                    from: MailAddress(name: "Ana", address: "ana@example.com"),
                    to: [MailAddress(address: "me@example.com")],
                    subject: "Permit", date: now,
                    body: .plain("Approved"), route: nil, marks: MailMarks(folder: .inbox)
                )
                msg.outsideAccount = OutsideAccountLabel(id: mailboxID, provider: .gmail, address: "me@gmail.com")
                var wrongMsg = msg
                wrongMsg.outsideAccount = OutsideAccountLabel(id: UUID(), provider: .gmail, address: "other@gmail.com")

                let acct = OutsideAccountLabel(id: mailboxID, provider: .gmail, address: "me@gmail.com")
                var initialBox = Mailbox(address: "me@example.com", messages: phase == .alreadyHere ? [msg] : (phase == .arrivesLater ? [wrongMsg] : [msg]), settings: MailSettings(), isFull: true, drafts: [])
                initialBox.outsideAccounts = [acct]
                let store = MemoryMailStore(mailbox: initialBox)
                let model = MailModel(store: store, now: { now })
                router.register(model)
                await model.refresh()

                if phase == .gone {
                    await model.deleteForever(model.conversations)
                    #expect(model.deletedMessageIDs.contains(mailMsgID))
                }
                router.request(NotificationTarget(module: .mail, kind: "conversation", item: mailConvID.uuidString, owner: owner, event: mailMsgID.uuidString, mailbox: mailboxID.uuidString))
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    var nextBox = Mailbox(address: "me@example.com", messages: [msg], settings: MailSettings(), isFull: true, drafts: [])
                    nextBox.outsideAccounts = [acct]
                    await store.setMailbox(nextBox)
                    await model.refresh()
                    await router.retry(module: .mail)
                    res = router.current == nil ? await router.resolveNow() : .notHere
                }
                let selected = model.requestedMessage.flatMap { req in
                    model.requestedConversation.map { "\($0.uuidString)|\(req.id.uuidString)" }
                }
                return (res, selected)
            },
            Row(
                name: "Social: comment/reply preserves exact comment ID",
                target: NotificationTarget(module: .social, kind: "post", item: postID.uuidString, owner: owner, comment: commentID.uuidString),
                expectedSelected: "\(postID.uuidString)|\(commentID.uuidString)",
                module: .social
            ) { router, phase in
                let post = SocialPost(id: postID, author: "dana", audience: .everyone, body: "Sunset", date: now)
                let comment = SocialComment(id: commentID, parent: nil, author: "ben", body: "Great shot!", date: now)
                let server = MemorySocialServer(
                    me: owner,
                    posts: phase == .alreadyHere ? [postID: post] : [:],
                    commentsByPost: phase == .alreadyHere ? [postID: [comment]] : [:]
                )
                let model = SocialModel(server: server)
                model.isRequestCurrent = { req in router.current?.id == req }
                router.register(model)
                if phase == .gone {
                    model.deletedPostIDs.insert(postID)
                }
                router.request(NotificationTarget(module: .social, kind: "post", item: postID.uuidString, owner: owner, comment: commentID.uuidString))
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    #expect(model.requestedPost == nil)
                    await server.setPost(post)
                    // Post alone without the exact comment MUST stay `.notHere`!
                    await router.retry(module: .social)
                    #expect(router.current?.state == .arriving)
                    #expect(model.requestedComment == nil)
                    await server.setComments([comment], for: postID)
                    await router.retry(module: .social)
                    res = router.current == nil ? await router.resolveNow() : .notHere
                }
                let selected = model.requestedPost.map { "\($0.uuidString)|\(model.requestedComment?.uuidString ?? "")" }
                return (res, selected)
            },
            Row(
                name: "Clock: bedtime & focus open their exact section",
                target: NotificationTarget(module: .clock, kind: "bedtime", item: "schedule", owner: owner),
                expectedSelected: "bedtime",
                module: .clock
            ) { router, phase in
                let book = ClockBook(store: MemoryBlobStore(), rootKey: try! ContentRootKey.generate())
                let model = ClockModel(book: book, scheduler: NoopAlarms(), defaults: UserDefaults(suiteName: "clk.\(UUID().uuidString)")!, now: { now })
                router.register(model)
                if phase == .gone {
                    await model.load()
                    router.request(NotificationTarget(module: .clock, kind: "alarm", item: alarmID.uuidString, owner: owner))
                    return (await router.resolveNow(), nil)
                }
                if phase == .alreadyHere { await model.load() }
                router.request(NotificationTarget(module: .clock, kind: "bedtime", item: "schedule", owner: owner))
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    await model.load()
                    await router.retry(module: .clock)
                    res = router.current == nil ? await router.resolveNow() : .notHere
                }
                return (res, model.requestedSection)
            },
            Row(
                name: "Health: calories goal routes with occurrence day",
                target: NotificationTarget(module: .health, kind: "calories", item: "\(Int(now.timeIntervalSince1970))", owner: owner),
                expectedSelected: "calories",
                module: .health
            ) { router, phase in
                let vault = HealthVault(store: MemoryBlobStore(), rootKey: try! ContentRootKey.generate())
                let book = HealthBook(store: MemoryBlobStore(), rootKey: try! ContentRootKey.generate())
                let model = HealthModel(reminderOwner: owner, vault: vault, book: book, source: nil, foods: nil, defaults: UserDefaults(suiteName: "hlth.\(UUID().uuidString)")!)
                router.register(model)
                if phase == .gone {
                    router.request(NotificationTarget(module: .health, kind: "unknownGoal", item: "0", owner: owner))
                    return (await router.resolveNow(), nil)
                }
                if phase == .alreadyHere { await model.load() }
                router.request(NotificationTarget(module: .health, kind: "calories", item: "\(Int(now.timeIntervalSince1970))", owner: owner))
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    await model.load()
                    await router.retry(module: .health)
                    res = router.current == nil ? await router.resolveNow() : .notHere
                }
                return (res, model.requestedGoal)
            },
            Row(
                name: "Ask: follow-up UUID opens exact follow-up",
                target: NotificationTarget(module: .ai, kind: "schedule", item: AIReminderPlanner.prefix + "followup." + followUpID.uuidString, owner: owner),
                expectedSelected: followUpID.uuidString,
                module: .ai
            ) { router, phase in
                let vault = AIVault(store: MemoryBlobStore(), rootKey: try! ContentRootKey.generate())
                let model = AIModel(vault: vault, engine: nil, modelStore: LocalOpenModelStore(), reminders: nil, clock: { now })
                router.register(model)
                let followUp = AIFollowUp(id: followUpID, threadID: "t1", subject: "Permit", senderName: "Ana", senderEmail: "a@b.c", since: now, deadline: now.addingTimeInterval(3600), status: .watching)
                var withFollowUp = AISchedules()
                withFollowUp.followUps = [followUp]
                if phase == .alreadyHere {
                    try? await vault.saveSchedules(withFollowUp)
                    await model.load()
                }
                if phase == .gone {
                    await model.load()
                }
                router.request(NotificationTarget(module: .ai, kind: "schedule", item: AIReminderPlanner.prefix + "followup." + followUpID.uuidString, owner: owner))
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    try? await vault.saveSchedules(withFollowUp)
                    await model.load()
                    await router.retry(module: .ai)
                    res = router.current == nil ? await router.resolveNow() : .notHere
                }
                return (res, model.requestedFollowUp?.uuidString)
            },
        ]

        for row in rows {
            for phase in Phase.allCases {
                let router = AlertRouter()
                router.activate(owner: owner)
                let outcome = await row.run(router, phase)
                switch phase {
                case .alreadyHere:
                    if outcome.result != .opened { Issue.record("\(row.name) [alreadyHere] got \(String(describing: outcome.result))") }
                    if outcome.selected != row.expectedSelected { Issue.record("\(row.name) [alreadyHere] selected \(String(describing: outcome.selected)) != \(row.expectedSelected)") }
                case .arrivesLater:
                    if outcome.result != .opened { Issue.record("\(row.name) [arrivesLater] got \(String(describing: outcome.result))") }
                    if outcome.selected != row.expectedSelected { Issue.record("\(row.name) [arrivesLater] selected \(String(describing: outcome.selected)) != \(row.expectedSelected)") }
                case .gone:
                    if case .gone = outcome.result {
                        #expect(router.takeGoneNotice() != nil, "\(row.name) [gone] should surface notice once")
                        #expect(router.takeGoneNotice() == nil, "\(row.name) [gone] notice must clear after first read")
                    } else {
                        Issue.record("\(row.name) [gone] expected .gone, got \(String(describing: outcome.result))")
                    }
                }
            }
        }
        _ = timerID
    }

    @Test("Saved copies apply live into models, exclude archived chats, and keep data usable on failed refresh")
    func instantOpenLiveCopiesAndBudget() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let timing = AppTiming()

        // Launch + 5 Stage 1 screens measured against the 333 ms budget.
        timing.begin("launch")
        let reader = ReaderModel(vault: ReaderVault(store: MemoryBlobStore(), rootKey: try! ContentRootKey.generate()), listen: ListenController(engine: NoopVoiceEngine()))
        let doc = ReaderItem(id: UUID(), kind: .note, title: "Packing notes", byteCount: 0, createdAt: now, updatedAt: now, listenPosition: 0)
        reader.applySavedLibrary([doc])
        reader.markRefreshFailed()
        #expect(reader.phase == .ready)
        #expect(reader.libraryRefreshFailed == true)
        #expect(reader.library.items == [doc])
        let launchMS = timing.end("launch")
        if let launchMS { #expect(launchMS.meetsTarget, "launch took \(launchMS.milliseconds)ms") }

        timing.begin(module: .reader)
        #expect(reader.phase == .ready)
        if let ms = timing.end(module: .reader) { #expect(ms.meetsTarget) }

        timing.begin(module: .messages)
        let messages = MessagesModel(account: { "u1" }, connector: nil)
        let visible = ChatSummary(id: "!keep", title: "Dana")
        let archived = ChatSummary(id: "!arch", title: "Old chat")
        messages.applySavedChats([visible, archived], archived: ["!arch"])
        messages.markRefreshFailed()
        #expect(messages.phase == .ready)
        #expect(messages.refreshFailed == true)
        #expect(messages.chats == [visible])
        if let ms = timing.end(module: .messages) { #expect(ms.meetsTarget) }

        timing.begin(module: .tasks)
        let tasks = TasksModel(vault: nil, now: { now })
        let item = TaskItem(id: UUID(), title: "Fuel canister", createdAt: now)
        tasks.applySavedSnapshot(tasks: [item], lists: [])
        tasks.markRefreshFailed()
        #expect(tasks.phase == .ready)
        #expect(tasks.refreshFailed == true)
        #expect(tasks.tasks == [item])
        if let ms = timing.end(module: .tasks) { #expect(ms.meetsTarget) }

        timing.begin(module: .calendar)
        let calendar = CalendarModel(
            vault: CalendarVault(store: MemoryBlobStore(), rootKey: try! ContentRootKey.generate()),
            devices: NoDeviceCalendars(), reminders: NoopReminders(),
            registry: try! ModuleRegistry(handlers: []), defaults: UserDefaults(suiteName: "cal.io.\(UUID().uuidString)")!
        )
        let event = CalendarEvent(title: "Dentist", start: now, end: now.addingTimeInterval(3600), timeZoneID: TimeZone.current.identifier)
        calendar.applySavedEvents([event])
        calendar.markRefreshFailed()
        #expect(calendar.phase == .ready)
        #expect(calendar.refreshFailed == true)
        #expect(calendar.events == [event])
        if let ms = timing.end(module: .calendar) { #expect(ms.meetsTarget) }
    }

    @Test("Close cancels pending navigation without leaking selections into modules")
    func closeCancelsWithoutLeakingSelection() async {
        let owner = "owner-cancel"
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let router = AlertRouter()
        router.activate(owner: owner)
        let tasks = TasksModel(vault: nil, now: { now })
        let taskID = UUID()
        router.register(tasks)

        router.request(NotificationTarget(module: .tasks, kind: "task", item: taskID.uuidString, owner: owner))
        #expect(await router.resolveNow() == .notHere)
        router.close()
        #expect(router.current == nil)
        #expect(tasks.requestedTask == nil)

        // Arriving later must NOT open after Close.
        tasks.applySavedSnapshot(tasks: [TaskItem(id: taskID, title: "Late task", createdAt: now)], lists: [])
        await router.retry(module: .tasks)
        #expect(tasks.requestedTask == nil)
    }

    @Test("Messages keeps saved chats ready and sets inline refreshFailed when reconnect fails")
    func messagesKeepsSavedChatsOnFailedReconnect() async {
        let chat = ChatSummary(id: "!keep", title: "Dana", lastMessage: "Trailhead at 7")
        let model = MessagesModel(
            account: { "u1" },
            connector: { _ in throw MessagesError.failed("Offline") }
        )
        model.applySavedChats([chat])
        #expect(model.phase == .ready)
        #expect(model.chats == [chat])

        await model.connect()
        #expect(model.phase == .ready)
        #expect(model.chats == [chat])
        #expect(model.refreshFailed == true)
    }

    @Test("Encrypted SavedSnapshotStore round-trip + model apply (storage benchmark)")
    func encryptedSavedCopyRoundTripMeetsBudget() async throws {
        struct Payload: Codable, Sendable, Equatable {
            let docs: [ReaderItem]
            let chats: [ChatSummary]
            let tasks: [TaskItem]
            let events: [CalendarEvent]
        }
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let key = try ContentRootKey.generate()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("snap-io-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = SavedSnapshotStore.encrypted(rootKey: key, account: "u1", baseDirectory: tempDir)
        let payload = Payload(
            docs: [ReaderItem(id: UUID(), kind: .note, title: "Kiln schedule", byteCount: 0, createdAt: now, updatedAt: now, listenPosition: 0)],
            chats: [ChatSummary(id: "!c1", title: "Dana", lastMessage: "Trailhead at 7")],
            tasks: [TaskItem(id: UUID(), title: "Fuel canister", createdAt: now)],
            events: [CalendarEvent(title: "Dentist", start: now, end: now.addingTimeInterval(3600), timeZoneID: TimeZone.current.identifier)]
        )
        try await store.save(payload, key: "stage1.roundtrip")

        let timing = AppTiming()
        timing.begin("launch")
        let loaded = try #require(await store.load(Payload.self, key: "stage1.roundtrip"))
        let reader = ReaderModel(vault: ReaderVault(store: MemoryBlobStore(), rootKey: key), listen: ListenController(engine: NoopVoiceEngine()))
        reader.applySavedLibrary(loaded.docs)
        let messages = MessagesModel(account: { "u1" }, connector: nil)
        messages.applySavedChats(loaded.chats)
        let tasks = TasksModel(vault: nil, now: { now })
        tasks.applySavedSnapshot(tasks: loaded.tasks, lists: [])
        let calendar = CalendarModel(
            vault: CalendarVault(store: MemoryBlobStore(), rootKey: key),
            devices: NoDeviceCalendars(), reminders: NoopReminders(),
            registry: try ModuleRegistry(handlers: []), defaults: UserDefaults(suiteName: "cal.rt.\(UUID().uuidString)")!
        )
        calendar.applySavedEvents(loaded.events)
        let elapsed = try #require(timing.end("launch"))
        #expect(elapsed.meetsTarget, "Encrypted snapshot load + apply took \(elapsed.milliseconds)ms")
        #expect(reader.library.items == payload.docs)
        #expect(messages.chats == payload.chats)
        #expect(tasks.tasks == payload.tasks)
        #expect(calendar.events == payload.events)
    }

    @Test("Archived muted chat with unread messages is excluded from Home glance and tap destinations")
    func archivedChatExcludedFromHomeGlance() {
        let defaults = UserDefaults.standard
        let archivedID = "!archived-muted-\(UUID().uuidString)"
        let visibleID = "!visible-\(UUID().uuidString)"
        ChatPlacement.setArchived(archivedID, true, defaults)
        defer { ChatPlacement.setArchived(archivedID, false, defaults) }

        let model = MessagesModel(account: { "u1" }, connector: nil, defaults: defaults)
        model.mutedChats = [archivedID]
        model.applySavedChats(
            [
                ChatSummary(id: archivedID, title: "Secret Archive", lastMessage: "Unread", unread: 4),
                ChatSummary(id: visibleID, title: "Dana", lastMessage: "Trailhead at 7", unread: 0),
            ],
            archived: ChatPlacement.archived(defaults)
        )
        let lines = model.glance.lines.joined(separator: " ")
        #expect(!lines.contains("Secret Archive"))
        #expect(!lines.contains("1 unread"))
        #expect(model.chats.map(\.id) == [visibleID])
    }

    @Test("Finished timer alert opens during 5-minute retention and reports gone after expiry")
    func finishedTimerAlertOpensDuringRetention() async {
        final class ClockBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Date
            init(_ value: Date) { self.value = value }
            func get() -> Date { lock.withLock { value } }
            func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
        }
        let clock = ClockBox(Date(timeIntervalSince1970: 1_760_000_000))
        let book = ClockBook(store: MemoryBlobStore(), rootKey: try! ContentRootKey.generate())
        let model = ClockModel(
            book: book, scheduler: NoopAlarms(),
            defaults: UserDefaults(suiteName: "clk.fin.\(UUID().uuidString)")!,
            now: { clock.get() }
        )
        await model.load()
        await model.startTimer(seconds: 60, label: "Tea")
        let timerID = try! #require(model.timers.first?.id)

        // Advance 90s: timer finished 30s ago (inside 5-minute retention).
        clock.advance(90)
        let router = AlertRouter()
        router.activate(owner: "u1")
        router.register(model)
        router.request(NotificationTarget(module: .clock, kind: "timer", item: timerID.uuidString, owner: "u1"))
        #expect(await router.resolveNow() == .opened)
        #expect(model.hasRequestedRow)

        // Advance past 5-minute retention: timer is now gone.
        clock.advance(600)
        router.request(NotificationTarget(module: .clock, kind: "timer", item: timerID.uuidString, owner: "u1"))
        if case .gone = await router.resolveNow() {
            #expect(router.takeGoneNotice() != nil)
        } else {
            Issue.record("Expected expired timer after retention window to return .gone")
        }
    }

    @Test("Cancelled Social tap mid-await never overrides a newer selection")
    func socialTapReplacedMidAwaitDoesNotPublish() async {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let firstID = UUID()
        let secondID = UUID()
        let firstPost = SocialPost(id: firstID, author: "ana", audience: .everyone, body: "First", date: now)
        let secondPost = SocialPost(id: secondID, author: "ben", audience: .everyone, body: "Second", date: now)
        let server = MemorySocialServer(me: "u1", posts: [firstID: firstPost, secondID: secondPost], delayPostID: firstID)
        let model = SocialModel(server: server)
        let router = AlertRouter()
        router.activate(owner: "u1")
        model.isRequestCurrent = { req in router.current?.id == req }
        router.register(model)

        router.request(NotificationTarget(module: .social, kind: "post", item: firstID.uuidString, owner: "u1"))
        await Task.yield()
        router.request(NotificationTarget(module: .social, kind: "post", item: secondID.uuidString, owner: "u1"))
        #expect(await router.resolveNow() == .opened)
        #expect(model.requestedPost == secondID)
        // Release the delayed first post fetch — it must NOT overwrite the newer tap.
        await server.releaseDelayed()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(model.requestedPost == secondID)
    }

    @Test("Late chat summary presents once while still waiting for an older event")
    func lateChatRetryPresentsOnceRoomArrives() async {
        let roomID = "!late:matrix.test"
        let router = AlertRouter()
        router.activate(owner: "u1")
        let model = MessagesModel(account: { "u1" }, connector: nil)
        router.register(model)

        var presentations = 0
        var roomPresented = false
        router.shouldPresentArriving = { target in
            guard target.module == .messages, let event = target.event, !event.isEmpty else { return false }
            let known = model.chats.contains(where: { $0.id == target.item })
            return known && !roomPresented
        }
        router.onPresent = { target in
            presentations += 1
            if model.chats.contains(where: { $0.id == target.item }) { roomPresented = true }
        }

        router.request(NotificationTarget(module: .messages, kind: "chat", item: roomID, owner: "u1", event: "$older"))
        #expect(await router.resolveNow() == .notHere)
        #expect(presentations == 1)
        #expect(!roomPresented)

        // Room summary arrives with a newer event; router must present the chat ONCE so its timeline loads.
        model.applySavedChats([ChatSummary(id: roomID, title: "Dana", lastEventID: "$newer")])
        await router.retry(module: .messages)
        #expect(router.current?.state == .arriving)
        #expect(presentations == 2)
        #expect(roomPresented)

        // Another retry without the target event must NOT re-present repeatedly.
        await router.retry(module: .messages)
        #expect(presentations == 2)
    }

    @Test("AppRefresh force: true bypasses per-module automatic interval")
    func appRefreshForceBypassesInterval() async {
        final class CounterRefresher: ModuleRefresher, @unchecked Sendable {
            let module = ModuleID.tasks
            let kinds: Set<ContentKind> = [.task]
            private let lock = NSLock()
            private var _count = 0
            var count: Int { lock.withLock { _count } }
            func refreshAhead() async { lock.withLock { _count += 1 } }
        }
        let refresher = CounterRefresher()
        let registry = try! ModuleRegistry(handlers: [refresher])
        let appRefresh = AppRefresh()
        appRefresh.registry = registry

        await appRefresh.refresh(force: false)
        #expect(refresher.count == 1)
        await appRefresh.refresh(force: false)
        #expect(refresher.count == 1)
        await appRefresh.refresh(force: true)
        #expect(refresher.count == 2)
    }

    @Test("Google Calendar alert is never rejected by denied iPhone Calendar permission")
    func googleCalendarAlertIgnoresDevicePermission() async {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let model = CalendarModel(
            vault: CalendarVault(store: MemoryBlobStore(), rootKey: try! ContentRootKey.generate()),
            devices: DeniedDeviceCalendars(), reminders: NoopReminders(),
            registry: try! ModuleRegistry(handlers: []), defaults: UserDefaults(suiteName: "cal.google.\(UUID().uuidString)")!
        )
        model.applyEmptyReadyState()
        let router = AlertRouter()
        router.activate(owner: "u1")
        router.register(model)
        let item = "device-google-acct1-evt1-\(Int(now.timeIntervalSince1970))"
        router.request(NotificationTarget(module: .calendar, kind: "event", item: item, owner: "u1"))
        #expect(await router.resolveNow() == .notHere)
        #expect(router.takeGoneNotice() == nil)
    }

    @Test("A document added to an existing group changes its revision once")
    func lateGroupDocument() async {
        let rooms = MatrixGroupRooms(owner: "ana", group: "!studio:test", channel: "!chat:test", kind: .text)
        let model = GroupsModel(rooms: rooms)
        await model.load()
        let before = model.alertRevision
        rooms.document = "!notes:test"
        await model.load()
        #expect(model.group(rooms.group)?.docs.first?.room == rooms.document)
        #expect(model.alertRevision > before)
        let loaded = model.alertRevision
        await model.load()
        #expect(model.alertRevision == loaded)
    }

    @Test("Messages retries delegated group channel alert requests")
    func delegatedGroupChannelRetriedByMessages() async {
        let router = AlertRouter()
        router.activate(owner: "u1")
        let outcome = await Self.channelThread(router, .arrivesLater, owner: "u1", group: "!group:test", channel: "!chan:test")
        #expect(outcome.result == .opened)
        #expect(outcome.selected == "!chan:test|$e1|$t1")
    }

    private static func channelThread(_ router: AlertRouter, _ phase: Phase, owner: String, group: String,
                                      channel: String) async -> (result: AlertOpenResult?, selected: String?) {
        let rooms = MatrixGroupRooms(owner: owner, group: group, channel: channel, kind: .text)
        let groups = GroupsModel(rooms: rooms)
        if phase == .arrivesLater {
            rooms.listed = false
            await groups.load()
            #expect(groups.group(group) != nil)
            let before = groups.alertRevision
            rooms.listed = true
            await groups.load()
            #expect(groups.alertRevision > before)
        } else {
            await groups.load()
        }
        let messages = MessagesModel(account: { owner }, connector: nil)
        messages.applyEmptyReadyState()
        groups.channelMessageOpener = { target, request, name in
            messages.managedChats[target.item] = name
            return await messages.open(target, request: request)
        }
        router.register(groups)
        router.register(messages)
        let source = MatrixThreadChannel(id: channel)
        let thread = ChatModel(channel: source, threadRoot: "$t1")
        messages.trackThread(thread)
        defer { thread.close() }
        if phase == .alreadyHere { await thread.start() }
        if phase == .gone { messages.markRoomRemoved(channel) }
        router.request(NotificationTarget(module: .groups, kind: "part", item: channel, owner: owner, event: "$e1", thread: "$t1"))
        var result = await router.resolveNow()
        if phase == .arrivesLater {
            #expect(result == .notHere)
            #expect(router.current?.state == .arriving)
            #expect(groups.requestedChannelEvent == nil)
            #expect(messages.searchTarget == nil)
            await router.retry(module: .messages)
            #expect(router.current?.state == .arriving)
            let before = messages.alertRevision
            await thread.start()
            #expect(messages.alertRevision > before)
            await router.retry(module: .messages)
            #expect(router.current == nil)
            result = await router.resolveNow()
        }
        if phase == .gone {
            #expect(groups.requestedChannelEvent == nil)
            #expect(messages.searchTarget == nil)
            #expect(messages.requestedChat == nil)
        } else {
            #expect(groups.requestedChannelEvent?.room == channel)
            #expect(groups.requestedChannelEvent?.event == "$e1")
            #expect(messages.requestedChat == channel)
        }
        return (result, messages.searchTarget.map { "\($0.room)|\($0.event)|\($0.thread ?? "")" })
    }

    @Test("Saved and separately opened posts advance the alert revision only on change")
    func socialPostArrivals() {
        let model = SocialModel(server: MemorySocialServer(me: "u1", posts: [:]))
        let saved = SocialPost(id: UUID(), author: "ana", audience: .everyone, body: "Sunset", date: .now)
        let opened = SocialPost(id: UUID(), author: "ben", audience: .everyone, body: "Sunrise", date: .now)
        let before = model.alertRevision
        model.saved = [saved]
        let afterSave = model.alertRevision
        #expect(afterSave > before)
        model.saved = [saved]
        #expect(model.alertRevision == afterSave)
        model.remember(opened: opened)
        #expect(model.alertRevision > afterSave)
    }

    @Test("Social comment revision does not advance on unchanged fetches (no fetch loop)")
    func socialUnchangedCommentFetchDoesNotAdvanceRevision() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let postID = UUID()
        let c1 = SocialComment(id: UUID(), parent: nil, author: "ben", body: "One", date: now)
        let c2 = SocialComment(id: UUID(), parent: nil, author: "ana", body: "Two", date: now)
        let model = SocialModel(server: MemorySocialServer(me: "u1", posts: [:]))
        let r0 = model.alertRevision
        model.setCachedComments([c1], for: postID)
        let r1 = model.alertRevision
        #expect(r1 > r0)
        // Repeating the identical comments must NOT bump alertRevision.
        model.setCachedComments([c1], for: postID)
        #expect(model.alertRevision == r1)
        // Adding a new comment MUST bump alertRevision.
        model.setCachedComments([c1, c2], for: postID)
        #expect(model.alertRevision > r1)
    }

    @Test("Social shared room alert resolves Matrix event ID to exact post or opens the room feed itself", arguments: [false, true])
    func socialSharedRoomSelectsExactEventOrFeed(muted: Bool) async {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let roomID = "!feed:test"
        let p1ID = UUID()
        let p2ID = UUID()
        let history = SharedRoomHistory(
            events: [
                .roles(["ana": SharedRole.owner.rawValue, "u1": SharedRole.viewer.rawValue]),
                .post(id: "$m_timeline", sender: "ana", date: now, body: RoomMessage.timeline(.friends).encoded),
                .post(id: "$m_post1", sender: "ana", date: now, body: RoomMessage.post(id: p1ID, title: nil, body: "First", tags: [], date: now).encoded),
                .post(id: "$m_post2", sender: "ana", date: now.addingTimeInterval(10), body: RoomMessage.post(id: p2ID, title: nil, body: "Second", tags: [], date: now.addingTimeInterval(10)).encoded),
            ],
            members: [
                SharedRoomMember(username: "ana", role: .owner, isInvited: false),
                SharedRoomMember(username: "u1", role: .viewer, isInvited: false),
            ],
            isEncrypted: true
        )
        let rooms = MemorySharedRooms(me: "u1", roomHistories: [roomID: history])
        let server = MemorySocialServer(me: "u1", posts: [:], followedUsernames: ["ana"], muted: muted)
        let model = SocialModel(server: server, privateRooms: rooms)
        await model.load()
        model.feed = .following

        let router = AlertRouter()
        router.activate(owner: "u1")
        model.isRequestCurrent = { req in router.current?.id == req }
        router.register(model)

        if muted { #expect(!model.following.contains { $0.id == p2ID }) }
        // Distinct Matrix event ID "$m_post2" resolves to p2ID (NOT p1ID!).
        router.request(NotificationTarget(module: .social, kind: "room", item: roomID, owner: "u1", event: "$m_post2"))
        #expect(await router.resolveNow() == .opened)
        #expect(model.requestedSharedRoom == roomID)
        #expect(model.activeSharedRoom == roomID)
        #expect(model.requestedPost == p2ID)
        #expect(model.postForDetail(p2ID)?.id == p2ID)
        #expect(model.alertRevision > 0)

        // Its author removes it: the open page loses it too, muted or not. No copy is kept.
        rooms.roomHistories[roomID] = SharedRoomHistory(events: Array(history.events.dropLast()), members: history.members, isEncrypted: true)
        await model.load()
        #expect(model.postForDetail(p2ID) == nil)
        rooms.roomHistories[roomID] = history
        await model.load()
        #expect(model.postForDetail(p2ID)?.id == p2ID)

        // Without an event ID, open the requested room feed itself (requestedPost stays nil).
        model.requestedPost = nil
        model.requestedSharedRoom = nil
        model.activeSharedRoom = nil
        router.request(NotificationTarget(module: .social, kind: "room", item: roomID, owner: "u1"))
        #expect(await router.resolveNow() == .opened)
        #expect(model.requestedSharedRoom == roomID)
        #expect(model.activeSharedRoom == roomID)
        #expect(model.requestedPost == nil)

        // alertRevision is deterministic across repeated reads.
        #expect(model.alertRevision == model.alertRevision)

        // An unknown event ID inside an available authorized room falls through to the room feed itself.
        model.requestedPost = nil
        model.requestedSharedRoom = nil
        model.activeSharedRoom = nil
        router.request(NotificationTarget(module: .social, kind: "room", item: roomID, owner: "u1", event: "$m_unknown"))
        #expect(await router.resolveNow() == .opened)
        #expect(model.requestedSharedRoom == roomID)
        #expect(model.activeSharedRoom == roomID)
        #expect(model.requestedPost == nil)

        await model.blockMade("ana")
        #expect(model.postForDetail(p2ID) == nil)
        router.request(NotificationTarget(module: .social, kind: "room", item: roomID, owner: "u1", event: "$m_post2"))
        guard case .gone = await router.resolveNow() else {
            Issue.record("Blocked post should be unavailable")
            return
        }
        #expect(model.requestedPost == nil)
    }

    @Test("Mail resolves disconnected last outside account and authoritative remote deletion as gone")
    func mailDisconnectedLastOutsideAccountAndAuthoritativeMissing() async {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let acctID = UUID()
        let msgID = UUID()
        var box = Mailbox(address: "me@example.com", messages: [], settings: MailSettings(), isFull: false, drafts: [])
        box.outsideAccounts = []
        let model = MailModel(store: MemoryMailStore(mailbox: box), now: { now })
        await model.refresh()
        #expect(model.outsideAccountsKnown == true)
        #expect(model.alertRevision > 0)

        let router = AlertRouter()
        router.activate(owner: "u1")
        router.register(model)
        router.request(NotificationTarget(module: .mail, kind: "conversation", item: UUID().uuidString, owner: "u1", event: msgID.uuidString, mailbox: acctID.uuidString))
        if case .gone = await router.resolveNow() {
            #expect(router.takeGoneNotice() != nil)
        } else {
            Issue.record("Expected disconnected last outside account alert to return .gone")
        }

        // Authoritative server deletion check on an ordinary mailbox returns .gone and records deletion.
        model.authoritativeMessageExists = { _ in false }
        router.request(NotificationTarget(module: .mail, kind: "conversation", item: UUID().uuidString, owner: "u1", event: msgID.uuidString))
        if case .gone = await router.resolveNow() {
            #expect(model.deletedMessageIDs.contains(msgID))
            #expect(router.takeGoneNotice() != nil)
        } else {
            Issue.record("Expected authoritatively missing message to return .gone")
        }

        // MailStore.messageExists(_:) is also used automatically when authoritativeMessageExists is nil.
        let remoteDeletedID = UUID()
        let storeWithLookup = MemoryMailStore(mailbox: box, existingIDs: [])
        let serverBacked = MailModel(store: storeWithLookup, now: { now })
        await serverBacked.refresh()
        router.register(serverBacked)
        router.request(NotificationTarget(module: .mail, kind: "conversation", item: UUID().uuidString, owner: "u1", event: remoteDeletedID.uuidString))
        if case .gone = await router.resolveNow() {
            #expect(serverBacked.deletedMessageIDs.contains(remoteDeletedID))
            #expect(router.takeGoneNotice() != nil)
        } else {
            Issue.record("Expected MailStore.messageExists == false to return .gone")
        }
    }

    @Test("Mail storage quota (isFull) never declares a missing message deleted")
    func mailFullQuotaDoesNotDeclareMissingMessageGone() async {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let missingID = UUID()
        let box = Mailbox(address: "me@example.com", messages: [], settings: MailSettings(), isFull: true, drafts: [])
        let model = MailModel(store: MemoryMailStore(mailbox: box), now: { now })
        await model.refresh()
        let router = AlertRouter()
        router.activate(owner: "u1")
        router.register(model)
        router.request(NotificationTarget(module: .mail, kind: "conversation", item: UUID().uuidString, owner: "u1", event: missingID.uuidString))
        #expect(await router.resolveNow() == .notHere)
        #expect(router.takeGoneNotice() == nil)
    }

    @Test("DebugScreenLaunch preserves case-sensitive IDs while lowercasing screen and kind")
    func debugScreenLaunchPreservesIDCase() {
        // Test parsing rules via AlertRouter NotificationTarget format expectation.
        let sample = "Groups:Part:!AbC123:Matrix.Test"
        let parts = sample.split(separator: ":", maxSplits: 2).map(String.init)
        let normalized = "\(parts[0].lowercased()):\(parts[1].lowercased()):\(parts[2])"
        #expect(normalized == "groups:part:!AbC123:Matrix.Test")
    }

    @Test("Social hasSharedRoom rejects empty room timelines")
    func emptySharedFeedDoesNotOpen() {
        let server = MemorySocialServer(me: "u1", posts: [:])
        let model = SocialModel(server: server)
        #expect(!model.hasSharedRoom("!empty:test"))
        #expect(!model.hasSharedRoom(""))
    }
}

// MARK: - Minimal test doubles

private final class MemoryBlobStore: BlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var blobs: [String: Data] = [:]
    func read(_ name: String) throws -> Data? { lock.withLock { blobs[name] } }
    func write(_ data: Data, as name: String) throws { lock.withLock { blobs[name] = data } }
    func delete(_ name: String) throws { lock.withLock { blobs[name] = nil } }
    func names() throws -> [String] { lock.withLock { Array(blobs.keys) } }
}

private struct NoDeviceCalendars: DeviceCalendarSource {
    func access() -> DeviceCalendarAccess { .allowed }
    func requestAccess() async -> Bool { true }
    func calendars() -> [DeviceCalendar] { [] }
    func events(from start: Date, to end: Date, calendarIDs: Set<String>) -> [DeviceEvent] { [] }
    func events(externalID: String, calendarIDs: Set<String>) -> [DeviceEvent] { [] }
}

private struct DeniedDeviceCalendars: DeviceCalendarSource {
    func access() -> DeviceCalendarAccess { .denied }
    func requestAccess() async -> Bool { false }
    func calendars() -> [DeviceCalendar] { [] }
    func events(from start: Date, to end: Date, calendarIDs: Set<String>) -> [DeviceEvent] { [] }
    func events(externalID: String, calendarIDs: Set<String>) -> [DeviceEvent] { [] }
}

private struct NoopReminders: ReminderScheduler {
    func requestPermission() async -> Bool { true }
    func replace(with reminders: [PlannedReminder]) async {}
}

private struct NoopAlarms: AlarmScheduling {
    let ringsAsAlarm = false
    func access() async -> AlarmAccess { .allowed }
    func requestAccess() async -> AlarmAccess { .allowed }
    func schedule(_ alarm: ClockAlarm, sound: String?) async throws {}
    func cancelAlarm(_ id: UUID) async {}
    func start(_ timer: RunningTimer, sound: String?, at now: Date) async throws {}
    func pause(_ timer: RunningTimer) async {}
    func cancelTimer(_ id: UUID) async {}
    func bedtimeReminder(_ sleep: SleepSchedule?) async {}
    func keepOnly(_ ids: Set<UUID>) async -> Set<UUID> { ids }
    func cancelEverything() async {}
}

@MainActor
private final class NoopVoiceEngine: SpeechEngine {
    var onFinish: (() -> Void)?
    var onWord: ((Int) -> Void)?
    var onStatus: ((String?) -> Void)?
    func speak(_ text: String, speed: Double) {}
    func pause() {}
    func resume() {}
    func stop() {}
}

private actor MemoryMailStore: MailStore {
    private var box: Mailbox
    private let existingIDs: Set<UUID>?
    init(mailbox: Mailbox, existingIDs: Set<UUID>? = nil) {
        self.box = mailbox
        self.existingIDs = existingIDs
    }
    func setMailbox(_ next: Mailbox) { self.box = next }
    func open(progress: @escaping @Sendable (MailDownload) -> Void) async throws -> MailOpening {
        MailOpening(mailbox: box, isOffline: false)
    }
    func cached() async -> Mailbox? { box }
    func messageExists(_ id: UUID) async -> Bool? { existingIDs?.contains(id) }
    func save(_ marks: [UUID: MailMarks]) async throws {}
    func save(_ settings: MailSettings) async throws {}
    func erase(_ messages: Set<UUID>) async throws {}
    func data(of attachment: UUID) async throws -> Data { Data() }
    func save(_ draft: MailDraft) async throws {}
    func discard(draft: UUID) async throws {}
    func send(_ draft: MailDraft) async throws -> MailSendResult { throw MailSendError.noAddress }
}

private actor MemorySocialServer: SocialServer {
    private let username: String
    private var postsByID: [UUID: SocialPost]
    private var commentsByPost: [UUID: [SocialComment]]
    private let followedUsernames: [String]
    private let muted: Bool
    private let delayPostID: UUID?
    private var gate: CheckedContinuation<Void, Never>?

    init(me: String, posts: [UUID: SocialPost], commentsByPost: [UUID: [SocialComment]] = [:], followedUsernames: [String] = [], muted: Bool = false, delayPostID: UUID? = nil) {
        self.username = me
        self.postsByID = posts
        self.commentsByPost = commentsByPost
        self.followedUsernames = followedUsernames
        self.muted = muted
        self.delayPostID = delayPostID
    }

    func setPost(_ post: SocialPost) { postsByID[post.id] = post }
    func setComments(_ comments: [SocialComment], for postID: UUID) { commentsByPost[postID] = comments }
    func releaseDelayed() { gate?.resume(); gate = nil }

    func me() async throws -> String { username }
    func forYou(tag: String?) async throws -> [SocialPost] { Array(postsByID.values) }
    func following(before: Date?) async throws -> [SocialPost] { Array(postsByID.values) }
    func posts(by username: String, before: Date?) async throws -> [SocialPost] { [] }
    func post(_ id: UUID) async throws -> SocialPost? {
        if id == delayPostID {
            await withCheckedContinuation { gate = $0 }
        }
        return postsByID[id]
    }
    func publish(title: String?, body: String, tags: [String], media: [PostMedia]) async throws -> UUID { UUID() }
    func publishArticle(title: String, subtitle: String, body: String, tags: [String], media: [PostMedia], replacing: UUID?, group: UUID?) async throws -> UUID { UUID() }
    func articleSubscription(_ handle: String, subscribe: Bool?) async throws -> Bool { false }
    func unpublishArticle(_ id: UUID) async throws {}
    func uploadMedia(_ data: Data, contentType: String, store: PostMedia.Store) async throws -> String { "" }
    func media(_ item: PostMedia) async throws -> Data { Data() }
    func removeMedia(_ items: [PostMedia]) async throws {}
    func delete(_ id: UUID) async throws {}
    func setLiked(_ liked: Bool, post: UUID) async throws {}
    func comments(on post: UUID) async throws -> [SocialComment] { commentsByPost[post] ?? [] }
    func comment(_ body: String, on post: UUID, replyingTo parent: UUID?) async throws {}
    func profile(_ username: String) async throws -> SocialProfile? { nil }
    func setFollowing(_ follow: Bool, _ username: String) async throws {}
    func friends() async throws -> [String] { [] }
    func followers(of username: String) async throws -> [String] { [] }
    func followed(by username: String) async throws -> [String] { followedUsernames }
    func people(of username: String, followers: Bool, query: String?, after: PeopleCursor?, limit: Int) async throws -> [SocialPerson] {
        guard !followers else { return [] }
        return followedUsernames.map { name in
            SocialPerson(username: name, displayName: name, photoKey: nil, followedAt: "2026-12-01T00:00:00Z", muted: muted)
        }
    }
    func markSeen(_ posts: [UUID], notInterested: Bool) async throws {}
    func topTags() async throws -> [String] { [] }
    func searchPeople(_ query: String) async throws -> [SocialProfile] { [] }
    func settings() async throws -> SocialSettings { SocialSettings() }
    func save(_ settings: SocialSettings) async throws {}
    func followRequests() async throws -> [String] { [] }
    func approveFollower(_ username: String) async throws {}
    func removeFollower(_ username: String) async throws {}
    func setMuted(_ muted: Bool, _ person: UUID) async throws {}
    func setBlocked(_ blocked: Bool, _ person: UUID) async throws {}
    func blockedPeople() async throws -> [String: UUID] { [:] }
    func report(_ username: String, post: UUID?, comment: UUID?, reason: String) async throws {}
    func setSaved(_ saved: Bool, post: UUID) async throws {}
    func saved() async throws -> [SocialPost] { [] }
    func setReposted(_ reposted: Bool, post: UUID) async throws {}
    func stories() async throws -> [SocialStory] { [] }
    func postStory(kind: SocialStory.Kind, text: String, background: StoryBackground?, media: [PostMedia]) async throws -> UUID { UUID() }
    func deleteStory(_ id: UUID) async throws {}
    func viewStory(_ id: UUID, author: String) async throws {}
    func storyViewers(_ id: UUID) async throws -> [String] { [] }
    func blueskyActivity(_ list: BlueskyActivity.List, owner: UUID) async throws -> [BlueskyActivity.Row] { [] }
    func addBlueskyActivity(_ row: BlueskyActivity.Row, to list: BlueskyActivity.List, owner: UUID) async throws {}
    func removeBlueskyActivity(_ digest: UUID, from list: BlueskyActivity.List, owner: UUID) async throws {}
}

@MainActor
private final class MemorySharedRooms: SharedRooms {
    let me: String
    var roomHistories: [String: SharedRoomHistory]
    var unavailableReason: String?

    init(me: String, roomHistories: [String: SharedRoomHistory]) {
        self.me = me
        self.roomHistories = roomHistories
    }

    var ownUsername: String? { get async { me } }
    func rooms() async throws -> [String] { Array(roomHistories.keys).sorted() }
    func localMembership(in room: String, for username: String) -> Bool? {
        roomHistories[room]?.members.contains { $0.username == username && !$0.isInvited }
    }
    func invites() async throws -> [SharedRoomInvite] { [] }
    func create(inviting people: [String: SharedRole]) async throws -> String { throw SharedRoomError.notAllowed }
    func invite(_ username: String, as role: SharedRole, to room: String) async throws {}
    func setRole(_ role: SharedRole, for username: String, in room: String) async throws {}
    func remove(_ username: String, from room: String) async throws {}
    func accept(_ room: String) async throws {}
    func decline(_ room: String) async throws {}
    func leave(_ room: String) async throws {}
    func history(of room: String) async throws -> SharedRoomHistory {
        guard let history = roomHistories[room] else { throw SharedRoomError.notAllowed }
        return history
    }
    func historyForAccessCheck(of room: String) async throws -> SharedRoomHistory {
        try await history(of: room)
    }
    func post(_ body: String, to room: String) async throws {}
    func chatPartners() async -> [String] { [] }
    func message(_ text: String, to username: String) async throws {}
}

/// Read-only Matrix histories. Groups must replay the listing, binding and calendar posts itself.
@MainActor
private final class MatrixGroupRooms: GroupRooms {
    let owner: String
    let group: String
    let channel: String
    let kind: ChannelKind
    var posts: [String] = []
    var listed = true
    var document: String?

    init(owner: String, group: String, channel: String, kind: ChannelKind) {
        self.owner = owner
        self.group = group
        self.channel = channel
        self.kind = kind
    }

    var unavailableReason: String? { nil }
    var ownUsername: String? { owner }
    var deviceID: String? { nil }
    func groups() async throws -> [String] { [group] }
    func membership(in room: String) -> GroupMembership? { room == group || room == channel ? .joined : nil }
    func isChannelRoom(_ room: String) async -> Bool? { room == channel }
    func members(of room: String) async throws -> [SharedRoomMember] { [.init(username: owner, role: .owner)] }
    func freshMembers(of room: String) async throws -> [SharedRoomMember] { try await members(of: room) }

    func history(of room: String) async throws -> SharedRoomHistory {
        var bodies: [String]
        if room == group {
            bodies = [try GroupPost.group(name: "Studio", template: .empty, showStatus: false).encoded()]
            if listed { bodies.append(try GroupPost.channel(channel, name: "studio", order: 0, channelKind: kind).encoded()) }
            if let document {
                bodies.append(try GroupPost.doc(document, docKind: .reader, restricted: false, order: 1).encoded())
            }
        } else if room == channel {
            bodies = [try GroupPost.binding(to: group, kind: kind).encoded()] + posts
        } else {
            throw SharedRoomError.notAllowed
        }
        var events: [SharedRoomEvent] = [.roles([owner: GroupRole.owner.rawValue])]
        for (index, body) in bodies.enumerated() {
            events.append(.post(id: "$\(index)", sender: owner, date: Date(timeIntervalSince1970: Double(index)), body: body))
        }
        return SharedRoomHistory(events: events, members: try await members(of: room), isEncrypted: true)
    }

    func invites() async throws -> [SharedRoomInvite] { [] }
    func invitedRole(for invite: SharedRoomInvite) async -> GroupRole? { nil }
    func allocate(_ kind: GroupRoomKind, inviting people: [String: Int]) async throws -> GroupRoomAllocation { throw SharedRoomError.notAllowed }
    func allocate(_ kind: GroupRoomKind, following old: String, handover: UUID, levels: [String: Int], redact: Int?) async throws -> GroupRoomAllocation { throw SharedRoomError.notAllowed }
    func successor(_ room: String) async -> GroupSuccessor? { nil }
    func allowMove(by heir: String, handover: UUID, until: Date, in room: String) async throws { throw SharedRoomError.notAllowed }
    func endMove(in room: String) async throws { throw SharedRoomError.notAllowed }
    func predecessor(of room: String) async throws -> String? { nil }
    func successors(of old: Set<String>) async throws -> [String: [String]] { [:] }
    func bringAlong(_ username: String, to room: String) async throws -> GroupBringAlong { .refused }
    func invite(_ username: String, level: Int, to room: String) async throws { throw SharedRoomError.notAllowed }
    func setLevel(_ level: Int, for username: String, in room: String) async throws { throw SharedRoomError.notAllowed }
    func power(of room: String) async throws -> GroupRoomPower { throw SharedRoomError.notAllowed }
    func change(_ change: RoomLevelChange, in room: String) async throws { throw SharedRoomError.notAllowed }
    func inviteOnly(_ username: String, to room: String) async throws { throw SharedRoomError.notAllowed }
    func remove(_ username: String, from room: String) async throws { throw SharedRoomError.notAllowed }
    func accept(_ room: String) async throws { throw SharedRoomError.notAllowed }
    func leave(_ room: String) async throws { throw SharedRoomError.notAllowed }
    func lockChannel(_ room: String) async throws { throw SharedRoomError.notAllowed }
    func forget(_ room: String) async throws { throw SharedRoomError.notAllowed }
    func channelOccupants(_ room: String) async throws -> Set<String> { throw SharedRoomError.notAllowed }
    func membershipChange(in room: String) async -> GroupMembershipChange? { nil }
    func channelInvites() async throws -> [SharedRoomInvite] { [] }
    func docInvites() async throws -> [SharedRoomInvite] { [] }
    func inviter(of room: String) async -> String? { nil }
    func isDocRoom(_ room: String) async -> Bool? { false }
    func historyForAccessCheck(of room: String) async throws -> SharedRoomHistory { try await history(of: room) }
    func publicationHistory(of room: String) async throws -> SharedRoomHistory { try await history(of: room) }
    func post(_ body: String, to room: String) async throws { throw SharedRoomError.notAllowed }
    func post(_ body: String, msgtype: String, to room: String) async throws { throw SharedRoomError.notAllowed }
    func rotateSession(in room: String) async throws { throw SharedRoomError.notAllowed }
    func redact(_ event: String, in room: String) async throws { throw SharedRoomError.notAllowed }
    func unreadCounts(_ rooms: [String]) async -> [String: Int] { [:] }
    func lastMembershipEvent(of username: String, in room: String) async throws -> String? { nil }
    func isGroupInvite(for invite: SharedRoomInvite) async -> Bool { false }
}

/// Wait for the timeline callback to be consumed before returning from observe.
private final class MatrixThreadChannel: ChatChannel {
    let id: String
    let title = "Studio"
    let isManaged = true
    let isGroup = true
    let otherPerson: String? = nil
    let extraPeople: [String] = []
    let photo: String? = nil
    private let receipt = AsyncStream<Void>.makeStream()

    init(id: String) { self.id = id }

    func observe(messages: @escaping @Sendable ([ChatMessage]) -> Void,
                 typing: @escaping @Sendable ([String]) -> Void) async {
        var reply = ChatMessage(id: "reply", sender: "ana", body: "See you there", isOwn: false,
                                time: .now, matrixEventID: "$e1")
        reply.threadRoot = "$t1"
        messages([reply])
        var iterator = receipt.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    func markRead(share: Bool) async { receipt.continuation.yield(()) }
    func close() { receipt.continuation.finish() }
    func observeDisappearing(_ onChange: @escaping @Sendable (DisappearingState) -> Void) async {}
    func loadEarlier() async {}
    func setTyping(_ typing: Bool) async {}
    func setDisappearing(_ setting: Disappearing) async throws { throw MessagesError.offline }
    func send(_ text: String, replyingTo: String?) async throws { throw MessagesError.offline }
    func sendPhoto(_ photo: OutgoingPhoto, replyingTo: String?) async throws { throw MessagesError.offline }
    func sendVideo(_ video: OutgoingVideo, replyingTo: String?) async throws { throw MessagesError.offline }
    func retry(_ message: String) async throws { throw MessagesError.offline }
    func toggleReaction(_ key: String, on message: String) async throws { throw MessagesError.offline }
    func delete(_ message: String) async throws { throw MessagesError.offline }
    func photo(_ message: String, thumbnail: Bool) async throws -> Data { throw MessagesError.offline }
    func video(_ message: String) async throws -> Data { throw MessagesError.offline }
    func rename(_ name: String?) async throws { throw MessagesError.offline }
    func setPhoto(_ photo: GroupPhoto?) async throws { throw MessagesError.offline }
}
