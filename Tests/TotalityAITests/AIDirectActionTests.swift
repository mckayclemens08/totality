import Foundation
import Testing
import TotalityCore
@testable import TotalityAI

/// Steps Ask recognises from the person's own words (X49 to X60). The model never plans these.
struct AIDirectActionTests {
    static let now = Date(timeIntervalSince1970: 1_797_940_800)
    static var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .gmt; return c }

    static let tasks = [
        AIContextItem(id: "t1", module: .tasks, title: "Charge headlamps", metadata: ["completed": "1", "list": "Camp"]),
        AIContextItem(id: "t2", module: .tasks, title: "Patch sleeping pad", metadata: ["completed": "1", "list": "Camp"]),
        AIContextItem(id: "t3", module: .tasks, title: "Buy rope", metadata: ["completed": "0", "list": "Camp"]),
        AIContextItem(id: "l1", module: .tasks, title: "Archive", metadata: ["isList": "1"]),
        AIContextItem(id: "l2", module: .tasks, title: "Winter Trip", metadata: ["isList": "1"]),
    ]

    func resolve(_ question: String, _ context: [ModuleID: [AIContextItem]], about: AIContextItem? = nil,
                 propose: Set<ModuleID> = Set(AIAccessGrant.emptyGrants.keys)) -> AIResolution {
        AIStepResolver.resolve(AIPlanner.heuristicSteps(question: question, about: about), question: question, about: about,
                               context: context, propose: propose, now: Self.now, calendar: Self.calendar)
    }

    @Test(arguments: [
        ("Add buy stove fuel to Winter Trip", "add_to_list"),
        ("Add buy stove fuel to my tasks", "add_to_list"),
        ("Move my completed camp tasks to Archive", "move_tasks"),
        ("Share Winter Gear List with @claire as editor", "share_doc"),
        ("Send the 3 sunrise ridge photos from Nov 14 to Hannah", "send_photos"),
        ("Send Hannah the last 3 photos", "send_photos"),
        ("Reply to Nora's post that the road opened at 7 AM", "reply_post"),
        ("Play my Trail Drive playlist", "play_now"),
        ("Turn off my 5:30 AM hike alarm", "toggle_alarm"),
        ("Call David Morales", "call_person"),
        ("Who should I call this week?", "suggest_calls"),
        ("Start my Deep focus timer", "start_preset"),
        ("Log lunch oatmeal 420 kcal", "log_food"),
        ("Raise protein goal to 150 g", "set_goal"),
    ])
    func recognisesThePersonsWords(question: String, tool: String) {
        #expect(AIIntentGuard.instructions(question).map(\.tool) == [tool])
    }

    /// Words that look close but belong to the steps the model already plans.
    @Test(arguments: [
        ("Text Jules the photos are ready to send", "draft_message"),
        ("Send Jules a message about the photos to print", "draft_message"),
        ("Tell Jules I'll call and update him", "draft_message"),
        ("Add a task to call Sam", "add_task"),
        ("Move my dentist task to Friday", "reschedule_task"),
        ("Reply to Sam's email", "reply_email"),
        ("Play Alpine Morning next", "queue_track"),
        ("Set an alarm for 7 AM", "set_alarm"),
        ("Start a 25 minute timer", "start_timer"),
        ("Reply to Sam saying I'll post it tomorrow", "reply_email"),
    ])
    func leavesPlannedStepsAlone(question: String, tool: String) {
        let found = AIIntentGuard.instructions(question)
        #expect(found.map(\.tool) == [tool])
        #expect(found.first?.text == question)
    }

    @Test func onePartThatCannotBeDoneLeavesTheOther() throws {
        let result = resolve("Add buy stove fuel to my tasks and move my completed tasks to Nowhere", [.tasks: Self.tasks])
        #expect(result.notes == ["There’s no list called “Nowhere”."])
        let add = try #require(result.proposals.first)
        #expect(result.proposals.count == 1)
        #expect(add.body == "Buy stove fuel" && add.subtitle == "Inbox" && add.metadata["listID"] == nil)
    }

    @Test func aFileIsSentNotShared() {
        let file = AIContextItem(id: "f1", module: .reader, title: "Kiln schedule", metadata: ["file": "1"])
        let result = resolve("Share Kiln schedule with @claire", [.reader: [file]])
        #expect(result.proposals.isEmpty)
        #expect(result.notes == ["“Kiln schedule” is a file. Send it from the Reader or a chat’s + menu."])
    }

    @Test func readOnlyAccessSaysHowToAllowTheChange() async throws {
        for (question, module, name) in [("Log lunch oatmeal 420 kcal", ModuleID.health, "Health"), ("Add a task to buy rope", .tasks, "Tasks")] {
            let reply = try await LocalOpenModelEngine().answerInScope(question: question, about: nil, grantedRead: [module], grantedPropose: [],
                context: [module: [AIContextItem(id: "x", module: module, title: "Something")]], now: Self.now)
            #expect(reply.answer.hasPrefix(AIStepResolver.needsAct(name)))
        }
    }

    @Test func movesCompletedTasksAndAddsToAnotherList() throws {
        let result = resolve("Move my completed camp tasks to Archive and add buy stove fuel to Winter Trip", [.tasks: Self.tasks])
        #expect(result.proposals.map(\.kind) == [.moveTasks, .createTask])
        let move = try #require(result.proposals.first)
        #expect(move.itemIDs == ["t1", "t2"])
        #expect(move.subtitle == "Camp → Archive")
        #expect(move.metadata["listID"] == "l1")
        let add = try #require(result.proposals.last)
        #expect(add.body == "Buy stove fuel")
        #expect(add.metadata["listID"] == "l2")
        #expect(resolve("Move my tasks to Nowhere", [.tasks: Self.tasks]).notes == ["There’s no list called “Nowhere”."])
        let there = AIContextItem(id: "t9", module: .tasks, title: "Pack wool socks", metadata: ["completed": "1", "list": "Inbox"])
        #expect(resolve("Move my completed tasks to inbox", [.tasks: [there]]).notes == ["Already in Inbox."])
    }

    @Test func sharingADocNamesThePersonAndTheirAccess() throws {
        let docs = [AIContextItem(id: "d1", module: .reader, title: "Winter Gear List"), AIContextItem(id: "d2", module: .reader, title: "Taxes")]
        let share = try #require(resolve("Share Winter Gear List with @claire as editor", [.reader: docs]).proposals.first)
        #expect(share.kind == .shareDoc && share.metadata["itemID"] == "d1" && share.metadata["role"] == "edit")
        #expect(share.recipientOrTarget == "@claire")
        #expect(share.consequence?.contains("@claire") == true)
        #expect(share.kind.isOutward && !share.kind.isReversible)
        #expect(resolve("Share Winter Gear List with @claire", [.reader: docs]).proposals.first?.metadata["role"] == "view")
        // A name only works for one person you already chat with.
        let two = [AIContextItem(id: "c1", module: .messages, title: "Claire Okafor", metadata: ["handle": "claire"]),
                   AIContextItem(id: "c2", module: .messages, title: "Claire Reed", metadata: ["handle": "claire2"])]
        #expect(resolve("Share Winter Gear List with Claire", [.reader: docs, .messages: two]).proposals.isEmpty)
        #expect(resolve("Share Winter Gear List with Claire", [.reader: docs, .messages: [two[0]]]).proposals.first?.metadata["handle"] == "claire")
    }

    @Test func aDocGoesToWhoeverComesAfterWith() {
        let docs = [AIContextItem(id: "d1", module: .reader, title: "Winter Gear List")]
        func handle(_ question: String) -> String? { resolve(question, [.reader: docs]).proposals.first?.metadata["handle"] }
        #expect(handle("Share Winter Gear List from @alex with @jules") == "jules")
        #expect(handle("Share Winter Gear List with @jules from @alex") == "jules")
        #expect(handle("Share Winter Gear List with @jules and @sam") == nil)
        #expect(handle("Share Winter Gear List from @alex") == nil)
    }

    @Test func aMessageGoesToTheNameAfterSend() {
        let chats = [AIContextItem(id: "c1", module: .messages, title: "Jules Park"), AIContextItem(id: "c2", module: .messages, title: "Sam Ortiz")]
        func to(_ question: String) -> String? {
            resolve(question, [.messages: chats]).proposals.first?.recipientOrTarget
        }
        #expect(to("Send Jules a message saying the gate is open") == "Jules Park")
        #expect(to("Send a message to Sam saying the gate is open") == "Sam Ortiz")
    }

    @Test func aChangeToAGoalIsNotTheGoal() {
        let goals = [AIContextItem(id: "goals", module: .health, title: "Goals", metadata: ["protein": "120"])]
        #expect(resolve("Raise my protein goal by 20", [.health: goals]).proposals.isEmpty)
        #expect(resolve("Raise my protein goal to 140", [.health: goals]).proposals.first?.metadata["value"] == "140.0")
    }

    @Test func dictatedWordsKeepTheirOwnQuotes() {
        #expect(AIStepResolver.messageText("", question: #"Tell Jules saying Please reply with "yes""#) == #"Please reply with "yes""#)
        #expect(AIStepResolver.messageText("", question: #"Tell Jules saying "On my way""#) == "On my way")
    }

    @Test func photosGoToOnePersonWithACount() throws {
        let photos = (1...5).map { AIContextItem(id: "p\($0)", module: .photos, title: "Photo", date: Self.now) }
        let chat = [AIContextItem(id: "c1", module: .messages, title: "Hannah Bell", metadata: ["handle": "hannah"])]
        let send = try #require(resolve("Send Hannah the last 3 photos", [.photos: photos, .messages: chat]).proposals.first)
        #expect(send.itemIDs == ["p1", "p2", "p3"])
        #expect(send.recipientOrTarget == "@hannah")
        #expect(send.isValid(body: send.body))
        #expect(resolve("Send @jules the photo with @alex", [.photos: photos]).proposals.first?.recipientOrTarget == "@jules")
        // "Share this" on an open photo sends that photo.
        let one = resolve("Share this with @hannah", [:], about: photos[4])
        #expect(one.proposals.first?.kind == .sendPhotos && one.proposals.first?.itemIDs == ["p5"])
    }

    /// Photos and mail are in the past, so a day without a year is the last one.
    @Test func aDayForPhotosIsTheLastOne() throws {
        let grant = try #require(AIAccessGrant.emptyGrants[.photos])
        func day(_ question: String) -> DateComponents? {
            AIReadAccess(grant: grant, question: question).requestedPastDay(now: Self.now, calendar: Self.calendar)
                .map { Self.calendar.dateComponents([.year, .month, .day], from: $0) }
        }
        // `now` is 22 December 2026.
        #expect(day("Send Hannah the photos from Nov 14") == DateComponents(year: 2026, month: 11, day: 14))
        #expect(day("Send Hannah the photos from Dec 30") == DateComponents(year: 2025, month: 12, day: 30))
        #expect(day("Send Hannah the photos from yesterday") == DateComponents(year: 2026, month: 12, day: 21))
        #expect(day("Send Hannah the photos from today") == DateComponents(year: 2026, month: 12, day: 22))
    }

    @Test func aReplyIsNeverANewPost() throws {
        let posts = [AIContextItem(id: "s1", module: .social, title: "Is the gate open yet?", metadata: ["author": "nora", "name": "Nora Diaz", "public": "1"])]
        let reply = try #require(resolve("Reply to Nora's post saying it opened at 7 AM", [.social: posts]).proposals.first)
        #expect(reply.kind == .replyPost)
        #expect(reply.body.lowercased().contains("it opened at 7 am"))
        #expect(reply.metadata["quote"] == "Is the gate open yet?")
        #expect(reply.consequence?.contains("not encrypted") == true)
        #expect(reply.kind.isOutward && reply.kind.isEditable)
    }

    @Test func alarmsMatchTheTimeAndPresetsTheirName() throws {
        let clock = [
            AIContextItem(id: "a1", module: .clock, title: "Trailhead", detail: "5:30 AM", metadata: ["alarm": "1", "on": "1", "time": "5:30"]),
            AIContextItem(id: "a2", module: .clock, title: "Work", detail: "7:00 AM", metadata: ["alarm": "1", "on": "1", "time": "7:00"]),
            AIContextItem(id: "p1", module: .clock, title: "Deep focus", detail: "25:00", metadata: ["preset": "1500"]),
        ]
        let off = try #require(resolve("Turn off my 5:30 AM hike alarm", [.clock: clock]).proposals.first)
        #expect(off.metadata["itemID"] == "a1" && off.metadata["on"] == "0" && off.subtitle == "On → Off")
        #expect(resolve("Turn on my 5:30 AM alarm", [.clock: clock]).notes == ["That alarm is already on."])
        #expect(resolve("Turn off my alarm", [.clock: clock]).choices.count == 2)
        let timer = try #require(resolve("Start my Deep focus timer", [.clock: clock]).proposals.first)
        #expect(timer.kind == .startTimer && timer.metadata["seconds"] == "1500")
    }

    @Test func callingStopsForApprovalAndSaysItIsNotEncrypted() throws {
        let people = [AIContextItem(id: "k1", module: .contacts, title: "David Morales",
                                    metadata: ["phones": "Mobile\t+1 (801) 555-0148\nWork\t801 555 0111", "birthdayIn": "2"])]
        let choices = resolve("Call David Morales", [.contacts: people])
        #expect(choices.choices.map(\.body) == ["+1 (801) 555-0148", "801 555 0111"])
        let suggested = try #require(resolve("Who should I call this week?", [
            .contacts: people, .calls: [AIContextItem(id: "r", module: .calls, title: "David Morales", date: Self.now.addingTimeInterval(-19 * 86_400))],
        ]).proposals.first)
        #expect(suggested.subtitle?.contains("Last call 19d ago") == true)
        #expect(suggested.kind.isOutward && suggested.consequence == "Standard phone calls are not end-to-end encrypted.")
    }

    @Test func foodAndGoalsKeepTheNumbersTyped() throws {
        let goals = [AIContextItem(id: "goals", module: .health, title: "Daily goals", metadata: ["protein": "135.0", "steps": "10000"])]
        let result = resolve("Log lunch oatmeal 420 kcal 14 g protein and raise protein goal to 150 g", [.health: goals])
        #expect(result.proposals.map(\.kind) == [.logFood, .setHealthGoal])
        let food = try #require(result.proposals.first)
        #expect(food.body == "Oatmeal" && food.metadata["kcal"] == "420.0" && food.metadata["protein"] == "14.0" && food.metadata["meal"] == "lunch")
        #expect(result.proposals.last?.subtitle == "135 g → 150 g")
        #expect(resolve("Raise protein goal to 9000 g", [.health: goals]).proposals.isEmpty)
    }

    @Test func playNowIsNotPlayNext() throws {
        let music = [AIContextItem(id: "m1", module: .player, title: "Trail Drive", detail: "Playlist · 18 tracks", metadata: ["playlist": "1"]),
                     AIContextItem(id: "m2", module: .player, title: "Trail Drive Home", body: "Someone")]
        let play = try #require(resolve("Play my Trail Drive playlist", [.player: music]).proposals.first)
        #expect(play.kind == .playNow && play.metadata["itemID"] == "m1" && play.metadata["playlist"] == "1")
    }

    @Test func nothingIsDraftedWithoutActAccess() {
        let result = resolve("Log lunch oatmeal 420 kcal", [:], propose: [])
        #expect(result.proposals.isEmpty && result.notes == ["Set Health to Act in Access to do that."])
    }

    @Test func aHandleIsNeverPartOfAnAddress() {
        #expect(AIDirectActions.handle(in: "share it with @claire.") == "claire")
        #expect(AIDirectActions.handle(in: "share it with sam@example.com") == nil)
        #expect(AIDirectActions.handle(in: "share it with @sam.jones") == nil)
    }

    @Test func anOpenItemNeverStandsInForAnotherOneNamed() {
        let doc = AIContextItem(id: "d1", module: .reader, title: "Winter Gear List")
        #expect(resolve("Share Taxes with @claire", [:], about: doc).proposals.isEmpty)
        #expect(resolve("Share this with @claire", [:], about: doc).proposals.first?.metadata["itemID"] == "d1")
        // "To edit" in a title gives nobody edit access.
        let titled = AIContextItem(id: "d3", module: .reader, title: "Photos to edit")
        #expect(resolve("Share Photos to edit with @claire", [.reader: [titled]]).proposals.first?.metadata["role"] == "view")
        let post = AIContextItem(id: "s1", module: .social, title: "Gate?", metadata: ["author": "nora", "name": "Nora Diaz", "public": "1"])
        #expect(resolve("Reply to this post saying yes", [:], about: post).proposals.first?.subtitle == "Public")
        #expect(resolve("Reply to Sam's post saying yes", [:], about: post).proposals.isEmpty)
        // A post whose audience isn't known gets no card, rather than a guessed label.
        let unknown = AIContextItem(id: "s2", module: .social, title: "Gate?")
        #expect(resolve("Reply to this post saying yes", [:], about: unknown).proposals.isEmpty)
    }

    @Test func alarmWordsReadOnlyTheVerb() {
        let clock = [AIContextItem(id: "a1", module: .clock, title: "Trailhead", detail: "5:30 AM", metadata: ["alarm": "1", "on": "1", "time": "5:30"])]
        #expect(resolve("Turn off my alarm on Monday", [.clock: clock]).proposals.isEmpty)
        #expect(resolve("Turn off my alarm", [.clock: clock]).proposals.first?.metadata["on"] == "0")
        #expect(resolve("Turn off my gym alarm", [.clock: clock]).proposals.isEmpty)
    }

    @Test func numbersAreReadWhole() {
        #expect(resolve("Log lunch burrito 1,200 kcal", [:]).proposals.first?.metadata["kcal"] == "1200.0")
        #expect(resolve("Log yesterday's dinner 500 kcal", [:]).proposals.isEmpty)
        #expect(AIIntentGuard.instructions("Log a run that burned 300 calories").isEmpty)
        #expect(resolve("Raise protein goal from 120 to 150 g for 7 days", [:]).proposals.first?.metadata["value"] == "150.0")
        #expect(resolve("Change my calorie goal to 2,200 to lose fat", [:]).proposals.first?.metadata["goal"] == "kcal")
        #expect(AIStepResolver.timerSeconds(in: "start a timer for 1.5 hours") == 5400)
        #expect(AIStepResolver.timerSeconds(in: "start a timer for an hour and a half") == 5400)
        #expect(!AIDateResolver.needsMeridiem("Add an event dinner for 6 tomorrow at 7 PM"))
        #expect(AIDateResolver.needsMeridiem("Add an event dinner for 6"))
    }

    @Test func movingFromAListTakesOnlyThatList() {
        let more = Self.tasks + [
            AIContextItem(id: "t4", module: .tasks, title: "Work on shopping list", metadata: ["completed": "0", "list": "Home"]),
            AIContextItem(id: "l3", module: .tasks, title: "Camp", metadata: ["isList": "1"]),
        ]
        #expect(resolve("Move all tasks from Camp list to Archive", [.tasks: more]).proposals.first?.itemIDs == ["t3"])
        #expect(resolve("Move all tasks from Garage list to Archive", [.tasks: more]).notes == ["There’s no list called “garage”."])
    }

    @Test func anAddedTaskShowsItsDay() {
        let add = resolve("Add buy stove fuel tomorrow to Winter Trip", [.tasks: Self.tasks]).proposals.first
        #expect(add?.subtitle?.hasPrefix("List: Winter Trip · ") == true)
    }

    @Test func callsAnOpenPersonAndSaysWhatStayedInAMessage() {
        let person = AIContextItem(id: "k1", module: .contacts, title: "David Morales", metadata: ["phones": "Mobile\t+1 801 555 0148"])
        #expect(resolve("Call them", [:], about: person).proposals.first?.body == "+1 801 555 0148")
        #expect(AIIntentGuard.keptAsWords("Email Sam the agenda and call Jo") == "call Jo")
        #expect(AIIntentGuard.keptAsWords("Tell Jules saying lunch moved and call Jo") == nil)
    }

    /// The reading each step needs, and nothing more.
    @Test func eachStepReadsOnlyItsOwnModules() {
        let all = Set(AIAccessGrant.emptyGrants.keys)
        let expected: [(String, Set<ModuleID>)] = [
            ("Send the last 3 photos to @hannah", [.photos]),
            ("Send Hannah the last 3 photos", [.photos, .messages]),
            ("Raise protein goal to 150 g", [.health]),
            ("Move my completed camp tasks to Archive and add buy stove fuel to Winter Trip", [.tasks]),
        ]
        for (question, modules) in expected {
            #expect(AIReadScope(question: question, focusedModule: nil, granted: all).modules == modules, "\(question)")
        }
        #expect(AIReadScope(question: "Raise protein goal to 150 g", focusedModule: nil, granted: []).denial?.missingPermission == .health)
    }
}
