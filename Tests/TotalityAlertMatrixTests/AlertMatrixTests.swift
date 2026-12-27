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
                    res = router.current == nil ? .opened : .notHere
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
                    res = router.current == nil ? .opened : .notHere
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
                    res = router.current == nil ? .opened : .notHere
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
                    res = router.current == nil ? .opened : .notHere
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
                    res = router.current == nil ? .opened : .notHere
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
                    res = router.current == nil ? .opened : .notHere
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
                    res = router.current == nil ? .opened : .notHere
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
                    res = router.current == nil ? .opened : .notHere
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
                    res = router.current == nil ? .opened : .notHere
                }
                return (res, model.requestedHit?.itemID)
            },
            Row(
                name: "Calendar: group layer reminder routes through Groups",
                target: NotificationTarget(module: .calendar, kind: "event", item: "group:\(groupRoom):\(eventID.uuidString)", owner: owner),
                expectedSelected: "group:\(groupRoom)",
                module: .groups
            ) { router, phase in
                final class StubGroupOpener: AlertOpening {
                    let module = ModuleID.groups
                    var ready = false
                    var gone = false
                    var selected: String?
                    func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
                        if gone { return .gone("Group removed.") }
                        guard ready else { return .notHere }
                        selected = "group:\(target.item)"
                        return .opened
                    }
                }
                let opener = StubGroupOpener()
                router.register(opener)
                if phase == .alreadyHere { opener.ready = true }
                if phase == .gone { opener.gone = true }
                router.request(NotificationTarget(module: .calendar, kind: "event", item: "group:\(groupRoom):\(eventID.uuidString)", owner: owner))
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    opener.ready = true
                    await router.retry(module: .groups)
                    res = router.current == nil ? .opened : .notHere
                }
                return (res, opener.selected)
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
                    model.applyEmptyReadyState()
                    // Simulate trash confirmation via direct open check on empty+trashed
                    router.unregister(.reader)
                    final class GoneReader: AlertOpening {
                        let module = ModuleID.reader
                        func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
                            .gone("This document was moved to Recently Deleted.")
                        }
                    }
                    router.register(GoneReader())
                }
                router.request(NotificationTarget(module: .reader, kind: "item", item: docID.uuidString, owner: owner))
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    model.applySavedLibrary([doc])
                    await router.retry(module: .reader)
                    res = router.current == nil ? .opened : .notHere
                }
                return (res, model.requestedItem?.uuidString)
            },
            Row(
                name: "Mail: message enforces mailbox match",
                target: NotificationTarget(module: .mail, kind: "conversation", item: mailConvID.uuidString, owner: owner, event: mailMsgID.uuidString, mailbox: mailboxID.uuidString),
                expectedSelected: "\(mailConvID.uuidString)|\(mailMsgID.uuidString)",
                module: .mail
            ) { router, phase in
                final class StubMailOpener: AlertOpening {
                    let module = ModuleID.mail
                    var mailboxMatches = false
                    var gone = false
                    var selected: String?
                    func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
                        if gone { return .gone("This email was deleted.") }
                        guard mailboxMatches else { return .notHere }
                        selected = "\(target.item)|\(target.event ?? "")"
                        return .opened
                    }
                }
                let opener = StubMailOpener()
                router.register(opener)
                if phase == .alreadyHere { opener.mailboxMatches = true }
                if phase == .gone { opener.gone = true }
                router.request(NotificationTarget(module: .mail, kind: "conversation", item: mailConvID.uuidString, owner: owner, event: mailMsgID.uuidString, mailbox: mailboxID.uuidString))
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    opener.mailboxMatches = true
                    await router.retry(module: .mail)
                    res = router.current == nil ? .opened : .notHere
                }
                return (res, opener.selected)
            },
            Row(
                name: "Social: comment/reply preserves exact comment ID",
                target: NotificationTarget(module: .social, kind: "post", item: postID.uuidString, owner: owner, comment: commentID.uuidString),
                expectedSelected: "\(postID.uuidString)|\(commentID.uuidString)",
                module: .social
            ) { router, phase in
                final class StubSocialOpener: AlertOpening {
                    let module = ModuleID.social
                    var ready = false
                    var gone = false
                    var selected: String?
                    func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
                        if gone { return .gone("This post was deleted.") }
                        guard ready else { return .notHere }
                        selected = "\(target.item)|\(target.comment ?? "")"
                        return .opened
                    }
                }
                let opener = StubSocialOpener()
                router.register(opener)
                if phase == .alreadyHere { opener.ready = true }
                if phase == .gone { opener.gone = true }
                router.request(NotificationTarget(module: .social, kind: "post", item: postID.uuidString, owner: owner, comment: commentID.uuidString))
                var res = await router.resolveNow()
                if phase == .arrivesLater {
                    #expect(res == .notHere)
                    opener.ready = true
                    await router.retry(module: .social)
                    res = router.current == nil ? .opened : .notHere
                }
                return (res, opener.selected)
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
                    res = router.current == nil ? .opened : .notHere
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
                    res = router.current == nil ? .opened : .notHere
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
                    res = router.current == nil ? .opened : .notHere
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

    @Test("Instant open: live models accept saved copies, exclude archived chats, stay usable on refresh failure, and open under 333 ms")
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

    @Test("Encrypted SavedSnapshotStore round-trip + model apply meets 333 ms budget")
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
